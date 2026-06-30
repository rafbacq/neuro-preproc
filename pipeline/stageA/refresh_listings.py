#!/usr/bin/env python3
"""
refresh_listings.py -- (re)generate the cached S3 listings that Stage A consumes
for source=s3keys datasets (SCAN, OASIS). READ-ONLY: it only ever LISTs the
bucket, never reads object bodies and never writes to it.

Why a separate step: the ImageID/CSV path (ADNI, HABSHD) joins to study CSVs, but
SCAN/OASIS are selected straight from S3 keys, so their "input" is a listing of
the bucket. Because your bucket is still being uploaded to, re-run this whenever
new SCAN/OASIS data lands, then re-run select_scans.py.

    python3 refresh_listings.py --config ../../config/datasets.json \
            --listings-dir /home/ubuntu/listings [--datasets SCAN OASIS]

  * SCAN  -> one delimited listing per modality dir (MRI/PET/FMRI): cheap, returns
             the series-folder names (which carry subject+ImageID+description).
  * OASIS -> one recursive key listing (small dataset; ~10k keys).
"""

from __future__ import annotations

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
import s3keys  # noqa: E402


def refresh_scan(bucket, dcfg, listings_dir):
    root = dcfg.get("s3_root", "scan")
    for mod_dir, listing_name in dcfg.get("listing", {}).items():
        prefix = f"{root}/{mod_dir}/"
        out = os.path.join(listings_dir, listing_name)
        print(f"[scan] listing s3://{bucket}/{prefix} -> {out}", file=sys.stderr)
        n = 0
        with open(out, "w") as fh:
            for folder in s3keys.aws_ls_common_prefixes(bucket, prefix):
                fh.write(folder + "/\n")
                n += 1
        print(f"       {n} series folders", file=sys.stderr)


def refresh_oasis(bucket, dcfg, listings_dir):
    root = dcfg.get("s3_root", "oasis3")
    listing_name = dcfg.get("listing", {}).get("all")
    out = os.path.join(listings_dir, listing_name)
    prefix = root.rstrip("/") + "/"
    print(f"[oasis] listing s3://{bucket}/{prefix} (recursive) -> {out}", file=sys.stderr)
    n = 0
    with open(out, "w") as fh:
        for key in s3keys.aws_ls_recursive_keys(bucket, prefix):
            fh.write(key + "\n")
            n += 1
    print(f"        {n} objects", file=sys.stderr)


REFRESHERS = {"scan": refresh_scan, "oasis": refresh_oasis}


def main():
    ap = argparse.ArgumentParser(description="Refresh S3 listings for s3keys datasets")
    ap.add_argument("--config", required=True)
    ap.add_argument("--listings-dir", required=True)
    ap.add_argument("--bucket", default=None, help="override bucket from config")
    ap.add_argument("--datasets", nargs="*", default=None,
                    help="subset (default: all enabled source=s3keys datasets)")
    args = ap.parse_args()

    cfg = common.load_config(args.config)
    bucket = args.bucket or cfg["bucket"]
    os.makedirs(args.listings_dir, exist_ok=True)

    wanted = args.datasets or [
        d for d, c in cfg["datasets"].items()
        if c.get("enabled") and c.get("source") == "s3keys"
    ]
    for dataset in wanted:
        dcfg = cfg["datasets"].get(dataset)
        if not dcfg or dcfg.get("source") != "s3keys":
            print(f"[skip] {dataset}: not an s3keys dataset", file=sys.stderr)
            continue
        fn = REFRESHERS.get(dcfg.get("layout"))
        if not fn:
            print(f"[skip] {dataset}: no refresher for layout {dcfg.get('layout')!r}",
                  file=sys.stderr)
            continue
        fn(bucket, dcfg, args.listings_dir)
    print("done.")


if __name__ == "__main__":
    main()
