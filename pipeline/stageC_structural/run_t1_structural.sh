#!/bin/bash
#
# Stage C (Option B): longitudinal structural processing for ONE subject, built
# from the lab's VALIDATED modular steps (not the antsLongitudinalCorticalThickness
# monolith). Every step is explicit, inspectable, and QC-gated.
#
# Per subject, for each session:
#     1. preskullstripping.sh        reorient (RPI) + N4 bias correction
#     2. skullstripping_deepmrseg.sh DeepMRSeg / DLICV brain extraction  --> [QC: brainmask]
#     3. segmentation_fast.sh        FSL FAST GM/WM/CSF PVEs (native space)
# Then, to place everything in a common space WITHOUT longitudinal bias:
#     4. build an unbiased within-subject template (SST) from the session brains
#        (antsMultivariateTemplateConstruction2; SST = the single brain if N==1)
#     5. register SST -> MNI once with SyN                                --> [QC: registration]
#     6. for each session: register session-brain -> SST with SyN, then COMPOSE
#        session->SST->MNI into one displacement field (deterministic transform
#        names -- no globbing antsCT output), and run the fixed process_gm_ants.sh
#        to warp+Jacobian-modulate+smooth the GM PVE into MNI (VBM input).        [QC: registration]
#
# This directly answers the two gaps in the monolithic version: skull stripping is
# the explicit DeepMRSeg step you can eyeball, and the transform plumbing is
# deterministic and fail-loud instead of guessing antsCT filenames.
#
# Heavy ANTs/FSL step; runs in the `ants` container (>=8 GB, ~1-3 h/subject).
#
# Usage:
#   run_t1_structural.sh --bids-bucket B --deriv-bucket D --bids-sub sub-OAS30001 \
#       --mni-brain /opt/templates/MNI152NLin2009cAsym_brain.nii.gz \
#       [--mni-mask  /opt/templates/MNI152NLin2009cAsym_brainmask.nii.gz] \
#       [--qc-mode gate|warn] [--threads 8] [--smoothing-sigma 2.54] \
#       [--template-iterations 4] [--workdir /scratch]
#
# --qc-mode gate (default): a session that FAILs brain-mask QC is quarantined
#   (recorded, skipped downstream) instead of silently producing garbage; a
#   FAILed SST->MNI registration aborts the subject. --qc-mode warn records
#   verdicts but processes everything.

set -euo pipefail

SMOOTH_SIGMA=2.54
THREADS="${ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS:-4}"
TPL_ITERS=4
QC_MODE=gate
SKULLSTRIP=hdbet   # deepmrseg|synthstrip|hdbet|bet (see skullstrip.sh)
WORKDIR="${TMPDIR:-/tmp}/stageC.$$"
SELF_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
VENDOR_T1="${VENDOR_T1_DIR:-$SELF_DIR/../../vendor/tom_t1_pipeline2}"
MNI_BRAIN=""
MNI_MASK=""

die() { echo "ERROR: $*" >&2; exit 1; }
log() { echo "[C] $*" >&2; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bids-bucket)        BIDS_BUCKET="$2"; shift 2;;
    --deriv-bucket)       DERIV_BUCKET="$2"; shift 2;;
    --bids-sub)           BSUB="$2"; shift 2;;
    --mni-brain)          MNI_BRAIN="$2"; shift 2;;
    --mni-mask)           MNI_MASK="$2"; shift 2;;
    --qc-mode)            QC_MODE="$2"; shift 2;;
    --skullstrip)         SKULLSTRIP="$2"; shift 2;;
    --threads)            THREADS="$2"; shift 2;;
    --smoothing-sigma)    SMOOTH_SIGMA="$2"; shift 2;;
    --template-iterations) TPL_ITERS="$2"; shift 2;;
    --vendor-t1-dir)      VENDOR_T1="$2"; shift 2;;
    --workdir)            WORKDIR="$2"; shift 2;;
    -h|--help)            grep '^#' "$0" | cut -c3-; exit 0;;
    *) die "unknown arg: $1";;
  esac
done

: "${BIDS_BUCKET:?}"; : "${DERIV_BUCKET:?}"; : "${BSUB:?}"
[[ -n "$MNI_BRAIN" ]] || MNI_BRAIN="${FSLDIR:-/opt/fsl}/data/standard/MNI152_T1_1mm_brain.nii.gz"
[[ -f "$MNI_BRAIN" ]] || die "MNI brain template not found: $MNI_BRAIN (pass --mni-brain)"

for t in aws antsRegistrationSyN.sh antsApplyTransforms antsMultivariateTemplateConstruction2.sh \
         N4BiasFieldCorrection fast fslmaths 3dresample python3; do
  command -v "$t" >/dev/null || die "missing dependency: $t"
done
PRESKULL="$VENDOR_T1/preskullstripping.sh"
SKULLSTRIP_SH="$SELF_DIR/skullstrip.sh"          # pluggable brain extraction
FASTSEG="$VENDOR_T1/segmentation_fast.sh"
REG2MNI="$VENDOR_T1/brain_registration_ants.sh"
PROCESS_GM="$SELF_DIR/process_gm_ants.sh"
for s in "$PRESKULL" "$SKULLSTRIP_SH" "$FASTSEG" "$REG2MNI" "$PROCESS_GM" "$SELF_DIR/qc_structural.py"; do
  [[ -f "$s" ]] || die "required script not found: $s"
done

export ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS="$THREADS"
mkdir -p "$WORKDIR"; trap 'rm -rf "$WORKDIR"' EXIT
IN="$WORKDIR/in"; NAT="$WORKDIR/native"; SST="$WORKDIR/sst"; MNI="$WORKDIR/mni"
QCDIR="$WORKDIR/qc"; DERIV="$WORKDIR/deriv"
mkdir -p "$IN" "$NAT" "$SST" "$MNI" "$QCDIR" "$DERIV"
QC_CSV="$QCDIR/${BSUB}_qc.csv"
echo "bids_sub,session,check,verdict,flags,detail_json" > "$QC_CSV"

# run the QC gate; append a row; echo the verdict. Never aborts here -- the caller
# decides what a verdict means (so a bad scan is recorded, never silently dropped).
run_qc() {  # run_qc <session> <check> <png> -- remaining args passed to qc_structural.py
  local ses="$1" check="$2" png="$3"; shift 3
  local js="$QCDIR/${BSUB}_${ses}_${check}.json"
  local verdict
  set +e
  python3 "$SELF_DIR/qc_structural.py" "$check" --label "${BSUB}_${ses}" \
      --json "$js" --png "$png" "$@" >/dev/null 2>"$QCDIR/${BSUB}_${ses}_${check}.log"
  local rc=$?
  set -e
  case $rc in
    0) verdict=PASS;; 3) verdict=WARN;; 4) verdict=FAIL;; *) verdict=ERROR;;
  esac
  local flags=""
  [[ -f "$js" ]] && flags=$(python3 -c "import json,sys;print('|'.join(json.load(open(sys.argv[1])).get('flags',[])))" "$js" 2>/dev/null || true)
  echo "$BSUB,$ses,$check,$verdict,$flags,$(basename "$js")" >> "$QC_CSV"
  echo "$verdict"
}

# ---- gather all sessions' primary T1 for this subject ------------------------ #
log "pulling T1w sessions for $BSUB from s3://$BIDS_BUCKET/$BSUB/"
aws s3 cp --recursive --only-show-errors \
  --exclude "*" --include "${BSUB}_*_T1w.nii.gz" \
  "s3://$BIDS_BUCKET/$BSUB/" "$IN/" || true
mapfile -t T1S < <(find "$IN" -name "${BSUB}_*_T1w.nii.gz" | sort)
[[ ${#T1S[@]} -ge 1 ]] || die "no T1w found for $BSUB under s3://$BIDS_BUCKET/$BSUB/"
log "found ${#T1S[@]} session(s)"

# ---- per-session native processing: preskull -> DLICV -> [QC] -> FAST -------- #
declare -a SES_LABELS BRAINS GMS OK_SES
for t1 in "${T1S[@]}"; do
  base="$(basename "$t1" .nii.gz)"               # e.g. sub-OAS30001_ses-d0129_T1w
  ses="$(echo "$base" | sed -E 's/.*_(ses-[A-Za-z0-9]+)_.*/\1/')"
  [[ "$ses" == ses-* ]] || ses="ses-$(echo "$base" | md5sum | cut -c1-8)"
  sd="$NAT/$ses"; mkdir -p "$sd"
  log "[$ses] preskullstripping (reorient + N4)"
  "$PRESKULL" -i "$t1" -o "$sd/n4.nii.gz" >/dev/null
  [[ -f "$sd/n4.nii.gz" ]] || die "[$ses] preskullstripping produced no output"

  log "[$ses] skull stripping (method=$SKULLSTRIP)"
  "$SKULLSTRIP_SH" --method "$SKULLSTRIP" \
    -i "$sd/n4.nii.gz" -m "$sd/brainmask.nii.gz" -b "$sd/brain.nii.gz" >/dev/null
  [[ -s "$sd/brainmask.nii.gz" && -s "$sd/brain.nii.gz" ]] || die "[$ses] skull strip produced no mask/brain"

  v=$(run_qc "$ses" brainmask "$QCDIR/${BSUB}_${ses}_brainmask.png" \
        --t1 "$sd/n4.nii.gz" --mask "$sd/brainmask.nii.gz")
  log "[$ses] brainmask QC = $v"
  if [[ "$v" == "FAIL" && "$QC_MODE" == "gate" ]]; then
    log "[$ses] QUARANTINED (brainmask FAIL, qc-mode=gate) -- recorded, skipping session"
    continue
  fi

  log "[$ses] FAST tissue segmentation"
  "$FASTSEG" -i "$sd/brain.nii.gz" -g "$sd/gm_pve.nii.gz" -w "$sd/wm_pve.nii.gz" -c "$sd/csf_pve.nii.gz" >/dev/null
  [[ -s "$sd/gm_pve.nii.gz" ]] || die "[$ses] FAST produced no GM PVE"

  SES_LABELS+=("$ses"); BRAINS+=("$sd/brain.nii.gz"); GMS+=("$sd/gm_pve.nii.gz"); OK_SES+=("$ses")
done
[[ ${#OK_SES[@]} -ge 1 ]] || die "all sessions failed QC/segmentation for $BSUB"
log "${#OK_SES[@]} session(s) passed native processing"

# ---- build the unbiased within-subject template (SST) ----------------------- #
SST_BRAIN="$SST/sst_brain.nii.gz"
if [[ ${#BRAINS[@]} -eq 1 ]]; then
  log "single session -> SST = that brain (cross-sectional)"
  cp "${BRAINS[0]}" "$SST_BRAIN"
else
  log "building within-subject template from ${#BRAINS[@]} brains (antsMultivariateTemplateConstruction2)"
  ( cd "$SST" && antsMultivariateTemplateConstruction2.sh -d 3 -o "sst_" \
      -c 0 -i "$TPL_ITERS" -g 0.2 -t SyN -m CC -n 0 -f 6x4x2x1 -s 3x2x1x0 \
      "${BRAINS[@]}" >/dev/null )
  [[ -s "$SST/sst_template0.nii.gz" ]] || die "SST construction produced no template"
  cp "$SST/sst_template0.nii.gz" "$SST_BRAIN"
fi

# ---- register SST -> MNI (SyN) once; QC it ---------------------------------- #
log "registering SST -> MNI (SyN)"
"$REG2MNI" -i "$SST_BRAIN" -r "$MNI_BRAIN" \
  -o "$SST/sst_in_mni.nii.gz" -a "$SST/sst2mni_affine.mat" \
  -w "$SST/sst2mni_warp.nii.gz" -c "$SST/sst2mni_combo.nii.gz" >/dev/null
[[ -s "$SST/sst2mni_combo.nii.gz" ]] || die "SST->MNI registration produced no composite warp"

qc_args=(--moving "$SST/sst_in_mni.nii.gz" --ref "$MNI_BRAIN")
[[ -n "$MNI_MASK" && -f "$MNI_MASK" ]] && qc_args+=(--ref-mask "$MNI_MASK")
v=$(run_qc "sst" registration "$QCDIR/${BSUB}_sst_registration.png" "${qc_args[@]}")
log "SST->MNI registration QC = $v"
if [[ "$v" == "FAIL" && "$QC_MODE" == "gate" ]]; then
  aws s3 cp --only-show-errors "$QC_CSV" "s3://$DERIV_BUCKET/qc/structural/$BSUB/$(basename "$QC_CSV")" || true
  aws s3 cp --recursive --only-show-errors "$QCDIR/" "s3://$DERIV_BUCKET/qc/structural/$BSUB/" || true
  die "SST->MNI registration FAILed (qc-mode=gate) -- subject $BSUB aborted; QC uploaded"
fi

# ---- per-session: session->SST->MNI compose -> VBM (process_gm) -------------- #
N_DONE=0
for idx in "${!OK_SES[@]}"; do
  ses="${OK_SES[$idx]}"
  brain="${BRAINS[$idx]}"; gm="${GMS[$idx]}"
  od="$DERIV/$ses"; mkdir -p "$od"

  if [[ ${#BRAINS[@]} -eq 1 ]]; then
    # SST IS this brain -> session->MNI is exactly the SST->MNI transform
    COMPOSITE="$SST/sst2mni_combo.nii.gz"
  else
    log "[$ses] registering session brain -> SST (SyN)"
    pfx="$MNI/${ses}_to_sst_"
    antsRegistrationSyN.sh -d 3 -m "$brain" -f "$SST_BRAIN" -o "$pfx" -t s -j 0 -n "$THREADS" >/dev/null
    s2s_aff="${pfx}0GenericAffine.mat"; s2s_warp="${pfx}1Warp.nii.gz"
    [[ -s "$s2s_aff" && -s "$s2s_warp" ]] || die "[$ses] session->SST registration outputs missing"
    # Compose session->SST->MNI into ONE displacement field (outer stage listed first).
    COMPOSITE="$MNI/${ses}_to_mni_composite.nii.gz"
    antsApplyTransforms -d 3 -r "$MNI_BRAIN" \
      -t "$SST/sst2mni_combo.nii.gz" -t "$s2s_warp" -t "$s2s_aff" \
      -o "[$COMPOSITE,1]" -v 1 >/dev/null
    [[ -s "$COMPOSITE" ]] || die "[$ses] composite session->MNI warp not created"
  fi

  # QC each session's actual placement in MNI (warp the brain and compare)
  brain_mni="$MNI/${ses}_brain_in_mni.nii.gz"
  antsApplyTransforms -d 3 -i "$brain" -r "$MNI_BRAIN" -t "$COMPOSITE" -o "$brain_mni" >/dev/null
  qc_args=(--moving "$brain_mni" --ref "$MNI_BRAIN")
  [[ -n "$MNI_MASK" && -f "$MNI_MASK" ]] && qc_args+=(--ref-mask "$MNI_MASK")
  v=$(run_qc "$ses" registration "$QCDIR/${BSUB}_${ses}_registration.png" "${qc_args[@]}")
  log "[$ses] session->MNI registration QC = $v"
  if [[ "$v" == "FAIL" && "$QC_MODE" == "gate" ]]; then
    log "[$ses] QUARANTINED (registration FAIL) -- recorded, skipping VBM output"
    continue
  fi

  log "[$ses] VBM: warp+modulate+smooth GM into MNI (process_gm_ants.sh)"
  VBM_GM="$od/${BSUB}_${ses}_space-MNI152_desc-gmModulatedSmoothed_probseg.nii.gz"
  "$PROCESS_GM" -i "$gm" -r "$MNI_BRAIN" -w "$COMPOSITE" -o "$VBM_GM" -s "$SMOOTH_SIGMA" \
      -A "$od/${BSUB}_${ses}_space-MNI152_desc-gmWarped_probseg.nii.gz" >/dev/null
  [[ -s "$VBM_GM" ]] || die "[$ses] process_gm produced no modulated-smoothed GM"

  # stage native + MNI derivatives for upload. The N4 head, brain, brain mask and
  # the composite T1->MNI warp are exactly what Stage D (PET) reuses, so emit them
  # with explicit BIDS-ish names (no antsCT-convention globbing downstream).
  sd="$(dirname "$brain")"
  cp "$sd/n4.nii.gz"        "$od/${BSUB}_${ses}_desc-n4_T1w.nii.gz"
  cp "$brain"              "$od/${BSUB}_${ses}_desc-brain_T1w.nii.gz"
  cp "$sd/brainmask.nii.gz" "$od/${BSUB}_${ses}_desc-brainmask_mask.nii.gz"
  cp "$gm"                 "$od/${BSUB}_${ses}_desc-gmPVE_probseg.nii.gz"
  cp "$brain_mni"          "$od/${BSUB}_${ses}_space-MNI152_desc-brain_T1w.nii.gz"
  cp "$COMPOSITE"          "$od/${BSUB}_${ses}_from-T1w_to-MNI152_mode-image_xfm.nii.gz"
  N_DONE=$((N_DONE+1))
done

# ---- upload derivatives + QC ------------------------------------------------ #
log "uploading derivatives + QC for $BSUB ($N_DONE session VBM maps)"
aws s3 cp --recursive --only-show-errors "$DERIV/" "s3://$DERIV_BUCKET/structural/$BSUB/" || true
aws s3 cp --recursive --only-show-errors "$QCDIR/" "s3://$DERIV_BUCKET/qc/structural/$BSUB/" || true
if [[ ${#BRAINS[@]} -gt 1 ]]; then
  aws s3 cp --only-show-errors "$SST_BRAIN" "s3://$DERIV_BUCKET/structural/$BSUB/${BSUB}_desc-withinSubjectTemplate.nii.gz" || true
fi

log "done: $BSUB -- ${#OK_SES[@]} session(s) processed, $N_DONE VBM map(s); QC -> s3://$DERIV_BUCKET/qc/structural/$BSUB/"
