#!/bin/bash
# Convenience wrapper for Stage A (scan selection). Pure stdlib python; no S3.
#
#   ./run_stageA.sh                       # all enabled datasets -> ./out
#   ./run_stageA.sh --manifest m.jsonl    # also cross-check against S3 inventory
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &>/dev/null && pwd)"
DATADIR="${DATADIR:-/home/ubuntu}"   # where the study CSVs live
OUTDIR="${OUTDIR:-$ROOT/out}"
exec python3 "$ROOT/pipeline/stageA/select_scans.py" \
    --config "$ROOT/config/datasets.json" \
    --datadir "$DATADIR" --outdir "$OUTDIR" "$@"
