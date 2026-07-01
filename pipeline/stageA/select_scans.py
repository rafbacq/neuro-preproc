#!/usr/bin/env python3
"""
select_scans.py -- Stage A scan selection.

Reads the LONI/IDA study CSVs (the ones already on disk), applies the
data-driven include/exclude/priority rules from config/datasets.json, resolves
BIDS sub-/ses- labels and PET tracer, dedups to one primary scan per
(subject, session[, tracer]), and writes a worklist CSV that drives Stages B-D.

It runs with ZERO third-party dependencies, so it works on the bare download
box. It does NOT touch S3. Each worklist row carries an `s3_prefix_glob`
(`<modprefix>/<subject>/*/*/<ImageID>/`) that Stage B resolves to the exact
prefix with a single `aws s3 ls`; ImageID is unique so the glob is unambiguous.

If you pass --manifest (produced by build_manifest.py) the worklist is
cross-checked against the actual bucket inventory: rows get verified=yes/no,
the exact s3_prefix, and n_dcm.

Usage:
    python3 select_scans.py --config ../../config/datasets.json \
            --datadir /home/ubuntu --outdir ./out [--datasets ADNI HABSHD] \
            [--modalities T1w amyloid tau] [--manifest manifest.jsonl] [--keep-alternates]
"""

from __future__ import annotations

import argparse
import csv
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
import s3keys  # noqa: E402


WORKLIST_FIELDS = [
    "dataset", "modality", "tracer", "isotope",
    "subject_id", "bids_sub", "bids_ses", "acq_date",
    "image_id", "description", "group", "sex", "age", "format",
    "score", "selected", "include", "reason",
    "s3_modality_prefix", "s3_prefix_glob",
    "verified", "s3_prefix", "n_dcm",
    "input_format", "ses_deferred",
]


def _blank_row(**kw):
    """A worklist row with every field defaulted; override with keywords."""
    row = {f: "" for f in WORKLIST_FIELDS}
    row.update({"selected": False, "include": False, "score": -999,
                "input_format": "dicom", "ses_deferred": "0"})
    row.update(kw)
    return row


def build_rows(dataset, dcfg, modality, cfg, datadir):
    """Read one (dataset, modality) CSV and produce evaluated rows."""
    csv_name = dcfg.get("csv", {}).get(modality)
    if not csv_name:
        return []
    csv_path = os.path.join(datadir, csv_name)
    if not os.path.isfile(csv_path):
        print(f"  [warn] {dataset}/{modality}: CSV not found: {csv_path}", file=sys.stderr)
        return []

    id_col = dcfg["id_col"]
    subj_col = dcfg["subject_col"]
    desc_col = dcfg["description_col"]
    date_col = dcfg["date_col"]
    fmt_col = dcfg.get("format_col", "Format")
    grp_col = dcfg.get("group_col", "Group")
    modprefix = dcfg["modality_prefix"].get(modality, "")
    bids_scheme = dcfg.get("subject_to_bids", "strip_nonalnum")

    rows = []
    for r in common.read_study_csv(csv_path):
        image_id = common.parse_image_id(r.get(id_col, ""))
        subject = r.get(subj_col, "")
        desc = r.get(desc_col, "")
        fmt = r.get(fmt_col, "")
        verdict = common.evaluate_scan(desc, fmt, modality, cfg)

        tracer, iso = (None, None)
        if modality in ("amyloid", "tau"):
            tracer, iso = common.classify_tracer(desc, modality, cfg)

        bsub = common.bids_subject(subject, bids_scheme)
        bses = common.bids_session(r.get(date_col, ""))
        # subject folder in S3 keeps the raw study id (e.g. 941_S_7106 / 9999)
        glob = f"{modprefix}/{subject}/*/*/{image_id}/" if image_id else ""

        rows.append({
            "dataset": dataset,
            "modality": modality,
            "tracer": tracer or "",
            "isotope": iso or "",
            "subject_id": subject,
            "bids_sub": bsub,
            "bids_ses": bses or "",
            "acq_date": r.get(date_col, ""),
            "image_id": image_id or "",
            "description": desc,
            "group": r.get(grp_col, ""),
            "sex": r.get("Sex", ""),
            "age": r.get("Age", ""),
            "format": fmt,
            "score": verdict["score"],
            "selected": False,
            "include": verdict["include"],
            "reason": verdict["reason"],
            "s3_modality_prefix": modprefix,
            "s3_prefix_glob": glob,
            "verified": "",
            "s3_prefix": "",
            "n_dcm": "",
            "input_format": "dicom",
            "ses_deferred": "0",
        })
    return rows


def build_rows_from_listing(dataset, dcfg, cfg, listings_dir):
    """
    Key-driven selection for datasets with no usable study CSV (source=s3keys).
    Dispatches on dcfg['layout']:
      * 'scan'  -- one row per SCAN series folder (subject/ImageID/desc embedded
                   in the folder name); MRI -> T1w, PET -> amyloid/tau by tracer,
                   FMRI -> out of scope. Session date is deferred to Stage B.
      * 'oasis' -- one row per OASIS BIDS NIfTI; sub-/ses-/run-/acq- are trusted
                   from the filename; PET acq -> modality via pet_acq_modality.
    Reads cached listing files from `listings_dir` (so selection is reproducible
    and unit-testable); regenerate them read-only with build_manifest.py.
    """
    layout = dcfg.get("layout")
    if layout == "scan":
        return _rows_scan(dataset, dcfg, cfg, listings_dir)
    if layout == "oasis":
        return _rows_oasis(dataset, dcfg, cfg, listings_dir)
    print(f"  [warn] {dataset}: unknown s3keys layout {layout!r}", file=sys.stderr)
    return []


def _load_scan_tracer_cache(listings_dir):
    """image_id -> resolved tracer row from resolve_scan_pet_tracer.py, if present."""
    cache = {}
    path = os.path.join(listings_dir, "scan_pet_tracers.csv")
    if os.path.isfile(path):
        with open(path) as fh:
            for r in csv.DictReader(fh):
                cache[r["image_id"]] = r
    return cache


def _rows_scan(dataset, dcfg, cfg, listings_dir):
    s3_root = dcfg.get("s3_root", "scan")
    bids_scheme = dcfg.get("subject_to_bids", "strip_nonalnum")
    tracer_cache = _load_scan_tracer_cache(listings_dir)
    rows = []
    for mod_dir, target in dcfg.get("modality_dirs", {}).items():
        listing_name = dcfg.get("listing", {}).get(mod_dir)
        if not listing_name:
            continue
        path = os.path.join(listings_dir, listing_name)
        if not os.path.isfile(path):
            print(f"  [warn] {dataset}/{mod_dir}: listing not found: {path}", file=sys.stderr)
            continue
        for folder in s3keys.read_listing(path):
            ser = s3keys.parse_scan_folder(folder, mod_dir, s3_root)
            if ser is None:
                continue
            base = _blank_row(
                dataset=dataset, subject_id=ser.subject,
                bids_sub=common.bids_subject(ser.subject, bids_scheme),
                image_id=ser.image_id, description=ser.description,
                format="DICOM", input_format="dicom",
                s3_modality_prefix=f"{s3_root}/{mod_dir}",
                s3_prefix=ser.s3_prefix, s3_prefix_glob=ser.s3_prefix,
                verified="yes", ses_deferred="1",   # label is ImageID-based: SCAN keys carry no date
                bids_ses=f"ses-{ser.image_id}",     # stable, unique per acquisition
            )
            if target == "__skip__":
                base.update(modality=mod_dir.lower(), include=False,
                            reason="modality-out-of-scope")
                rows.append(base); continue
            if target == "T1w":
                verdict = common.evaluate_scan(ser.description, "DICOM", "T1w", cfg)
                base.update(modality="T1w", include=verdict["include"],
                            reason=verdict["reason"], score=verdict["score"])
                rows.append(base); continue
            if target == "__pet__":
                mod, tracer, iso, reason = common.classify_pet_modality(ser.description, cfg)
                # fall back to the DICOM-tag resolution cache when the folder name
                # was uninformative (resolve_scan_pet_tracer.py). We re-classify the
                # cached RAW radiopharmaceutical string with the current config, so
                # tracer-rule updates take effect without re-reading S3.
                if mod is None and ser.image_id in tracer_cache:
                    rp = (tracer_cache[ser.image_id].get("radiopharmaceutical") or "").strip()
                    if rp:
                        m2, t2, i2, _ = common.classify_pet_modality(rp, cfg)
                        if m2:
                            mod, tracer, iso, reason = m2, t2, i2, "resolved-from-dicom"
                        else:
                            # a real tracer, just not amyloid/tau (FDG, acetate): a
                            # known exclusion, NOT something needing manual review
                            reason = "excluded-nonamyloidtau:" + rp.split(" -- ")[0]
                    else:
                        reason = "pet-unreadable-dicom"  # tag missing -> still review
                if mod is None:
                    base.update(modality="pet", include=False, reason=reason)
                else:
                    score = common.priority_score(ser.description, cfg["selection"][mod])
                    base.update(modality=mod, tracer=tracer, isotope=iso, include=True,
                                reason=reason if reason == "resolved-from-dicom" else "included",
                                score=score)
                rows.append(base); continue
    return rows


def _rows_oasis(dataset, dcfg, cfg, listings_dir):
    s3_root = dcfg.get("s3_root", "oasis3")
    bids_scheme = dcfg.get("subject_to_bids", "asis")
    excl = tuple(dcfg.get("exclude_prefixes", []))
    acq_modmap = dcfg.get("pet_acq_modality", {})
    listing_name = dcfg.get("listing", {}).get("all")
    path = os.path.join(listings_dir, listing_name) if listing_name else None
    if not path or not os.path.isfile(path):
        print(f"  [warn] {dataset}: listing not found: {path}", file=sys.stderr)
        return []
    rows = []
    for key in s3keys.read_listing(path):
        if excl and key.startswith(excl):
            continue
        img = s3keys.parse_oasis_key(key, s3_root)
        if img is None:
            continue
        base = _blank_row(
            dataset=dataset, subject_id=img.subject,
            bids_sub=common.bids_subject(img.subject, bids_scheme),
            bids_ses=f"ses-{img.session}", acq_date=img.session,
            description=img.filename, format="NIfTI", input_format="nifti",
            s3_modality_prefix=f"{s3_root}/{img.mod_dir}",
            s3_prefix=img.s3_prefix, s3_prefix_glob=img.s3_prefix,
            verified="yes", ses_deferred="0",
            image_id=img.stem,   # full BIDS stem -> unique within OASIS
        )
        if img.suffix == "T1w":
            acq = (img.acq or "").lower()
            # Dedicated hippocampal-slab / partial-FOV T1s are NOT whole-brain and
            # must never feed registration/VBM; surface them as excluded, not primary.
            if re.search(r"hippocamp|hipp|slab|partial|tse", acq):
                base.update(modality="T1w", include=False,
                            reason=f"oasis-nonwholebrain-T1:acq-{img.acq}")
                rows.append(base); continue
            # whole-brain T1: prefer run-01 and the first echo deterministically
            score = 100
            score += 10 if img.run in ("", "01", "1") else 5
            score += 2 if img.echo in ("", "1") else 0
            base.update(modality="T1w", include=True, reason="oasis-bids-T1w",
                        score=score)
            rows.append(base); continue
        # PET: modality from the acq token via the explicit map
        mod = acq_modmap.get((img.acq or "").upper())
        if mod == "__skip__" or mod is None and not img.acq:
            base.update(modality="pet", include=False,
                        reason=f"pet-acq-unmapped:{img.acq or 'none'}")
            rows.append(base); continue
        if mod is None:
            # acq present but not in the map -> try the generic classifier on it
            mod, tracer, iso, reason = common.classify_pet_modality(img.acq, cfg)
            if mod is None:
                base.update(modality="pet", include=False,
                            reason=f"pet-acq-unmapped:{img.acq}")
                rows.append(base); continue
        else:
            tracer, iso = common.classify_tracer(img.acq, mod, cfg)
        base.update(modality=mod, tracer=tracer or "", isotope=iso or "",
                    include=True, reason="oasis-bids-pet", score=10)
        rows.append(base)
    return rows


def mark_primary(rows):
    """
    Among included rows, pick one primary per group:
      T1w     -> (dataset, bids_sub, bids_ses)
      PET     -> (dataset, bids_sub, bids_ses, tracer)
    Tie-break: highest score, then most-frames-looking description length proxy,
    then lexicographically smallest image_id for determinism.
    """
    groups = {}
    for row in rows:
        if not row["include"]:
            continue
        # When the session label is deferred (SCAN: date comes from the DICOM in
        # Stage B, not the key), we cannot group by session yet, so each ImageID
        # is its own unit -- never collapse distinct acquisitions into one.
        ses_key = row["image_id"] if str(row.get("ses_deferred")) == "1" else row["bids_ses"]
        if row["modality"] == "T1w":
            key = (row["dataset"], row["bids_sub"], ses_key)
        else:
            key = (row["dataset"], row["bids_sub"], ses_key, row["tracer"])
        groups.setdefault(key, []).append(row)

    for key, members in groups.items():
        members.sort(key=lambda r: (-int(r["score"]), r["image_id"]))
        members[0]["selected"] = True
        for m in members[1:]:
            m["reason"] = "alternate"


def cross_check(rows, manifest):
    """Annotate rows against a build_manifest.py inventory (join on ImageID)."""
    inv = s3keys.read_manifest(manifest)
    for row in rows:
        rec = inv.get(row["image_id"])
        if rec is None:
            row["verified"] = "no"
        else:
            row["verified"] = "yes"
            row["s3_prefix"] = rec["s3_prefix"]
            row["n_dcm"] = rec["n_dcm"]


def summarize(rows):
    from collections import Counter
    by_mod = Counter()
    incl = Counter()
    sel = Counter()
    reasons = Counter()
    for r in rows:
        k = (r["dataset"], r["modality"])
        by_mod[k] += 1
        if r["include"]:
            incl[k] += 1
        if r["selected"]:
            sel[k] += 1
        if not r["include"]:
            reasons[r["reason"]] += 1
    print("\n=== Stage A selection summary ===")
    print(f"{'dataset/modality':28} {'total':>8} {'included':>9} {'primary':>8}")
    for k in sorted(by_mod):
        print(f"{k[0] + '/' + k[1]:28} {by_mod[k]:8d} {incl[k]:9d} {sel[k]:8d}")
    print("\nexclusion reasons:")
    for reason, n in reasons.most_common():
        print(f"  {n:8d}  {reason}")


def main():
    ap = argparse.ArgumentParser(description="Stage A scan selection")
    ap.add_argument("--config", required=True)
    ap.add_argument("--datadir", default=".", help="folder holding the study CSVs")
    ap.add_argument("--listings-dir", default=None,
                    help="folder holding cached S3 key/folder listings for "
                         "source=s3keys datasets (default: <datadir>/listings)")
    ap.add_argument("--outdir", default="./out")
    ap.add_argument("--datasets", nargs="*", default=None,
                    help="subset of datasets (default: all enabled)")
    ap.add_argument("--modalities", nargs="*", default=["T1w", "amyloid", "tau"])
    ap.add_argument("--manifest", default=None,
                    help="optional build_manifest.py JSONL for S3 cross-check")
    ap.add_argument("--keep-alternates", action="store_true",
                    help="keep non-primary scans in the worklist (selected=False)")
    args = ap.parse_args()

    cfg = common.load_config(args.config)
    os.makedirs(args.outdir, exist_ok=True)
    listings_dir = args.listings_dir or os.path.join(args.datadir, "listings")

    wanted = args.datasets or [d for d, c in cfg["datasets"].items() if c.get("enabled")]
    all_rows = []
    for dataset in wanted:
        dcfg = cfg["datasets"].get(dataset)
        if not dcfg:
            print(f"[warn] unknown dataset: {dataset}", file=sys.stderr)
            continue
        if not dcfg.get("enabled"):
            print(f"[info] dataset {dataset} disabled; skipping", file=sys.stderr)
            continue
        source = dcfg.get("source", "csv")
        if source == "s3keys":
            rows = build_rows_from_listing(dataset, dcfg, cfg, listings_dir)
            # honour the --modalities filter (e.g. only T1w) for key-driven sets too
            rows = [r for r in rows if r["modality"] in args.modalities
                    or not r["include"]]
            print(f"[read] {dataset} (s3keys/{dcfg.get('layout')}): {len(rows)} rows",
                  file=sys.stderr)
            all_rows.extend(rows)
        else:
            for modality in args.modalities:
                rows = build_rows(dataset, dcfg, modality, cfg, args.datadir)
                print(f"[read] {dataset}/{modality}: {len(rows)} rows", file=sys.stderr)
                all_rows.extend(rows)

    mark_primary(all_rows)
    if args.manifest:
        cross_check(all_rows, args.manifest)

    out_rows = all_rows if args.keep_alternates else \
        [r for r in all_rows if r["selected"] or not r["include"]]

    # Three products:
    #   worklist_full.csv          everything evaluated (primaries + excluded)
    #   worklist_selected.csv      the lean "to-process" list (primaries only)
    #   worklist_manual_review.csv PET we could not assign a tracer to from the
    #                              key alone -- surfaced, never silently dropped.
    full_path = os.path.join(args.outdir, "worklist_full.csv")
    proc_path = os.path.join(args.outdir, "worklist_selected.csv")
    review_path = os.path.join(args.outdir, "worklist_manual_review.csv")
    review_rows = [r for r in all_rows
                   if not r["include"] and str(r["reason"]).startswith("pet-")]
    with open(full_path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=WORKLIST_FIELDS)
        w.writeheader()
        w.writerows(out_rows)
    with open(proc_path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=WORKLIST_FIELDS)
        w.writeheader()
        w.writerows([r for r in all_rows if r["selected"]])
    with open(review_path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=WORKLIST_FIELDS)
        w.writeheader()
        w.writerows(review_rows)

    summarize(all_rows)
    n_primary = sum(1 for r in all_rows if r["selected"])
    print(f"\nwrote {full_path}  ({len(out_rows)} rows)")
    print(f"wrote {proc_path}  ({n_primary} primary scans to process)")
    if review_rows:
        print(f"wrote {review_path}  ({len(review_rows)} PET scans need a tracer-"
              f"metadata join before they can be processed)")


if __name__ == "__main__":
    main()
