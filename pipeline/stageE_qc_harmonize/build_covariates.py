#!/usr/bin/env python3
"""
build_covariates.py -- assemble the per-scan covariate table that longitudinal
ComBat (longcombat.R) needs: batch (scanner/site) to HARMONIZE, and biological
variables to PRESERVE (age, sex, diagnosis, + education/APOE where available).

Covariates come from whatever source actually carries them for each dataset:
  * ADNI / HABS-HD : the LONI study CSV already in the worklist (Age, Sex, Group).
  * OASIS-3        : OASIS3_demographics.csv (sex/educ/APOE/AgeatEntry) + the UDS
                     D1 diagnosis form, joined per session by day-offset.
  * SCAN (NACC)    : the ADSP-PHC Demographics_Diagnosis table by NACCID.

Sex is harmonized to M/F and diagnosis to {CN, MCI, AD, DementiaOther, Other},
so the `dx_harmonized` column is comparable across cohorts. The ComBat *batch*
should be the scanner; per-scan scanner is only known after Stage B writes the
BIDS JSON (Manufacturer/Model), so `batch` defaults to the dataset and can be
overridden with --scanner-map (bids_sub,bids_ses,scanner) once those exist.

    python3 build_covariates.py --worklist worklist_selected.csv --out covariates.csv \
        [--oasis-demo OASIS3_demographics.csv] [--oasis-dx OASIS3_UDSd1_diagnoses.csv] \
        [--adsp-demo NACC_ADSP_PHC_Demographics_Diagnosis_2026.02.18.csv] \
        [--scanner-map scanners.csv]

Missing sources are tolerated: those rows get covar_source=none and blank fields,
and coverage is reported so gaps are visible (never silently imputed).
"""

from __future__ import annotations

import argparse
import csv
import os
import re
import sys
from collections import defaultdict

# Column names align with longcombat.R defaults (--batch scanner, --preserve
# age,sex,dx[,icv]); `icv` is appended later by merging Stage-C output.
OUT_FIELDS = ["bids_sub", "bids_ses", "dataset", "modality", "tracer",
              "age", "sex", "dx", "dx_raw", "education", "apoe",
              "scanner", "covar_source"]

SEX12 = {"1": "M", "2": "F"}
ADSP_DX = {"1": "CN", "2": "MCI", "3": "AD", "4": "DementiaOther", "5": "Other"}


def _f(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def harmonize_sex(v):
    if not v:
        return ""
    v = str(v).strip()
    if v in SEX12:
        return SEX12[v]
    u = v.upper()
    if u in ("M", "MALE"):
        return "M"
    if u in ("F", "FEMALE"):
        return "F"
    return ""


def harmonize_adni_group(g):
    g = (g or "").upper().replace(" ", "")
    if g in ("CN", "SMC", "NL", "CONTROL", "NORMAL"):
        return "CN"
    if "MCI" in g or g in ("EMCI", "LMCI"):
        return "MCI"
    if g in ("AD", "DEMENTIA", "DEMENTED"):
        return "AD"
    return g or ""


def ses_day(bids_ses):
    """OASIS 'ses-d2430' -> 2430; else None."""
    m = re.match(r"ses-d(\d+)$", bids_ses or "")
    return int(m.group(1)) if m else None


# --------------------------------------------------------------------------- #
# source loaders
# --------------------------------------------------------------------------- #

def load_oasis_demo(path):
    """OASISID -> {sex, educ, apoe, age_entry}."""
    out = {}
    if not path or not os.path.isfile(path):
        return out
    for r in csv.DictReader(open(path)):
        sid = r.get("OASISID") or r.get("OASIS_ID")
        if not sid:
            continue
        out[sid] = {"sex": harmonize_sex(r.get("GENDER")),
                    "educ": r.get("EDUC", ""), "apoe": r.get("APOE", ""),
                    "age_entry": _f(r.get("AgeatEntry"))}
    return out


def load_oasis_dx(path):
    """OASISID -> sorted list of (day, dx_harmonized) from the UDS D1 form."""
    out = defaultdict(list)
    if not path or not os.path.isfile(path):
        return out
    for r in csv.DictReader(open(path)):
        sid = r.get("OASISID")
        day = _f(r.get("days_to_visit"))
        if not sid or day is None:
            continue
        norm = r.get("NORMCOG", ""); dem = r.get("DEMENTED", "")
        probad = r.get("PROBAD", "")
        mci = any(r.get(k, "") in ("1", "1.0") for k in
                  ("MCIAMEM", "MCIAPLUS", "MCINON1", "MCINON2", "IMPNOMCI"))
        if norm in ("1", "1.0"):
            dx = "CN"
        elif dem in ("1", "1.0"):
            dx = "AD" if probad in ("1", "1.0") else "DementiaOther"
        elif mci:
            dx = "MCI"
        else:
            dx = ""
        out[sid].append((int(day), dx))
    for sid in out:
        out[sid].sort()
    return out


def load_adsp_demo(path):
    """NACCID -> {sex, educ, visits:[(age,dx)], latest_dx}."""
    out = {}
    if not path or not os.path.isfile(path):
        return out
    tmp = defaultdict(lambda: {"sex": "", "educ": "", "visits": [], "latest_dx": ""})
    for r in csv.DictReader(open(path)):
        nid = r.get("NACCID")
        if not nid:
            continue
        d = tmp[nid]
        d["sex"] = d["sex"] or harmonize_sex(r.get("PHC_Sex"))
        d["educ"] = d["educ"] or r.get("PHC_Education", "")
        age = _f(r.get("PHC_Age_Diagnosis"))
        dx = ADSP_DX.get((r.get("PHC_Diagnosis") or "").strip(), "")
        if age is not None or dx:
            d["visits"].append((age, dx))
        ld = ADSP_DX.get((r.get("PHC_Latest_Diagnosis") or "").strip(), "")
        if ld:
            d["latest_dx"] = ld
    return dict(tmp)


def nearest_dx(day_dx_list, target_day):
    if not day_dx_list:
        return ""
    best = min(day_dx_list, key=lambda t: abs(t[0] - target_day))
    return best[1]


# --------------------------------------------------------------------------- #
# main
# --------------------------------------------------------------------------- #

def main():
    ap = argparse.ArgumentParser(description="Assemble ComBat covariate table")
    ap.add_argument("--worklist", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--oasis-demo"); ap.add_argument("--oasis-dx")
    ap.add_argument("--adsp-demo"); ap.add_argument("--scanner-map")
    args = ap.parse_args()

    oasis_demo = load_oasis_demo(args.oasis_demo)
    oasis_dx = load_oasis_dx(args.oasis_dx)
    adsp_demo = load_adsp_demo(args.adsp_demo)

    scanner = {}
    if args.scanner_map and os.path.isfile(args.scanner_map):
        for r in csv.DictReader(open(args.scanner_map)):
            scanner[(r["bids_sub"], r["bids_ses"])] = r.get("scanner", "")

    rows_in = list(csv.DictReader(open(args.worklist)))
    out_rows = []
    cover = defaultdict(lambda: {"n": 0, "age": 0, "sex": 0, "dx": 0})

    for r in rows_in:
        ds = r["dataset"]
        cov = {f: "" for f in OUT_FIELDS}
        cov.update(bids_sub=r["bids_sub"], bids_ses=r["bids_ses"], dataset=ds,
                   modality=r["modality"], tracer=r.get("tracer", ""),
                   scanner=ds, covar_source="none")

        if ds in ("ADNI", "HABSHD"):
            cov["age"] = r.get("age", "")
            cov["sex"] = harmonize_sex(r.get("sex"))
            cov["dx_raw"] = r.get("group", "")
            cov["dx"] = harmonize_adni_group(r.get("group"))
            cov["covar_source"] = "loni-csv"

        elif ds == "OASIS":
            sid = r["bids_sub"].replace("sub-", "")
            d = oasis_demo.get(sid)
            day = ses_day(r["bids_ses"])
            if d:
                cov["sex"] = d["sex"]; cov["education"] = d["educ"]; cov["apoe"] = d["apoe"]
                if d["age_entry"] is not None and day is not None:
                    cov["age"] = round(d["age_entry"] + day / 365.25, 1)
                cov["covar_source"] = "oasis"
            if day is not None:
                dxh = nearest_dx(oasis_dx.get(sid, []), day)
                cov["dx"] = dxh; cov["dx_raw"] = dxh

        elif ds == "SCAN":
            nid = r["bids_sub"].replace("sub-", "")
            d = adsp_demo.get(nid)
            if d:
                cov["sex"] = d["sex"]; cov["education"] = d["educ"]
                cov["dx"] = d["latest_dx"]; cov["dx_raw"] = d["latest_dx"]
                ages = [a for a, _ in d["visits"] if a is not None]
                # no scan date in SCAN keys -> baseline age (documented approximation)
                if ages:
                    cov["age"] = round(min(ages), 1)
                cov["covar_source"] = "adsp-phc"

        if (r["bids_sub"], r["bids_ses"]) in scanner:
            cov["scanner"] = scanner[(r["bids_sub"], r["bids_ses"])]

        out_rows.append(cov)
        c = cover[ds]; c["n"] += 1
        c["age"] += bool(str(cov["age"]).strip())
        c["sex"] += bool(cov["sex"]); c["dx"] += bool(cov["dx"])

    os.makedirs(os.path.dirname(os.path.abspath(args.out)) or ".", exist_ok=True)
    with open(args.out, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=OUT_FIELDS)
        w.writeheader(); w.writerows(out_rows)

    print(f"wrote {args.out}  ({len(out_rows)} rows)")
    print(f"\n{'dataset':10} {'n':>7} {'age%':>6} {'sex%':>6} {'dx%':>6}")
    for ds in sorted(cover):
        c = cover[ds]; n = c["n"] or 1
        print(f"{ds:10} {c['n']:7d} {100*c['age']//n:5d}% {100*c['sex']//n:5d}% {100*c['dx']//n:5d}%")


if __name__ == "__main__":
    main()
