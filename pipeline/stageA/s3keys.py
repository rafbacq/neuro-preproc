#!/usr/bin/env python3
"""
s3keys.py -- parse and inventory raw-bucket S3 keys.

The raw bucket layout (confirmed read-only on the live bucket) is:

    <MODALITY_PREFIX>/<SUBJECT>/<SeriesDescription>/<YYYY-MM-DD_HH_MM_SS.0>/<ImageID>/<file>.dcm

e.g.
    T1W/ADNI/002_S_0295/MP-RAGE/2006-04-18_08_37_26.0/I13710/ADNI_..._I13710.dcm
    HABSHD_T1W/HABS_HD/9999/SWI_Images/2019-04-08_.../I1152168/....dcm

The leaf folder is the ImageID (I#####), which is also embedded in the DICOM
filename. ImageID is the unambiguous join key back to the study CSV's
"Image Data ID" column -- we never rely on the (lossy, encoding-dependent)
SeriesDescription folder or the time-stamped date folder for joining.

parse_s3_key() is a pure function (unit-tested offline). The walk_* functions
are thin wrappers over the AWS CLI so the inventory can be built without boto3.
"""

from __future__ import annotations

import json
import re
import subprocess
from dataclasses import dataclass, asdict


# <root...>/<subject>/<series>/<datestamp>/<ImageID>/<filename>
_KEY_RE = re.compile(
    r"""^(?P<root>.+?)/
         (?P<subject>[^/]+)/
         (?P<series>[^/]+)/
         (?P<datestamp>[^/]+)/
         (?P<image_id>I\d+)/
         (?P<filename>[^/]+)$""",
    re.VERBOSE,
)


@dataclass
class KeyParts:
    root: str
    subject: str
    series: str
    datestamp: str
    image_id: str
    filename: str
    prefix: str  # everything up to and including the ImageID folder, trailing '/'


def parse_s3_key(key: str):
    """Parse one object key into KeyParts, or None if it doesn't match layout."""
    m = _KEY_RE.match(key)
    if not m:
        return None
    d = m.groupdict()
    prefix = key[: key.rindex(d["filename"])]  # drop the filename, keep trailing '/'
    return KeyParts(prefix=prefix, **d)


def datestamp_to_date(datestamp: str):
    """'2006-04-18_08_37_26.0' -> '2006-04-18' (None if it doesn't lead with a date)."""
    m = re.match(r"(\d{4}-\d{2}-\d{2})", datestamp or "")
    return m.group(1) if m else None


# --------------------------------------------------------------------------- #
# SCAN layout:  scan/<MRI|PET|FMRI>/SCAN_<NACCID>_<ImageID>_<desc>/<file>.dcm
# Everything we need for selection (subject, ImageID, description) is in the
# single series-folder name; there is no subject/date nesting and no study CSV.
# --------------------------------------------------------------------------- #

_SCAN_FOLDER_RE = re.compile(
    r"^SCAN_(?P<subject>[A-Za-z0-9]+)_(?P<image_id>I\d+)_(?P<desc>.*?)/?$"
)


@dataclass
class ScanSeries:
    subject: str       # e.g. NACC000133
    image_id: str      # e.g. I11226236
    description: str    # series description, underscores preserved
    modality_dir: str   # MRI | PET | FMRI
    s3_prefix: str      # scan/<modality_dir>/<folder>/  (exact, trailing '/')


def parse_scan_folder(folder: str, modality_dir: str, s3_root: str = "scan"):
    """Parse one SCAN series-folder name into a ScanSeries, or None if unmatched."""
    name = folder.strip().rstrip("/")
    m = _SCAN_FOLDER_RE.match(name + "/")
    if not m:
        return None
    d = m.groupdict()
    return ScanSeries(
        subject=d["subject"],
        image_id=d["image_id"],
        description=d["desc"].replace("_", " ").strip(),
        modality_dir=modality_dir,
        s3_prefix=f"{s3_root}/{modality_dir}/{name}/",
    )


# --------------------------------------------------------------------------- #
# OASIS-3 layout:  oasis3/<T1w|PET_*>/<SUBJ>_<MR|TRC>_d<off>/<scan>/<bidsname>
# The files are already NIfTI with BIDS-style names, which we trust directly:
#   sub-OAS30001_ses-d0129_run-01_T1w.nii.gz
#   sub-OAS30001_ses-d2430_acq-AV45_pet.nii.gz
# --------------------------------------------------------------------------- #

@dataclass
class OasisImage:
    subject: str        # OAS30001
    session: str        # d0129  (day-offset; we keep it verbatim as ses label)
    run: str            # '01' or ''
    acq: str            # 'AV45' (PET tracer) / 'hippocampus' (partial T1) / ''
    echo: str           # '1' or ''  (multi-echo T1 variants)
    suffix: str         # T1w | pet
    mod_dir: str        # T1w | PET_AV45 | ...
    s3_prefix: str      # oasis3/<mod>/<sess>/<scan>/  (exact, trailing '/')
    filename: str       # the .nii.gz basename
    stem: str           # filename without .nii.gz  (unique id within OASIS)


def parse_oasis_key(key: str, s3_root: str = "oasis3"):
    """
    Parse one OASIS object key (.nii.gz) into an OasisImage, or None.

    Parses BIDS entities by *tokenising* the filename (key-value pairs joined by
    '_', suffix last) rather than a fixed-order regex, because OASIS-3 mixes two
    real-world variants: the session entity is written as both 'ses-' and 'sess-',
    and 'run-'/'acq-' appear in either order. Tokenising tolerates both and any
    extra entities (rec-, echo-, ...) without dropping the scan.
    """
    if not key.endswith(".nii.gz"):
        return None
    parts = key.split("/")
    if len(parts) < 2 or parts[0] != s3_root:
        return None
    fname = parts[-1]
    stem = fname[: -len(".nii.gz")]
    toks = stem.split("_")
    if len(toks) < 2:
        return None
    suffix = toks[-1]
    if suffix not in ("T1w", "pet"):
        return None
    ent = {}
    for t in toks[:-1]:
        if "-" in t:
            k, v = t.split("-", 1)
            ent[k.lower()] = v
    subject = ent.get("sub")
    session = ent.get("ses") or ent.get("sess")
    if not subject or not session:
        return None
    return OasisImage(
        subject=subject,
        session=session,
        run=ent.get("run", ""),
        acq=ent.get("acq", ""),
        echo=ent.get("echo", ""),
        suffix=suffix,
        mod_dir=parts[1],
        s3_prefix=key[: key.rindex(fname)],
        filename=fname,
        stem=stem,
    )


# --------------------------------------------------------------------------- #
# Inventory: aggregate object keys -> one record per scan (ImageID)
# --------------------------------------------------------------------------- #

def inventory_from_lines(lines):
    """
    Build a scan inventory from an iterable of S3 *object keys* (one per line),
    e.g. the output of `aws s3 ls --recursive <bucket>/<prefix>` after taking
    the 4th whitespace-column. Returns {image_id: record}.

    Memory-light: only one dict entry per scan, not per .dcm file.
    """
    inv = {}
    for raw in lines:
        key = raw.strip()
        if not key or not key.endswith(".dcm"):
            continue
        parts = parse_s3_key(key)
        if parts is None:
            continue
        rec = inv.get(parts.image_id)
        if rec is None:
            inv[parts.image_id] = {
                "image_id": parts.image_id,
                "subject_dir": parts.subject,
                "series_dir": parts.series,
                "datestamp": parts.datestamp,
                "path_date": datestamp_to_date(parts.datestamp),
                "s3_prefix": parts.prefix,
                "n_dcm": 1,
            }
        else:
            rec["n_dcm"] += 1
    return inv


def aws_ls_recursive_keys(bucket: str, prefix: str):
    """
    Yield object keys under s3://<bucket>/<prefix> via the AWS CLI.

    NOTE: this hits S3 (read-only). It is intentionally NOT called by the
    offline tests. For a 7.78M-object bucket prefer running it once per
    modality and caching the key list to a file, then feed build_manifest.py
    with --from-listing.
    """
    proc = subprocess.Popen(
        ["aws", "s3", "ls", "--recursive", f"s3://{bucket}/{prefix}"],
        stdout=subprocess.PIPE, text=True,
    )
    for line in proc.stdout:
        # columns: <date> <time> <size> <key>
        cols = line.split(None, 3)
        if len(cols) == 4:
            yield cols[3].rstrip("\n")
    proc.wait()


def aws_ls_common_prefixes(bucket: str, prefix: str):
    """
    Yield the immediate child 'folder' names (CommonPrefixes) under
    s3://<bucket>/<prefix> via `aws s3 ls` (read-only, delimited -- does NOT
    enumerate every object). Used to list SCAN series folders cheaply: one call
    per modality dir returns all series names, which already carry subject +
    ImageID + description, so no per-DICOM listing is needed for selection.
    """
    proc = subprocess.Popen(
        ["aws", "s3", "ls", f"s3://{bucket}/{prefix}"],
        stdout=subprocess.PIPE, text=True,
    )
    for line in proc.stdout:
        line = line.strip()
        if line.startswith("PRE "):
            yield line[4:].rstrip("/")
    proc.wait()


def read_listing(path: str):
    """Read a cached listing file (one folder name or one object key per line)."""
    out = []
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if line:
                out.append(line)
    return out


def write_manifest(inv: dict, out_path: str):
    """Write the inventory as line-delimited JSON (one scan per line)."""
    with open(out_path, "w") as fh:
        for image_id in sorted(inv):
            fh.write(json.dumps(inv[image_id]) + "\n")


def read_manifest(path: str):
    """Read a manifest written by write_manifest back into {image_id: record}."""
    inv = {}
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if line:
                rec = json.loads(line)
                inv[rec["image_id"]] = rec
    return inv
