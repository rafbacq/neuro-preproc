#!/bin/bash
#
# Stage B: one scan, raw input in S3 -> NIfTI(+JSON) in BIDS layout in the
# *rawdata-bids* bucket. Called once per worklist row (Nextflow stageB, or by
# hand). It NEVER writes to the raw bucket.
#
# Two input formats (worklist column `input_format`):
#   dicom  (ADNI, HABSHD, SCAN) -- download *.dcm, convert with dcm2niix.
#   nifti  (OASIS)              -- already NIfTI + BIDS-named: copy through
#                                  (no dcm2niix), augment provenance, optional deface.
#
# Prefix resolution:
#   --s3-prefix <p>   use this EXACT prefix (SCAN/OASIS: Stage A already resolved
#                     it from the listing). If omitted, the prefix is resolved by
#                     globbing the unique ImageID under --modality-prefix/--subject
#                     (ADNI/HABSHD).
#
# Deferred session (SCAN): if --bids-ses is empty, it is derived AFTER conversion
# from the DICOM AcquisitionDate (ses-YYYYMMDD); if the date was de-identified
# away, it falls back to ses-<ImageID> (still unique per acquisition, so the
# longitudinal Stage C still groups a subject's scans correctly).
#
# Usage:
#   dcm_to_bids.sh --raw-bucket RAW --bids-bucket BIDS \
#     [--input-format dicom|nifti] [--s3-prefix scan/MRI/SCAN_..._MPRAGE/] \
#     [--modality-prefix T1W/ADNI --subject 002_S_0295 --image-id I13722] \
#     --bids-sub sub-002S0295 [--bids-ses ses-20060418] \
#     --modality T1w [--tracer flortaucipir] [--deface] [--workdir /scratch]

set -euo pipefail

DEFACE=0
INPUT_FORMAT=dicom
WORKDIR="${TMPDIR:-/tmp}/stageB.$$"
TRACER=""
S3_PREFIX=""
MODPREFIX=""
SUBJECT=""
IMAGE_ID=""
BSES=""

die() { echo "ERROR: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --raw-bucket)      RAW_BUCKET="$2"; shift 2;;
    --bids-bucket)     BIDS_BUCKET="$2"; shift 2;;
    --input-format)    INPUT_FORMAT="$2"; shift 2;;
    --s3-prefix)       S3_PREFIX="$2"; shift 2;;
    --modality-prefix) MODPREFIX="$2"; shift 2;;
    --subject)         SUBJECT="$2"; shift 2;;
    --image-id)        IMAGE_ID="$2"; shift 2;;
    --bids-sub)        BSUB="$2"; shift 2;;
    --bids-ses)        BSES="$2"; shift 2;;
    --modality)        MODALITY="$2"; shift 2;;
    --tracer)          TRACER="$2"; shift 2;;
    --deface)          DEFACE=1; shift;;
    --workdir)         WORKDIR="$2"; shift 2;;
    -h|--help)         grep '^#' "$0" | cut -c3-; exit 0;;
    *) die "unknown arg: $1";;
  esac
done

: "${RAW_BUCKET:?}"; : "${BIDS_BUCKET:?}"; : "${BSUB:?}"; : "${MODALITY:?}"
for t in aws jq; do command -v "$t" >/dev/null || die "missing dependency: $t"; done

mkdir -p "$WORKDIR"
trap 'rm -rf "$WORKDIR"' EXIT
DLDIR="$WORKDIR/dl"; NIIDIR="$WORKDIR/nii"
mkdir -p "$DLDIR" "$NIIDIR"

# ---- 1. resolve the exact S3 prefix ------------------------------------------ #
if [[ -n "$S3_PREFIX" ]]; then
  EXACT_PREFIX="$S3_PREFIX"
else
  : "${MODPREFIX:?--s3-prefix or --modality-prefix required}"; : "${SUBJECT:?}"; : "${IMAGE_ID:?}"
  echo "[B] resolving S3 prefix for $IMAGE_ID under $MODPREFIX/$SUBJECT/"
  EXACT_PREFIX=$(aws s3 ls --recursive "s3://$RAW_BUCKET/$MODPREFIX/$SUBJECT/" \
    | awk '{print $4}' | grep -m1 "/$IMAGE_ID/" \
    | sed -E "s#(.*/$IMAGE_ID/).*#\1#") || true
  [[ -n "${EXACT_PREFIX:-}" ]] || die "could not locate ImageID $IMAGE_ID in raw bucket"
fi
echo "[B] exact prefix: $EXACT_PREFIX  (format=$INPUT_FORMAT)"

# ---- BIDS subdir / suffix for this modality ---------------------------------- #
case "$MODALITY" in
  T1w)        SUBDIR="anat"; SUFFIX="T1w";;
  amyloid|tau) SUBDIR="pet"; SUFFIX="pet"
              [[ -n "$TRACER" ]] || die "PET modality requires --tracer";;
  *) die "unknown modality: $MODALITY";;
esac

upload_one() {  # upload_one <local-file>
  local f="$1" dest="s3://$BIDS_BUCKET/${BSUB}/${BSES}/${SUBDIR}/$(basename "$1")"
  echo "[B] uploading -> $dest"
  aws s3 cp --only-show-errors "$f" "$dest"
}

if [[ "$INPUT_FORMAT" == "nifti" ]]; then
  # ===== OASIS-style passthrough: already NIfTI + BIDS-named ================== #
  # Copy through (no dcm2niix) but RENAME to the canonical derivative stem so
  # Stages C/D see identical inputs whatever the source dataset.
  [[ -n "$BSES" ]] || die "nifti passthrough requires --bids-ses (OASIS carries it)"
  case "$MODALITY" in
    T1w)         STEM="${BSUB}_${BSES}_T1w";;
    amyloid|tau) STEM="${BSUB}_${BSES}_trc-${TRACER}_pet";;
  esac
  aws s3 cp --recursive --only-show-errors \
    --exclude "*" --include "*.nii.gz" --include "*.json" --include "*.tsv" \
    "s3://$RAW_BUCKET/$EXACT_PREFIX" "$DLDIR/"
  SRC_NII=$(find "$DLDIR" -name "*${SUFFIX}.nii.gz" | head -1)
  [[ -n "$SRC_NII" ]] || SRC_NII=$(find "$DLDIR" -name "*.nii.gz" | head -1)
  [[ -n "$SRC_NII" ]] || die "no NIfTI found under $EXACT_PREFIX"
  SRC_JSON="${SRC_NII%.nii.gz}.json"
  SRC_TSV="${SRC_NII%.nii.gz}.tsv"

  NII="$NIIDIR/${STEM}.nii.gz"; JSON="$NIIDIR/${STEM}.json"
  cp "$SRC_NII" "$NII"
  [[ -f "$SRC_JSON" ]] && cp "$SRC_JSON" "$JSON" || echo '{}' > "$JSON"
  [[ -f "$SRC_TSV" ]] && cp "$SRC_TSV" "$NIIDIR/${STEM}.tsv"

  if [[ "$DEFACE" == 1 && "$MODALITY" == "T1w" ]]; then
    command -v pydeface >/dev/null || die "--deface requested but pydeface missing"
    echo "[B] defacing"; pydeface "$NII" --outfile "$NII" --force
  fi
  tmp=$(mktemp)
  jq --arg src "s3://$RAW_BUCKET/$EXACT_PREFIX" --arg orig "$(basename "$SRC_NII")" \
     --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
     '. + {RawSource:$src, OriginalFilename:$orig, ImportDate:$date, ConversionSoftware:"passthrough(oasis-nifti)"}' \
     "$JSON" > "$tmp" && mv "$tmp" "$JSON"

  upload_one "$NII"
  upload_one "$JSON"
  [[ -f "$NIIDIR/${STEM}.tsv" ]] && upload_one "$NIIDIR/${STEM}.tsv"
  echo "[B] done (passthrough): $STEM -> ${BSUB}/${BSES}/${SUBDIR}/"
  exit 0
fi

# ===== DICOM -> NIfTI (ADNI / HABSHD / SCAN) ================================== #
command -v dcm2niix >/dev/null || die "missing dependency: dcm2niix"
aws s3 cp --recursive --only-show-errors \
  --exclude "*" --include "*.dcm" "s3://$RAW_BUCKET/$EXACT_PREFIX" "$DLDIR/"
NDCM=$(find "$DLDIR" -name '*.dcm' | wc -l)
echo "[B] downloaded $NDCM DICOM files"
[[ "$NDCM" -gt 0 ]] || die "no DICOM downloaded"

# convert to a temp stem first; we may not know the session label yet (SCAN)
dcm2niix -z y -b y -o "$NIIDIR" -f "tmp_%p_%s" "$DLDIR" >/dev/null
NII=$(find "$NIIDIR" -name "*.nii.gz" | head -1)
[[ -n "$NII" ]] || die "dcm2niix produced no NIfTI"
JSON="${NII%.nii.gz}.json"

# resolve a deferred (SCAN) session from the DICOM date, else fall back to ImageID
if [[ -z "$BSES" ]]; then
  ACQDATE=""
  [[ -f "$JSON" ]] && ACQDATE=$(jq -r '(.AcquisitionDateTime // .AcquisitionDate // empty)' "$JSON" 2>/dev/null | tr -d '-' | cut -c1-8)
  if [[ "$ACQDATE" =~ ^[0-9]{8}$ ]]; then
    BSES="ses-$ACQDATE"
  elif [[ -n "$IMAGE_ID" ]]; then
    BSES="ses-$IMAGE_ID"
  else
    BSES="ses-$(echo "$EXACT_PREFIX" | grep -oE 'I[0-9]+' | head -1)"
  fi
  [[ "$BSES" == ses-* && "$BSES" != "ses-" ]] || die "could not derive a session label"
  echo "[B] derived session label: $BSES"
fi

# final BIDS name
case "$MODALITY" in
  T1w)         STEM="${BSUB}_${BSES}_T1w";;
  amyloid|tau) STEM="${BSUB}_${BSES}_trc-${TRACER}_pet";;
esac
FINAL_NII="$NIIDIR/${STEM}.nii.gz"; FINAL_JSON="$NIIDIR/${STEM}.json"
mv "$NII" "$FINAL_NII"
[[ -f "$JSON" ]] && mv "$JSON" "$FINAL_JSON"

# provenance
if [[ -f "$FINAL_JSON" ]]; then
  tmp=$(mktemp)
  jq --arg src "s3://$RAW_BUCKET/$EXACT_PREFIX" --arg iid "${IMAGE_ID:-}" \
     --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
     '. + {RawSource:$src, ImageID:$iid, ConversionDate:$date, ConversionSoftware:"dcm2niix"}' \
     "$FINAL_JSON" > "$tmp" && mv "$tmp" "$FINAL_JSON"
fi

if [[ "$DEFACE" == 1 && "$MODALITY" == "T1w" ]]; then
  command -v pydeface >/dev/null || die "--deface requested but pydeface missing"
  echo "[B] defacing"; pydeface "$FINAL_NII" --outfile "$FINAL_NII" --force
fi

upload_one "$FINAL_NII"
[[ -f "$FINAL_JSON" ]] && upload_one "$FINAL_JSON"
echo "[B] done: $STEM -> ${BSUB}/${BSES}/${SUBDIR}/"
