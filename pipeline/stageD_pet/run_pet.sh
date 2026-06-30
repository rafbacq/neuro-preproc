#!/bin/bash
#
# Stage D: process ONE PET scan (amyloid or tau) to a smoothed SUVR in template
# space plus an ROI table. Reuses the lab's pet_preprocessing.sh +
# pet_registration.sh (vendored under vendor/tom_pet_registration) and the
# T1->template warp produced in Stage C.
#
# Pipeline:
#   1. pet_preprocessing.sh : zero negatives -> MCFLIRT realign frames -> average
#      -> smooth to target FWHM (8 mm) isotropic.
#   2. find the nearest-in-time T1 session's Stage-C derivatives
#      (T1 w/ skull, brain, brain mask, composite T1->template warp).
#   3. pet_registration.sh : rigid PET->T1, combine with T1->template warp,
#      resample to template, SUVR-normalise by the reference-region mask
#      (-K): whole cerebellum for amyloid, inferior cerebellar GM for tau.
#   4. extract ROI means (Centiloid target / Braak staging) into a CSV.
#
# Reference + atlas come from config so amyloid/tau and Centiloid/Braak differ.
#
# Usage:
#   run_pet.sh --bids-bucket B --deriv-bucket D \
#     --bids-sub sub-941S7085 --bids-ses ses-20230131 \
#     --modality tau --tracer flortaucipir \
#     --template /opt/templates/mni2009c/MNI_reference.nii.gz \
#     --ref-mask /opt/atlases/inferior_cerebellar_gm_MNI.nii.gz \
#     --roi-atlas /opt/atlases/braak_MNI.nii.gz \
#     --pet-fwhm 8 [--pet-tools /opt/pet] [--workdir /scratch]

set -euo pipefail

PET_FWHM=8
WORKDIR="${TMPDIR:-/tmp}/stageD.$$"
PET_TOOLS=""
SELF_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"

die() { echo "ERROR: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bids-bucket)  BIDS_BUCKET="$2"; shift 2;;
    --deriv-bucket) DERIV_BUCKET="$2"; shift 2;;
    --bids-sub)     BSUB="$2"; shift 2;;
    --bids-ses)     BSES="$2"; shift 2;;
    --modality)     MODALITY="$2"; shift 2;;
    --tracer)       TRACER="$2"; shift 2;;
    --template)     TEMPLATE="$2"; shift 2;;
    --ref-mask)     REF_MASK="$2"; shift 2;;
    --roi-atlas)    ROI_ATLAS="$2"; shift 2;;
    --pet-fwhm)     PET_FWHM="$2"; shift 2;;
    --pet-tools)    PET_TOOLS="$2"; shift 2;;
    --workdir)      WORKDIR="$2"; shift 2;;
    -h|--help)      grep '^#' "$0" | cut -c3-; exit 0;;
    *) die "unknown arg: $1";;
  esac
done

: "${BIDS_BUCKET:?}"; : "${DERIV_BUCKET:?}"; : "${BSUB:?}"; : "${BSES:?}"
: "${MODALITY:?}"; : "${TRACER:?}"; : "${TEMPLATE:?}"; : "${REF_MASK:?}"

# locate vendored PM scripts
[[ -z "$PET_TOOLS" ]] && PET_TOOLS="$SELF_DIR/../../vendor/tom_pet_registration"
PREP="$PET_TOOLS/pet_preprocessing.sh"
REG="$PET_TOOLS/pet_registration.sh"
[[ -f "$PREP" && -f "$REG" ]] || die "vendored PET scripts not found under $PET_TOOLS"

for t in aws fslmaths fslstats antsApplyTransforms mcflirt; do
  command -v "$t" >/dev/null || die "missing dependency: $t"
done

mkdir -p "$WORKDIR"; trap 'rm -rf "$WORKDIR"' EXIT
cd "$WORKDIR"

# ---- pull the PET image -------------------------------------------------- #
PETSTEM="${BSUB}_${BSES}_trc-${TRACER}_pet"
aws s3 cp --only-show-errors \
  "s3://$BIDS_BUCKET/$BSUB/$BSES/pet/${PETSTEM}.nii.gz" "./${PETSTEM}.nii.gz"
aws s3 cp --only-show-errors \
  "s3://$BIDS_BUCKET/$BSUB/$BSES/pet/${PETSTEM}.json" "./${PETSTEM}.json" || true

# ---- 1. preprocess (zero-neg, realign, average, smooth to FWHM) --------- #
PETPREP="$WORKDIR/${PETSTEM}_desc-preproc.nii.gz"
echo "[D] pet_preprocessing.sh (FWHM ${PET_FWHM})"
bash "$PREP" -i "./${PETSTEM}.nii.gz" -o "$PETPREP" -Z -C -A -S "$PET_FWHM" \
  -s "$PET_TOOLS/smooth_to_fwhm_3d.py"

# ---- 2. nearest T1 session's Stage-C derivatives ------------------------ #
# Map a session label to a sortable "day" number so PET can be matched to the
# nearest T1 across BOTH labelling schemes in this bucket: ses-YYYYMMDD
# (ADNI / dated SCAN) and ses-dNNNN (OASIS day-offset). Anything else (e.g.
# ses-<ImageID> when a SCAN date was de-identified) is unmatchable -> falls back
# to the single/only T1 session.
ses_to_day() {  # echoes an integer day key, or nothing if unmatchable
  local lbl="${1#ses-}"
  if [[ "$lbl" =~ ^[0-9]{8}$ ]]; then
    echo $(( $(date -d "$lbl" +%s 2>/dev/null || echo 0) / 86400 ))
  elif [[ "$lbl" =~ ^d[0-9]+$ ]]; then
    echo "${lbl#d}"
  fi
}

echo "[D] locating nearest T1 session under structural/$BSUB"
mapfile -t SESS < <(aws s3 ls "s3://$DERIV_BUCKET/structural/$BSUB/" \
  | awk '/ PRE /{print $2}' | tr -d '/' | grep -E '^ses-' | sort -u)
[[ ${#SESS[@]} -ge 1 ]] || die "no Stage-C structural derivatives for $BSUB"

best=""
# exact same-session match wins outright
for s in "${SESS[@]}"; do [[ "$s" == "$BSES" ]] && best="$s"; done
if [[ -z "$best" ]]; then
  petday="$(ses_to_day "$BSES")"
  if [[ -n "$petday" ]]; then
    bestdiff=99999999
    for s in "${SESS[@]}"; do
      d="$(ses_to_day "$s")"; [[ -n "$d" ]] || continue
      diff=$(( d - petday )); diff=${diff#-}
      if [[ "$diff" -lt "$bestdiff" ]]; then bestdiff="$diff"; best="$s"; fi
    done
    [[ -n "$best" ]] && echo "[D] matched T1 session: $best (|Δ|=${bestdiff} days)"
  fi
fi
if [[ -z "$best" ]]; then
  [[ ${#SESS[@]} -eq 1 ]] || echo "[D] WARNING: no time-based match for $BSES; using first of ${#SESS[@]} T1 sessions" >&2
  best="${SESS[0]}"
  echo "[D] using T1 session: $best (fallback)"
fi

# Stage-C (Option B) uploads explicit names under structural/<sub>/<ses>/.
DERIV="$WORKDIR/t1deriv"; mkdir -p "$DERIV"
aws s3 cp --recursive --only-show-errors \
  "s3://$DERIV_BUCKET/structural/$BSUB/$best/" "$DERIV/"
T1_HEAD="$DERIV/${BSUB}_${best}_desc-n4_T1w.nii.gz"
T1_BRAIN="$DERIV/${BSUB}_${best}_desc-brain_T1w.nii.gz"
T1_MASK="$DERIV/${BSUB}_${best}_desc-brainmask_mask.nii.gz"
WARP="$DERIV/${BSUB}_${best}_from-T1w_to-MNI152_mode-image_xfm.nii.gz"
[[ -f "$T1_BRAIN" && -f "$T1_MASK" && -f "$WARP" ]] || \
  die "incomplete Stage-C T1 derivatives for $best (need brain/mask/warp); got: $(ls "$DERIV" || true)"
[[ -f "$T1_HEAD" ]] || T1_HEAD="$T1_BRAIN"

# ---- 3. register PET -> template, SUVR-normalise ------------------------ #
REGOUT="$WORKDIR/petreg"; mkdir -p "$REGOUT"
echo "[D] pet_registration.sh (SUVR ref: $(basename "$REF_MASK"))"
bash "$REG" -i "$PETPREP" -t "$T1_HEAD" -b "$T1_BRAIN" -m "$T1_MASK" \
  -w "$WARP" -r "$TEMPLATE" -o "$REGOUT" -A ants -K "$REF_MASK" -P "$PETSTEM"

SUVR=$(find "$REGOUT" -name "*PostNormalized*.nii.gz" | head -1)
[[ -n "$SUVR" ]] || SUVR=$(find "$REGOUT" -name "*BrainRegisteredMNI*.nii.gz" | head -1)
[[ -n "$SUVR" ]] || die "no registered SUVR produced"

# ---- 4. ROI table -------------------------------------------------------- #
TABLE="$WORKDIR/${PETSTEM}_desc-suvr_roistats.csv"
echo "bids_sub,bids_ses,tracer,roi,mean_suvr,n_vox" > "$TABLE"
if [[ -n "${ROI_ATLAS:-}" && -f "$ROI_ATLAS" ]]; then
  echo "[D] extracting ROI means from $(basename "$ROI_ATLAS")"
  # one row per integer label in the atlas
  for lbl in $(fslstats "$ROI_ATLAS" -R | awk '{for(i=1;i<=$2;i++) print i}'); do
    fslmaths "$ROI_ATLAS" -thr "$lbl" -uthr "$lbl" -bin "$WORKDIR/_roi.nii.gz"
    read -r mean nvox < <(fslstats "$SUVR" -k "$WORKDIR/_roi.nii.gz" -M -V | awk '{print $1, $3}')
    [[ "${nvox:-0}" -gt 0 ]] && \
      echo "$BSUB,$BSES,$TRACER,$lbl,$mean,$nvox" >> "$TABLE"
  done
else
  # at minimum record the global cortical SUVR mean
  read -r gmean gvox < <(fslstats "$SUVR" -M -V | awk '{print $1, $3}')
  echo "$BSUB,$BSES,$TRACER,global,$gmean,$gvox" >> "$TABLE"
fi

# ---- upload ------------------------------------------------------------- #
DEST="s3://$DERIV_BUCKET/pet/$BSUB/$BSES"
echo "[D] uploading SUVR + table -> $DEST"
aws s3 cp --only-show-errors "$SUVR" "$DEST/$(basename "$SUVR")"
aws s3 cp --only-show-errors "$TABLE" "$DEST/$(basename "$TABLE")"
echo "[D] done: $PETSTEM"
