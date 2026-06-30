#!/usr/bin/env python3
"""
common.py -- shared helpers for Stage A (manifest + scan selection).

Pure Python standard library only (csv, re, json, datetime). This is deliberate:
Stage A must run on a bare box (e.g. the download EC2) with no pandas/numpy, and
it is small enough that stdlib is plenty. Heavier stages run in containers.

Nothing here touches S3 or the network; that lives in s3keys.py / the CLIs.
"""

from __future__ import annotations

import csv
import json
import re
from datetime import datetime


# --------------------------------------------------------------------------- #
# IDs and BIDS labels
# --------------------------------------------------------------------------- #

def strip_nonalnum(s: str) -> str:
    """'941_S_7106' -> '941S7106'  (BIDS labels must be alphanumeric only)."""
    return re.sub(r"[^A-Za-z0-9]", "", s or "")


def bids_subject(raw_subject: str, scheme: str = "strip_nonalnum") -> str:
    """Map a raw study subject id to a BIDS 'sub-XXXX' label.

    scheme 'strip_nonalnum' -> remove non-alphanumerics (ADNI '941_S_7106'->'941S7106').
    scheme 'asis'           -> keep the id verbatim (OASIS 'OAS30001' is already a
                               valid BIDS label and matches the on-disk filenames).
    Either way an existing 'sub-' prefix is not doubled.
    """
    core = strip_nonalnum(raw_subject) if scheme == "strip_nonalnum" else (raw_subject or "")
    if core.startswith("sub-"):
        return core
    return f"sub-{core}"


# ImageID token ('I' + digits) delimited by string ends or any non-alphanumeric
# (note: underscore is NOT a boundary for \b since '_' is a word char, so the
# ADNI filename '..._I13710.dcm' needs this explicit class instead of \b).
IMAGE_ID_RE = re.compile(r"(?:^|[^A-Za-z0-9])(I\d+)(?![A-Za-z0-9])")


def parse_image_id(text: str):
    """Pull an ADNI/LONI ImageID ('I1619403') out of a string, or None."""
    if not text:
        return None
    m = IMAGE_ID_RE.search(text)
    return m.group(1) if m else None


# --------------------------------------------------------------------------- #
# Dates
# --------------------------------------------------------------------------- #

def parse_acq_date(raw: str):
    """
    Parse the study CSV 'Acq Date' (e.g. '9/09/2022') to a datetime.date.
    Also tolerates ISO 'YYYY-MM-DD' and the LONI path stamp
    'YYYY-MM-DD_HH_MM_SS.0'. Returns None if unparseable.
    """
    if not raw:
        return None
    raw = raw.strip()
    # LONI S3 path date folder: 2006-04-18_08_37_26.0
    m = re.match(r"(\d{4})-(\d{2})-(\d{2})", raw)
    if m:
        return datetime(int(m.group(1)), int(m.group(2)), int(m.group(3))).date()
    for fmt in ("%m/%d/%Y", "%m/%d/%y", "%Y-%m-%d", "%d/%m/%Y"):
        try:
            return datetime.strptime(raw, fmt).date()
        except ValueError:
            continue
    return None


def bids_session(raw_date: str):
    """'9/09/2022' -> 'ses-20220909'  (chronological BIDS session label)."""
    d = parse_acq_date(raw_date)
    if d is None:
        return None
    return "ses-" + d.strftime("%Y%m%d")


# --------------------------------------------------------------------------- #
# Selection rule engine (data-driven from config/datasets.json)
# --------------------------------------------------------------------------- #

def load_config(path: str) -> dict:
    with open(path) as fh:
        return json.load(fh)


def _search(pattern: str, text: str) -> bool:
    return re.search(pattern, text or "") is not None


def classify_tracer(description: str, modality: str, cfg: dict):
    """Return (tracer_name, isotope) for a PET description, else (None, None)."""
    for pat, name, iso in cfg.get("tracers", {}).get(modality, []):
        if _search(pat, description):
            return name, iso
    return None, None


def classify_pet_modality(description: str, cfg: dict):
    """
    For a PET series of *unknown* type (e.g. SCAN, where MRI/PET/FMRI is the only
    split and amyloid-vs-tau is not given), decide the modality from the series
    description. Returns (modality, tracer, isotope, reason):

        ("amyloid"/"tau", tracer, iso, "")     a single tracer family was identified
        (None, None, None, "pet-...")          ambiguous / unclassified -> manual review

    A *specific* tracer token (florbetaben, MK6240, ...) is authoritative; failing
    that, a family keyword (\\bamyloid\\b / \\btau\\b) assigns the modality with an
    empty tracer (to be confirmed downstream). Anything matching neither family
    (FDG, CT-only, perfusion) is returned unclassified rather than silently dropped.
    """
    d = description or ""
    amy_tracer, amy_iso = classify_tracer(d, "amyloid", cfg)
    tau_tracer, tau_iso = classify_tracer(d, "tau", cfg)
    amy_kw = _search(cfg["selection"]["amyloid"].get("include_regex", "a^"), d)
    tau_kw = _search(cfg["selection"]["tau"].get("include_regex", "a^"), d)
    # a specific tracer for one family suppresses the other family's loose keyword
    amy = bool(amy_tracer) or (amy_kw and not tau_tracer)
    tau = bool(tau_tracer) or (tau_kw and not amy_tracer)
    if amy and tau:
        return None, None, None, "pet-ambiguous"
    if amy:
        return "amyloid", amy_tracer or "", amy_iso or "", ""
    if tau:
        return "tau", tau_tracer or "", tau_iso or "", ""
    return None, None, None, "pet-unclassified"


def priority_score(description: str, rules: dict) -> int:
    """Sum the weights of every priority_regex that matches the description."""
    score = 0
    for pat, weight in rules.get("priority_regex", []):
        if _search(pat, description):
            score += int(weight)
    return score


def evaluate_scan(description: str, fmt: str, modality: str, cfg: dict):
    """
    Decide whether a single scan should be included.

    Returns a dict: {include: bool, reason: str, score: int}.
    Order of checks matters: drop_formats -> exclude_regex -> include_regex.
    """
    rules = cfg["selection"][modality]
    desc = description or ""
    fmt = (fmt or "").upper()

    if fmt in {f.upper() for f in rules.get("drop_formats", [])}:
        return {"include": False, "reason": f"dropped-format:{fmt}", "score": -999}

    if _search(rules.get("exclude_regex", "a^"), desc):
        return {"include": False, "reason": "matched-exclude", "score": -999}

    if not _search(rules.get("include_regex", "a^"), desc):
        return {"include": False, "reason": "no-include-match", "score": -999}

    return {"include": True, "reason": "included", "score": priority_score(desc, rules)}


# --------------------------------------------------------------------------- #
# CSV reading
# --------------------------------------------------------------------------- #

def read_study_csv(path: str):
    """Yield dict rows from a LONI/IDA study CSV (handles the quoted header)."""
    with open(path, newline="") as fh:
        for row in csv.DictReader(fh):
            yield {(k.strip() if k else k): (v.strip() if isinstance(v, str) else v)
                   for k, v in row.items()}
