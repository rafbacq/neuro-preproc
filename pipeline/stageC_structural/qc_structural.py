#!/usr/bin/env python3
"""
qc_structural.py -- the Stage C quality-control GATE.

This is the safety net that turns "trust the tools" into "verify every scan".
It is called by run_t1_structural.sh after the two steps most likely to fail
silently on heterogeneous clinical data:

  * brainmask  -- after DeepMRSeg/DLICV skull stripping. Checks the intracranial
                  volume is physiologically plausible and that the mask is not
                  bleeding to the field-of-view edges (the classic skull-strip
                  failure mode), and renders a mask-on-T1 overlay PNG.

  * registration -- after warping a brain into MNI space. Checks the warped image
                  actually agrees with the template (masked correlation + Dice of
                  brain masks) and renders an edges-on-template overlay PNG.

Design:
  * Numeric metrics use only numpy + nibabel (always present in the ants
    container) and ARE the gate. The overlay PNGs use nilearn/matplotlib and are
    best-effort: if plotting libs are missing or fail, metrics/verdict still work.
  * Verdict is written to JSON and signalled via exit code so the bash wrapper
    can either hard-gate (abort the subject) or just record a warning:
        exit 0 = PASS, 3 = WARN, 4 = FAIL, 1 = usage/IO error.
  * Thresholds are CLI-overridable so they can be tuned per-cohort without code
    changes.

Usage:
    qc_structural.py brainmask --t1 T1.nii.gz --mask mask.nii.gz \
        --json out.json --png out.png --label sub-X_ses-Y
    qc_structural.py registration --moving warpedToMNI.nii.gz --ref MNI.nii.gz \
        [--ref-mask MNIbrain.nii.gz] --json out.json --png out.png --label ...
"""

from __future__ import annotations

import argparse
import json
import sys

import numpy as np
import nibabel as nib


# --------------------------------------------------------------------------- #
# helpers
# --------------------------------------------------------------------------- #

def _load(path):
    img = nib.load(path)
    return img, np.asanyarray(img.dataobj)


def _voxvol_ml(img):
    """Voxel volume in millilitres (cm^3)."""
    zooms = img.header.get_zooms()[:3]
    return float(np.prod(zooms)) / 1000.0


def _border_fraction(mask_bin):
    """Fraction of mask voxels lying in the outer 2-voxel shell of the volume.

    A well-extracted brain sits inside the FOV; a high value means the mask
    reaches the image edges -- typically neck/skull/noise left in by a failed
    strip, or a FOV cropping the brain.
    """
    if mask_bin.sum() == 0:
        return 1.0
    shell = np.zeros_like(mask_bin, dtype=bool)
    shell[:2, :, :] = shell[-2:, :, :] = True
    shell[:, :2, :] = shell[:, -2:, :] = True
    shell[:, :, :2] = shell[:, :, -2:] = True
    return float((mask_bin & shell).sum()) / float(mask_bin.sum())


def _verdict(checks):
    """checks: list of (name, ok_pass, ok_warn, value). Worst level wins."""
    level = "PASS"
    failed = []
    for name, ok_pass, ok_warn, value in checks:
        if not ok_warn:
            level = "FAIL"
            failed.append(name)
        elif not ok_pass and level != "FAIL":
            level = "WARN"
            failed.append(name)
    return level, failed


EXIT = {"PASS": 0, "WARN": 3, "FAIL": 4}


def _write(args, result):
    result["label"] = args.label
    result["check"] = args.check
    if args.json:
        with open(args.json, "w") as fh:
            json.dump(result, fh, indent=2)
    print(json.dumps({k: result[k] for k in ("check", "label", "verdict", "flags")}))
    return EXIT[result["verdict"]]


# --------------------------------------------------------------------------- #
# overlay PNGs (best effort)
# --------------------------------------------------------------------------- #

def _png_brainmask(t1_path, mask_path, png_path, title):
    try:
        import matplotlib
        matplotlib.use("Agg")
        from nilearn import plotting
        d = plotting.plot_anat(t1_path, display_mode="ortho", title=title,
                               dim=-0.3)
        d.add_contours(mask_path, levels=[0.5], colors="r")
        d.savefig(png_path)
        d.close()
        return True
    except Exception as e:  # noqa: BLE001 -- QC PNG must never break the gate
        print(f"[qc] (png skipped: {e})", file=sys.stderr)
        return False


def _png_registration(moving_path, ref_path, png_path, title):
    try:
        import matplotlib
        matplotlib.use("Agg")
        from nilearn import plotting
        d = plotting.plot_anat(moving_path, display_mode="ortho", title=title,
                               dim=-0.3)
        d.add_edges(ref_path)  # template edges over the warped brain
        d.savefig(png_path)
        d.close()
        return True
    except Exception as e:  # noqa: BLE001
        print(f"[qc] (png skipped: {e})", file=sys.stderr)
        return False


# --------------------------------------------------------------------------- #
# checks
# --------------------------------------------------------------------------- #

def check_brainmask(args):
    img, data = _load(args.mask)
    mask_bin = data > 0.5
    icv_ml = float(mask_bin.sum()) * _voxvol_ml(img)
    border = _border_fraction(mask_bin)
    coverage = float(mask_bin.sum()) / float(mask_bin.size)

    checks = [
        # name,            PASS band,                    WARN(hard-fail) band
        ("icv_ml",   args.icv_warn_lo <= icv_ml <= args.icv_warn_hi,
                     args.icv_fail_lo <= icv_ml <= args.icv_fail_hi, icv_ml),
        ("border",   border <= args.border_warn,
                     border <= args.border_fail, border),
        ("coverage", 0.05 <= coverage <= 0.60,
                     0.01 <= coverage <= 0.75, coverage),
    ]
    verdict, flags = _verdict(checks)
    result = {
        "verdict": verdict, "flags": flags,
        "metrics": {"icv_ml": round(icv_ml, 1), "border_fraction": round(border, 4),
                    "coverage_fraction": round(coverage, 4),
                    "n_voxels": int(mask_bin.sum())},
        "thresholds": {"icv_warn": [args.icv_warn_lo, args.icv_warn_hi],
                       "icv_fail": [args.icv_fail_lo, args.icv_fail_hi],
                       "border_warn": args.border_warn, "border_fail": args.border_fail},
    }
    if args.png:
        result["png"] = _png_brainmask(args.t1, args.mask, args.png,
                                       f"{args.label} brainmask [{verdict}]")
    return _write(args, result)


def check_registration(args):
    mimg, mov = _load(args.moving)
    rimg, ref = _load(args.ref)
    if mov.shape != ref.shape:
        result = {"verdict": "FAIL", "flags": ["shape_mismatch"],
                  "metrics": {"moving_shape": list(mov.shape), "ref_shape": list(ref.shape)}}
        return _write(args, result)

    if args.ref_mask:
        _, rm = _load(args.ref_mask)
        roi = rm > 0.5
    else:
        roi = ref > (0.1 * np.percentile(ref[ref > 0], 95) if (ref > 0).any() else 0)

    a = mov[roi].astype(np.float64)
    b = ref[roi].astype(np.float64)
    if a.size < 100 or a.std() == 0 or b.std() == 0:
        corr = 0.0
    else:
        corr = float(np.corrcoef(a, b)[0, 1])

    # Dice of (warped>0) vs ref ROI -- brain-extent agreement in template space
    mov_bin = mov > (0.1 * np.percentile(mov[mov > 0], 95)) if (mov > 0).any() else mov > 1e9
    inter = float((mov_bin & roi).sum())
    dice = 2.0 * inter / (float(mov_bin.sum()) + float(roi.sum()) + 1e-9)

    checks = [
        ("corr", corr >= args.corr_warn, corr >= args.corr_fail, corr),
        ("dice", dice >= args.dice_warn, dice >= args.dice_fail, dice),
    ]
    verdict, flags = _verdict(checks)
    result = {
        "verdict": verdict, "flags": flags,
        "metrics": {"masked_correlation": round(corr, 4), "dice": round(dice, 4)},
        "thresholds": {"corr_warn": args.corr_warn, "corr_fail": args.corr_fail,
                       "dice_warn": args.dice_warn, "dice_fail": args.dice_fail},
    }
    if args.png:
        result["png"] = _png_registration(args.moving, args.ref, args.png,
                                          f"{args.label} reg [{verdict}]")
    return _write(args, result)


# --------------------------------------------------------------------------- #
# CLI
# --------------------------------------------------------------------------- #

def main():
    ap = argparse.ArgumentParser(description="Stage C structural QC gate")
    ap.add_argument("check", choices=["brainmask", "registration"])
    ap.add_argument("--json"); ap.add_argument("--png"); ap.add_argument("--label", default="")
    # brainmask
    ap.add_argument("--t1"); ap.add_argument("--mask")
    ap.add_argument("--icv-warn-lo", type=float, default=1000.0)
    ap.add_argument("--icv-warn-hi", type=float, default=2300.0)
    ap.add_argument("--icv-fail-lo", type=float, default=700.0)
    ap.add_argument("--icv-fail-hi", type=float, default=2700.0)
    ap.add_argument("--border-warn", type=float, default=0.010)
    ap.add_argument("--border-fail", type=float, default=0.050)
    # registration
    ap.add_argument("--moving"); ap.add_argument("--ref"); ap.add_argument("--ref-mask")
    ap.add_argument("--corr-warn", type=float, default=0.60)
    ap.add_argument("--corr-fail", type=float, default=0.40)
    ap.add_argument("--dice-warn", type=float, default=0.85)
    ap.add_argument("--dice-fail", type=float, default=0.70)
    args = ap.parse_args()

    try:
        if args.check == "brainmask":
            if not (args.t1 and args.mask):
                ap.error("brainmask needs --t1 and --mask")
            sys.exit(check_brainmask(args))
        else:
            if not (args.moving and args.ref):
                ap.error("registration needs --moving and --ref")
            sys.exit(check_registration(args))
    except FileNotFoundError as e:
        print(f"[qc] ERROR: {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == "__main__":
    main()
