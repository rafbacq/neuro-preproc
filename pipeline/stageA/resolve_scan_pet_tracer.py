#!/usr/bin/env python3
"""
resolve_scan_pet_tracer.py -- recover the tracer for SCAN PET series whose type
could not be inferred from the folder name (the ~2.2k `pet-unclassified` rows).

SCAN folder names are frequently generic ("PET Brain", "SCAN dynamic",
"Short no filter", site protocol codes), but the DICOM itself records what was
injected in the Radiopharmaceutical Information Sequence. This reads ONE DICOM
per series (read-only ranged/full GET -- it NEVER writes to S3), pulls the
radiopharmaceutical, and classifies it with the same tracer rules as the rest of
Stage A.

Output is a small cache CSV (image_id, radiopharmaceutical, modality, tracer,
isotope) that select_scans.py consumes, so the (relatively expensive) DICOM reads
happen ONCE and selection stays fast/offline afterward. Re-runs are resumable:
image_ids already in the cache are skipped.

    python3 resolve_scan_pet_tracer.py --config ../../config/datasets.json \
        --listings-dir /home/ubuntu/listings --out /home/ubuntu/listings/scan_pet_tracers.csv \
        [--workers 16] [--limit N] [--only-unclassified]

Requires: pydicom, awscli. Enumerates series from the cached SCAN PET listing
(scan_PET.txt); --only-unclassified (default) skips series the name-based
classifier already handles, so it only touches the genuinely ambiguous ones.
"""

from __future__ import annotations

import argparse
import csv
import io
import os
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
import s3keys  # noqa: E402

# boto3 avoids a per-series aws-CLI process spawn (2 spawns/series was the
# bottleneck); one pooled, thread-safe client serves all workers.
import boto3  # noqa: E402
from botocore.config import Config  # noqa: E402

_CLIENT = None


def _client(workers=16):
    global _CLIENT
    if _CLIENT is None:
        _CLIENT = boto3.client(
            "s3", config=Config(max_pool_connections=max(workers * 2, 32),
                                retries={"max_attempts": 3, "mode": "standard"}))
    return _CLIENT

CACHE_FIELDS = ["image_id", "subject", "radiopharmaceutical", "modality",
                "tracer", "isotope", "reason", "s3_prefix"]


def pick_one_dcm(bucket, prefix):
    """Return one .dcm object key under prefix via a single MaxKeys list, or None."""
    resp = _client().list_objects_v2(Bucket=bucket, Prefix=prefix, MaxKeys=10)
    for obj in resp.get("Contents", []):
        if obj["Key"].lower().endswith(".dcm"):
            return obj["Key"]
    return None


def read_radiopharmaceutical(bucket, key):
    """Ranged GET of the DICOM header (first 256 KiB) -> radiopharmaceutical str."""
    import pydicom
    try:
        body = _client().get_object(Bucket=bucket, Key=key,
                                    Range="bytes=0-262143")["Body"].read()
        ds = pydicom.dcmread(io.BytesIO(body), stop_before_pixels=True, force=True)
    except Exception:  # noqa: BLE001 -- fall back to a full GET below
        try:
            body = _client().get_object(Bucket=bucket, Key=key)["Body"].read()
            ds = pydicom.dcmread(io.BytesIO(body), stop_before_pixels=True, force=True)
        except Exception:  # noqa: BLE001
            return None
    # prefer the sequence item; fall back to the top-level element and code meanings
    candidates = []
    seq = getattr(ds, "RadiopharmaceuticalInformationSequence", None)
    if seq:
        item = seq[0]
        candidates.append(getattr(item, "Radiopharmaceutical", ""))
        for cs_name in ("RadiopharmaceuticalCodeSequence", "RadionuclideCodeSequence"):
            cs = getattr(item, cs_name, None)
            if cs:
                candidates.append(getattr(cs[0], "CodeMeaning", ""))
    candidates.append(getattr(ds, "Radiopharmaceutical", ""))
    for c in candidates:
        if c and str(c).strip():
            return str(c).strip()
    return None


def resolve_one(bucket, cfg, ser):
    """ser: s3keys.ScanSeries -> a cache row dict."""
    row = {f: "" for f in CACHE_FIELDS}
    row.update(image_id=ser.image_id, subject=ser.subject, s3_prefix=ser.s3_prefix)
    key = pick_one_dcm(bucket, ser.s3_prefix)
    if not key:
        row["reason"] = "no-dicom-found"
        return row
    rp = read_radiopharmaceutical(bucket, key)
    if not rp:
        row["reason"] = "no-radiopharmaceutical-tag"
        return row
    row["radiopharmaceutical"] = rp
    mod, tracer, iso, reason = common.classify_pet_modality(rp, cfg)
    if mod is None:
        # FDG and other non-amyloid/tau tracers land here -> correctly not selected
        row["reason"] = reason or "tag-not-amyloid-or-tau"
    else:
        row.update(modality=mod, tracer=tracer, isotope=iso, reason="resolved-from-dicom")
    return row


def main():
    ap = argparse.ArgumentParser(description="Resolve SCAN PET tracers from DICOM")
    ap.add_argument("--config", required=True)
    ap.add_argument("--listings-dir", required=True)
    ap.add_argument("--out", required=True, help="cache CSV to write/append")
    ap.add_argument("--bucket", default=None)
    ap.add_argument("--workers", type=int, default=16)
    ap.add_argument("--limit", type=int, default=0, help="cap series processed (0=all)")
    ap.add_argument("--only-unclassified", action="store_true", default=True,
                    help="only series the name-based classifier can't handle (default)")
    ap.add_argument("--all-pet", dest="only_unclassified", action="store_false",
                    help="process every SCAN PET series (re-resolve all)")
    args = ap.parse_args()

    cfg = common.load_config(args.config)
    bucket = args.bucket or cfg["bucket"]
    scfg = cfg["datasets"]["SCAN"]
    s3_root = scfg.get("s3_root", "scan")
    listing = os.path.join(args.listings_dir, scfg["listing"]["PET"])
    if not os.path.isfile(listing):
        ap.error(f"SCAN PET listing not found: {listing} (run refresh_listings.py)")

    # resumable: skip image_ids already cached
    done = set()
    if os.path.isfile(args.out):
        with open(args.out) as fh:
            for r in csv.DictReader(fh):
                done.add(r["image_id"])

    todo = []
    for folder in s3keys.read_listing(listing):
        ser = s3keys.parse_scan_folder(folder, "PET", s3_root)
        if ser is None or ser.image_id in done:
            continue
        if args.only_unclassified:
            mod, *_ = common.classify_pet_modality(ser.description, cfg)
            if mod is not None:
                continue  # name already resolves it
        todo.append(ser)
        if args.limit and len(todo) >= args.limit:
            break

    print(f"[resolve] {len(todo)} SCAN PET series to read "
          f"({len(done)} already cached)", file=sys.stderr)

    _client(args.workers)  # size the connection pool before fanning out
    write_header = not os.path.isfile(args.out)
    n_res = n_skip = 0
    with open(args.out, "a", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=CACHE_FIELDS)
        if write_header:
            w.writeheader()
        with ThreadPoolExecutor(max_workers=args.workers) as ex:
            futs = {ex.submit(resolve_one, bucket, cfg, ser): ser for ser in todo}
            for i, fut in enumerate(as_completed(futs), 1):
                row = fut.result()
                w.writerow(row)
                if row["modality"]:
                    n_res += 1
                else:
                    n_skip += 1
                if i % 100 == 0:
                    fh.flush()
                    print(f"  ...{i}/{len(todo)} (resolved={n_res} non-amyloid/tau={n_skip})",
                          file=sys.stderr)

    print(f"[resolve] done: {n_res} resolved to amyloid/tau, "
          f"{n_skip} non-amyloid/tau or unreadable -> {args.out}", file=sys.stderr)


if __name__ == "__main__":
    main()
