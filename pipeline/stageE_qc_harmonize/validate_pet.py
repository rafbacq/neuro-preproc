#!/usr/bin/env python3
"""
validate_pet.py -- external validation of this pipeline's PET quantification
against published reference values (OASIS-3 Centiloid, ADSP-PHC SUVR/Centiloid).

The pipeline is only trustworthy if its numbers agree with an independent
processing of the same scans. This joins our per-(subject, session, tracer)
amyloid/tau summary to a reference table and reports agreement: n, Pearson &
Spearman correlation, mean bias + 95% limits of agreement (Bland-Altman), RMSE,
and rows whose discrepancy is a >3-sigma outlier (candidates for QC review).

    python3 validate_pet.py \
        --pipeline pipeline_amyloid_summary.csv \
        --oasis-centiloid OASIS3_amyloid_centiloid.csv \
        --oasis-metric Centiloid_fSUVR_TOT_CORTMEAN \
        --out pet_validation_report.csv

--pipeline columns: bids_sub, bids_ses, tracer, value   (value = your cortical
SUVR or Centiloid). The OASIS session id ('OAS30001_AV45_d2430') and tracer
('AV45') are parsed and normalised so the join is on (subject, day-offset,
tracer-family). Only stdlib + numpy required.
"""

from __future__ import annotations

import argparse
import csv
import re
import sys

import numpy as np

TRACER_FAMILY = {
    "av45": "florbetapir", "fbp": "florbetapir", "florbetapir": "florbetapir",
    "fbb": "florbetaben", "florbetaben": "florbetaben",
    "pib": "pib", "nav": "nav4694", "nav4694": "nav4694",
    "av1451": "flortaucipir", "ftp": "flortaucipir", "t807": "flortaucipir",
    "flortaucipir": "flortaucipir", "mk6240": "mk6240", "mk": "mk6240",
    "pi2620": "pi2620", "pi": "pi2620",
}


def fam(t):
    return TRACER_FAMILY.get(re.sub(r"[^a-z0-9]", "", (t or "").lower()), (t or "").lower())


def oasis_day(session_id):
    m = re.search(r"d(\d+)$", session_id or "")
    return int(m.group(1)) if m else None


def _f(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def load_pipeline(path):
    """(subject, day, family) -> value."""
    out = {}
    for r in csv.DictReader(open(path)):
        sub = r["bids_sub"].replace("sub-", "")
        day = oasis_day(r["bids_ses"])
        if day is None:
            m = re.search(r"d(\d+)", r["bids_ses"] or "")
            day = int(m.group(1)) if m else None
        v = _f(r.get("value"))
        if day is not None and v is not None:
            out[(sub, day, fam(r.get("tracer")))] = v
    return out


def load_oasis(path, metric):
    """(subject, day, family) -> reference value."""
    out = {}
    for r in csv.DictReader(open(path)):
        sub = r.get("subject_id")
        day = oasis_day(r.get("oasis_session_id"))
        v = _f(r.get(metric))
        if sub and day is not None and v is not None:
            out[(sub, day, fam(r.get("tracer")))] = v
    return out


def agreement(pairs):
    """pairs: list of (key, pipeline, reference) -> stats dict."""
    p = np.array([x[1] for x in pairs], float)
    r = np.array([x[2] for x in pairs], float)
    diff = p - r
    pear = float(np.corrcoef(p, r)[0, 1]) if len(p) > 1 else float("nan")
    # Spearman via rank correlation
    rp, rr = p.argsort().argsort(), r.argsort().argsort()
    spear = float(np.corrcoef(rp, rr)[0, 1]) if len(p) > 1 else float("nan")
    bias, sd = float(diff.mean()), float(diff.std(ddof=1)) if len(p) > 1 else 0.0
    return {
        "n": len(pairs), "pearson_r": round(pear, 4), "spearman_r": round(spear, 4),
        "mean_bias": round(bias, 3), "sd_diff": round(sd, 3),
        "loa_lower": round(bias - 1.96 * sd, 3), "loa_upper": round(bias + 1.96 * sd, 3),
        "rmse": round(float(np.sqrt((diff ** 2).mean())), 3),
    }, diff, bias, sd


def main():
    ap = argparse.ArgumentParser(description="Validate pipeline PET vs reference")
    ap.add_argument("--pipeline", required=True)
    ap.add_argument("--oasis-centiloid", required=True)
    ap.add_argument("--oasis-metric", default="Centiloid_fSUVR_TOT_CORTMEAN")
    ap.add_argument("--out", required=True)
    ap.add_argument("--outlier-z", type=float, default=3.0)
    args = ap.parse_args()

    pipe = load_pipeline(args.pipeline)
    ref = load_oasis(args.oasis_centiloid, args.oasis_metric)
    keys = sorted(set(pipe) & set(ref))
    if not keys:
        print("ERROR: no (subject, day, tracer) overlap between pipeline and reference",
              file=sys.stderr)
        sys.exit(2)
    pairs = [(k, pipe[k], ref[k]) for k in keys]

    stats, diff, bias, sd = agreement(pairs)
    print("=== PET validation (pipeline vs OASIS %s) ===" % args.oasis_metric)
    for k, v in stats.items():
        print(f"  {k:12}: {v}")
    print(f"  matched {len(keys)} of pipeline={len(pipe)} reference={len(ref)}")

    z = (diff - bias) / (sd if sd else 1.0)
    with open(args.out, "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["subject", "day", "tracer", "pipeline", "reference",
                    "difference", "z", "outlier"])
        for (k, pv, rv), d, zz in zip(pairs, diff, z):
            w.writerow([k[0], k[1], k[2], pv, rv, round(d, 3), round(float(zz), 2),
                        "YES" if abs(zz) > args.outlier_z else ""])
    n_out = int((np.abs(z) > args.outlier_z).sum())
    print(f"  wrote {args.out}  ({n_out} outliers > {args.outlier_z}sigma flagged)")


if __name__ == "__main__":
    main()
