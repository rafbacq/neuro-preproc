#!/bin/bash
#
# skullstrip.sh -- pluggable brain extraction for Stage C. One interface, several
# backends, so the pipeline is NOT locked to any single (possibly finicky) tool:
#
#   --method deepmrseg  the lab's DeepMRSeg / DLICV (vendor script) -- PM-exact
#   --method synthstrip FreeSurfer SynthStrip (mri_synthstrip) -- robust, any-contrast
#   --method hdbet      HD-BET (MIC-DKFZ) -- deep-learning, strong on clinical/pathology
#   --method bet        FSL BET -- classical, ALWAYS present (zero extra deps)
#
# Every backend produces the SAME two outputs (brain mask + skull-stripped brain),
# so run_t1_structural.sh and the QC gate don't care which one ran. If the chosen
# method's tool is missing it fails LOUD (never silently continues).
#
# Usage:
#   skullstrip.sh --method synthstrip -i T1n4.nii.gz -m brainmask.nii.gz -b brain.nii.gz
#
# (-m and -b are both produced; -C is passed through to the DeepMRSeg backend for
#  CHPC module loading.)

set -euo pipefail

METHOD=hdbet
CHPC=0
SELF_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
VENDOR_T1="${VENDOR_T1_DIR:-$SELF_DIR/../../vendor/tom_t1_pipeline2}"

die() { echo "ERROR(skullstrip): $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --method) METHOD="$2"; shift 2;;
    -i) IN="$2"; shift 2;;
    -m) MASK="$2"; shift 2;;
    -b) BRAIN="$2"; shift 2;;
    -C) CHPC=1; shift;;
    -h|--help) grep '^#' "$0" | cut -c3-; exit 0;;
    *) die "unknown arg: $1";;
  esac
done

: "${IN:?-i input T1 required}"; : "${MASK:?-m mask output required}"; : "${BRAIN:?-b brain output required}"
[[ -f "$IN" ]] || die "input not found: $IN"
need() { command -v "$1" >/dev/null || die "method '$METHOD' needs '$1' (not found in this image)"; }

case "$METHOD" in
  deepmrseg)
    [[ -f "$VENDOR_T1/skullstripping_deepmrseg.sh" ]] || die "vendor deepmrseg script missing"
    need deepmrseg_apply
    args=(-i "$IN" -m "$MASK" -b "$BRAIN"); [[ "$CHPC" == 1 ]] && args+=(-C)
    bash "$VENDOR_T1/skullstripping_deepmrseg.sh" "${args[@]}"
    ;;

  synthstrip)
    need mri_synthstrip
    # SynthStrip writes the stripped brain (-o) and the binary mask (-m) directly.
    mri_synthstrip -i "$IN" -o "$BRAIN" -m "$MASK"
    ;;

  hdbet)
    need hd-bet
    # HD-BET writes <out> (brain) and a sibling mask; normalise its name to $MASK.
    local_out="$BRAIN"
    hd-bet -i "$IN" -o "$local_out" -device cpu --disable_tta 2>/dev/null \
      || hd-bet -i "$IN" -o "$local_out"          # newer CLI ignores the cpu flags
    hbmask=""
    for cand in "${local_out%.nii.gz}_mask.nii.gz" "${local_out%.nii.gz}_bet_mask.nii.gz" \
                "$(dirname "$local_out")"/*_mask.nii.gz; do
      [[ -f "$cand" ]] && { hbmask="$cand"; break; }
    done
    [[ -n "$hbmask" ]] || die "hd-bet produced no mask next to $local_out"
    [[ "$hbmask" == "$MASK" ]] || cp "$hbmask" "$MASK"
    ;;

  bet)
    need bet
    # FSL BET: -m writes <BRAIN>_mask.nii.gz; -R robust centre estimation.
    bet "$IN" "$BRAIN" -m -R -f 0.5
    betmask="${BRAIN%.nii.gz}_mask.nii.gz"
    [[ -f "$betmask" ]] || die "bet produced no mask ($betmask)"
    [[ "$betmask" == "$MASK" ]] || mv "$betmask" "$MASK"
    ;;

  *) die "unknown --method '$METHOD' (deepmrseg|synthstrip|hdbet|bet)";;
esac

[[ -s "$MASK" && -s "$BRAIN" ]] || die "method '$METHOD' did not produce mask+brain"
echo "[skullstrip:$METHOD] -> mask=$MASK brain=$BRAIN"
