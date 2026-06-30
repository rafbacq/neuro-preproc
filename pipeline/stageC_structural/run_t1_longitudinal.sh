#!/bin/bash
#
# Stage C: longitudinal structural processing for ONE subject (all sessions).
#
# Strategy (matches the planned design):
#   - Build a Single Subject Template (SST) and per-timepoint segmentations with
#     antsLongitudinalCorticalThickness.sh, registered into the group/MNI template.
#   - For each timepoint, take the GM posterior (PVE) and the composite warp
#     TP -> SST -> template, and run the fixed process_gm_ants.sh to produce
#     warped + Jacobian-modulated + smoothed GM in template space (VBM input).
#   - Do the same for CSF (process_csf_ants.sh from the lab pipeline).
#
# Heavy ANTs step; meant to run in the `ants` container on Batch (>=16 GB, hours).
# Template / priors paths come from config so we can swap MNI152NLin2009cAsym.
#
# Usage:
#   run_t1_longitudinal.sh --bids-bucket B --deriv-bucket D \
#       --bids-sub sub-002S0295 --template-dir /opt/templates/mni2009c \
#       [--workdir /scratch] [--threads 8] [--smoothing-sigma 2.54]
#
# Expects in --template-dir (OASIS/MNI-style, as antsCorticalThickness wants):
#   T_template0.nii.gz                         brain-extracted template
#   T_template0_BrainCerebellumProbabilityMask.nii.gz
#   T_template0_BrainCerebellumRegistrationMask.nii.gz
#   Priors/priors%d.nii.gz                     6-class priors (CSF,GM,WM,...)
#   MNI_reference.nii.gz                       final common space for VBM

set -euo pipefail

SMOOTH_SIGMA=2.54
THREADS="${ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS:-4}"
WORKDIR="${TMPDIR:-/tmp}/stageC.$$"
SELF_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"

die() { echo "ERROR: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bids-bucket)     BIDS_BUCKET="$2"; shift 2;;
    --deriv-bucket)    DERIV_BUCKET="$2"; shift 2;;
    --bids-sub)        BSUB="$2"; shift 2;;
    --template-dir)    TPLDIR="$2"; shift 2;;
    --workdir)         WORKDIR="$2"; shift 2;;
    --threads)         THREADS="$2"; shift 2;;
    --smoothing-sigma) SMOOTH_SIGMA="$2"; shift 2;;
    -h|--help)         grep '^#' "$0" | cut -c3-; exit 0;;
    *) die "unknown arg: $1";;
  esac
done

: "${BIDS_BUCKET:?}"; : "${DERIV_BUCKET:?}"; : "${BSUB:?}"; : "${TPLDIR:?}"
for t in aws antsLongitudinalCorticalThickness.sh antsApplyTransforms fslmaths; do
  command -v "$t" >/dev/null || die "missing dependency: $t"
done
[[ -f "$SELF_DIR/process_gm_ants.sh" ]] || die "process_gm_ants.sh not next to this script"

export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS="$THREADS"
mkdir -p "$WORKDIR"; trap 'rm -rf "$WORKDIR"' EXIT
IN="$WORKDIR/in"; OUT="$WORKDIR/out"; mkdir -p "$IN" "$OUT"

# ---- gather all sessions' T1 for this subject --------------------------- #
echo "[C] pulling T1w sessions for $BSUB"
aws s3 cp --recursive --only-show-errors \
  --exclude "*" --include "${BSUB}_*_T1w.nii.gz" \
  "s3://$BIDS_BUCKET/$BSUB/" "$IN/" || true
mapfile -t T1S < <(find "$IN" -name "${BSUB}_*_T1w.nii.gz" | sort)
[[ ${#T1S[@]} -ge 1 ]] || die "no T1w found for $BSUB"
echo "[C] found ${#T1S[@]} timepoints"

# ---- longitudinal cortical thickness / SST ------------------------------ #
# -c 0 => run serially in-process (Nextflow/Batch handles parallelism across subjects)
echo "[C] antsLongitudinalCorticalThickness.sh (${#T1S[@]} TPs)"
antsLongitudinalCorticalThickness.sh \
  -d 3 \
  -e "$TPLDIR/T_template0.nii.gz" \
  -m "$TPLDIR/T_template0_BrainCerebellumProbabilityMask.nii.gz" \
  -f "$TPLDIR/T_template0_BrainCerebellumRegistrationMask.nii.gz" \
  -p "$TPLDIR/Priors/priors%d.nii.gz" \
  -o "$OUT/${BSUB}_" \
  -c 0 \
  "${T1S[@]}"

MNIREF="$TPLDIR/MNI_reference.nii.gz"
[[ -f "$MNIREF" ]] || MNIREF="$TPLDIR/T_template0.nii.gz"

# ---- per-timepoint VBM tail --------------------------------------------- #
# antsLong output naming: ${BSUB}_<tp>/ with BrainSegmentationPosteriors2 (GM)
# and the composite SubjectToTemplate warp. Indices follow the priors order
# (1=CSF, 2=GM, 3=WM in the standard 6-class layout).
shopt -s nullglob
TP=0
for tpdir in "$OUT/${BSUB}_"*/; do
  [[ -d "$tpdir" ]] || continue
  GM_PVE=$(find "$tpdir" -name "*BrainSegmentationPosteriors2.nii.gz" | head -1)
  CSF_PVE=$(find "$tpdir" -name "*BrainSegmentationPosteriors1.nii.gz" | head -1)
  WARP=$(find "$tpdir" -name "*SubjectToTemplate*Warp.nii.gz" ! -name "*Inverse*" | head -1)
  AFFINE=$(find "$tpdir" -name "*SubjectToTemplate*GenericAffine.mat" | head -1)
  [[ -n "$GM_PVE" && -n "$WARP" ]] || { echo "[C] skip $tpdir (missing GM/warp)"; continue; }

  # compose the TP->template transform list for antsApplyTransforms (warp then affine)
  COMPOSITE="$tpdir/composite_to_template.nii.gz"
  antsApplyTransforms -d 3 -r "$MNIREF" \
    -t "$WARP" ${AFFINE:+-t "$AFFINE"} \
    -o [ "$COMPOSITE",1 ] -v 1

  TPNAME="$(basename "$tpdir")"
  VBM_GM="$OUT/${TPNAME}_space-template_desc-gmModulatedSmoothed_probseg.nii.gz"
  echo "[C] VBM tail for $TPNAME"
  "$SELF_DIR/process_gm_ants.sh" \
    -i "$GM_PVE" -r "$MNIREF" -w "$COMPOSITE" -o "$VBM_GM" -s "$SMOOTH_SIGMA"

  # upload derivatives (GM PVE native, composite warp, VBM GM) for this TP
  aws s3 cp --recursive --only-show-errors "$tpdir" \
    "s3://$DERIV_BUCKET/structural/$BSUB/$TPNAME/"
  aws s3 cp --only-show-errors "$VBM_GM" \
    "s3://$DERIV_BUCKET/vbm/$BSUB/$TPNAME/$(basename "$VBM_GM")"
  TP=$((TP+1))
done
echo "[C] done: $BSUB ($TP timepoints processed)"
