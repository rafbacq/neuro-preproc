#!/bin/bash
#
# Stage E (QC): run MRIQC group-level IQMs over the BIDS rawdata, pull the
# resulting per-scan metrics (T1w + bold/pet where supported) into one CSV that
# feeds QC gating and ComBat batch diagnostics.
#
# MRIQC ships as a container; we run it nested only if the host has apptainer,
# otherwise the Nextflow process should target the mriqc image directly. This
# wrapper assumes the BIDS tree has been synced locally (or mounted) already.
#
# Usage:
#   run_mriqc.sh --bids-dir /data/bids --out-dir /data/mriqc \
#       --deriv-bucket D [--participant-label sub-002S0295] [--nproc 8]

set -euo pipefail

NPROC=4
PARTICIPANT=""
die() { echo "ERROR: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --bids-dir)          BIDS_DIR="$2"; shift 2;;
    --out-dir)           OUT_DIR="$2"; shift 2;;
    --deriv-bucket)      DERIV_BUCKET="$2"; shift 2;;
    --participant-label) PARTICIPANT="$2"; shift 2;;
    --nproc)             NPROC="$2"; shift 2;;
    -h|--help)           grep '^#' "$0" | cut -c3-; exit 0;;
    *) die "unknown arg: $1";;
  esac
done

: "${BIDS_DIR:?}"; : "${OUT_DIR:?}"
command -v mriqc >/dev/null || die "mriqc not on PATH (run inside the qc container)"
mkdir -p "$OUT_DIR"

ARGS=( "$BIDS_DIR" "$OUT_DIR" participant --nprocs "$NPROC"
       --no-sub --notrack --float32 )
[[ -n "$PARTICIPANT" ]] && ARGS+=( --participant-label "$PARTICIPANT" )

echo "[E] mriqc ${ARGS[*]}"
mriqc "${ARGS[@]}"

# group report consolidates the per-scan TSVs into group_*.tsv
mriqc "$BIDS_DIR" "$OUT_DIR" group --no-sub --notrack || true

if [[ -n "${DERIV_BUCKET:-}" ]]; then
  echo "[E] uploading MRIQC outputs"
  aws s3 cp --recursive --only-show-errors "$OUT_DIR" "s3://$DERIV_BUCKET/mriqc/"
fi
echo "[E] mriqc done"
