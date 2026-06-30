#!/usr/bin/env python3
"""
build_manifest.py -- inventory the raw S3 bucket into one record per scan.

Two modes:

  Online  (hits S3, read-only):
      python3 build_manifest.py --config ../../config/datasets.json \
              --datasets ADNI --modalities T1w --out manifest.jsonl

  Offline (parse a cached `aws s3 ls --recursive` dump; no network):
      aws s3 ls --recursive s3://$BUCKET/T1W/ADNI/ | awk '{print $4}' > keys.txt
      python3 build_manifest.py --from-listing keys.txt --out manifest.jsonl

The bucket has ~7.78M objects, so the recommended pattern is to dump the key
list ONCE per modality (cheap, single LIST stream) and build the manifest
offline. Output is line-delimited JSON: one scan (ImageID) per line with
subject_dir, series_dir, datestamp, path_date, s3_prefix, n_dcm.

This script only ever LISTS the bucket; it never reads object bodies and never
writes to it.
"""

from __future__ import annotations

import argparse
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import common  # noqa: E402
import s3keys  # noqa: E402


def main():
    ap = argparse.ArgumentParser(description="Build raw-bucket scan inventory")
    ap.add_argument("--out", required=True, help="output manifest (JSONL)")
    ap.add_argument("--from-listing", default=None,
                    help="parse a cached key listing instead of calling S3")
    ap.add_argument("--config", default=None)
    ap.add_argument("--bucket", default=None, help="override bucket from config")
    ap.add_argument("--datasets", nargs="*", default=None)
    ap.add_argument("--modalities", nargs="*", default=["T1w", "amyloid", "tau"])
    args = ap.parse_args()

    if args.from_listing:
        with open(args.from_listing) as fh:
            inv = s3keys.inventory_from_lines(fh)
        s3keys.write_manifest(inv, args.out)
        print(f"[offline] {len(inv)} scans -> {args.out}")
        return

    if not args.config:
        ap.error("either --from-listing or --config is required")

    cfg = common.load_config(args.config)
    bucket = args.bucket or cfg["bucket"]
    datasets = args.datasets or [d for d, c in cfg["datasets"].items() if c.get("enabled")]

    inv = {}
    for dataset in datasets:
        dcfg = cfg["datasets"].get(dataset, {})
        for modality in args.modalities:
            prefix = dcfg.get("modality_prefix", {}).get(modality)
            if not prefix:
                continue
            print(f"[online] listing s3://{bucket}/{prefix}/ ...", file=sys.stderr)
            keys = s3keys.aws_ls_recursive_keys(bucket, prefix.rstrip("/") + "/")
            part = s3keys.inventory_from_lines(keys)
            print(f"         {len(part)} scans under {prefix}", file=sys.stderr)
            inv.update(part)

    s3keys.write_manifest(inv, args.out)
    print(f"[online] {len(inv)} scans -> {args.out}")


if __name__ == "__main__":
    main()
