# neuro-preproc

A containerized, longitudinal preprocessing pipeline for multimodal Alzheimer's
neuroimaging (T1w MRI + amyloid/tau PET) across **ADNI**, **HABS-HD**, **OASIS-3**,
and **SCAN** — all four enabled — reading from the immutable raw S3 bucket and
writing BIDS rawdata + derivatives to separate buckets.

It is ANTs-centric and wires in the lab reference scripts (`tom_t1_pipeline2`,
`tom_pet_registration`, `process_gm_ants.sh`) vendored under `vendor/`.

> **Status:** Stage A (scan selection) is implemented, dependency-free, and
> **verified against the live bucket** for all four datasets (25 unit tests pass).
> Stage C structural is the explicit modular longitudinal design (**Option B**)
> with a **QC gate**. Stages B–E are runnable wrapper scripts + container
> definitions + a Nextflow DAG, ready to run once the images are built and the
> reference templates/atlases are staged. **Nothing here writes to the raw
> bucket** — read-only LIST/GET only.

---

## Layout

```
neuro-preproc/
├── config/
│   ├── datasets.json         # data-driven adapters + selection rules (Stage A)
│   └── pipeline.yaml         # human-facing infra/reference config
├── pipeline/
│   ├── stageA/               # scan selection (pure stdlib python, runs anywhere)
│   │   ├── common.py  s3keys.py  select_scans.py
│   │   ├── build_manifest.py  refresh_listings.py   # S3 listing tools (read-only)
│   │   └── tests/test_stageA.py
│   ├── stageB_bids/dcm_to_bids.sh                    # dicom + nifti-passthrough
│   ├── stageC_structural/
│   │   ├── run_t1_structural.sh    # Option B: modular longitudinal + QC gate
│   │   ├── qc_structural.py        # the QC gate (brainmask + registration)
│   │   ├── run_t1_longitudinal.sh  # Option A: antsCT monolith (alternative)
│   │   └── process_gm_ants.sh      # VBM tail (fixed)
│   ├── stageD_pet/run_pet.sh
│   └── stageE_qc_harmonize/run_mriqc.sh  longcombat.R
├── containers/               # Dockerfile.{dcm2bids,ants,qc,harmonize} + build.sh
├── workflow/                 # main.nf + nextflow.config (AWS Batch / Spot)
├── vendor/                   # PM reference pipelines (read-only copies)
└── docs/                     # CHANGES, pipeline detail, data-quality findings
```

## The five stages

| Stage | What | Where it runs | Granularity |
|-------|------|---------------|-------------|
| **A** Scan selection | CSV join (ADNI/HABS-HD) **or** S3-key parse (SCAN/OASIS) → worklist | anywhere (stdlib) | listings → worklists |
| **B** raw→BIDS | `dcm2niix` (DICOM) **or** NIfTI passthrough (OASIS), deface, BIDS naming | `dcm2bids` image | per scan |
| **C** Structural | preskull→**DeepMRSeg/DLICV**→SyN SST→MNI→FAST→VBM, **QC-gated** (Option B) | `ants` image | per **subject** |
| **D** PET | realign/avg → PET→T1 rigid → combine w/ T1→MNI warp → SUVR → 8 mm smooth → ROI table | `ants` image | per PET scan |
| **E** QC + harmonize | MRIQC IQMs; longitudinal ComBat (`longCombat`, batch=scanner, preserve age/sex/dx/ICV) | `qc` / `harmonize` images | per subject / aggregate |

Data flows through three buckets:

```
raw (immutable)                 ──B──▶  rawdata-bids               ──C/D──▶  derivatives
adnirawt1wtauamyloid-...-an              neuro-rawdata-bids                  neuro-derivatives
```

---

## Quickstart

### Stage A — run it now (no dependencies)

```bash
cd neuro-preproc

# 1. (s3keys datasets only) refresh the SCAN/OASIS listings from S3 (read-only).
#    Re-run whenever the bucket grows (e.g. the OASIS upload finishing).
python3 pipeline/stageA/refresh_listings.py \
    --config config/datasets.json --listings-dir /home/ubuntu/listings

# 2. select scans across all four datasets.
python3 pipeline/stageA/select_scans.py \
    --config config/datasets.json \
    --datadir /home/ubuntu --listings-dir /home/ubuntu/listings \
    --outdir  ./out
# -> out/worklist_selected.csv        (one primary scan per session — drives B–D)
#    out/worklist_full.csv            (every scan with include/exclude reason)
#    out/worklist_manual_review.csv   (PET with no resolvable tracer — never dropped)
```

ADNI/HABS-HD are CSV-joined (need the study CSVs in `--datadir`); SCAN/OASIS are
parsed straight from the cached listings (no CSV). Optionally cross-check the CSV
datasets against the real inventory with `build_manifest.py --from-listing`.

Run the tests:

```bash
python3 -m unittest discover -s pipeline/stageA/tests -v
```

### Stages B–E — build images, then launch

```bash
./containers/build.sh --registry <ecr-uri> --push          # or --apptainer for SIF
cd workflow
nextflow run main.nf -profile awsbatch --worklist ../out/worklist_selected.csv
```

---

## Key design decisions

- **ImageID is the join key.** The raw layout is
  `<MOD>/<DS>/<SUBJECT>/<Series>/<YYYY-MM-DD_HH_MM_SS.0>/<ImageID>/*.dcm`. The
  series folder is a lossy encoding of the description and the date folder
  carries a time we don't have in the CSV, so we join on the unambiguous
  `ImageID` (= CSV `Image Data ID`, also embedded in each DICOM filename). The
  worklist carries a wildcard glob that Stage B pins to the exact prefix with a
  single `aws s3 ls`.
- **Two selection sources, one rule engine.** `csv` (ADNI/HABS-HD, ImageID join)
  and `s3keys` (SCAN/OASIS, parsed from S3 key listings) share the same
  data-driven include/exclude/priority/tracer rules in `config/datasets.json`.
- **Stage B normalises names**, so SCAN's `ses-<ImageID>`, OASIS's `ses-dNNNN`
  passthrough NIfTI, and ADNI's converted DICOM all become identical
  `sub-X_ses-Y_{T1w,trc-Z_pet}.nii.gz` — Stages C/D never branch on dataset.
- **Stage C is explicit + QC-gated (Option B).** Skull stripping is the lab's
  DeepMRSeg/DLICV step (not a black box), registration is ANTs SyN through an
  unbiased within-subject template, transforms are composed with deterministic
  names (no fragile globbing), and a QC gate quarantines bad brain masks /
  misregistrations instead of silently emitting garbage. Final space configurable
  (default MNI152NLin2009cAsym).
- **Nothing is silently dropped.** Unclassifiable PET → `worklist_manual_review.csv`;
  QC-failed sessions → recorded + quarantined; missing tool outputs → hard error.
- **Reference regions** (locked): amyloid → whole cerebellum (Centiloid); tau →
  inferior cerebellar GM (Braak). PVC is a planned parallel output.
- **Raw bucket is immutable** — the pipeline only ever LISTs and GETs it.

See `docs/PIPELINE.md` for the full per-stage detail and `docs/DATA_QUALITY.md`
for findings from the real CSVs (including the HABS-HD "T1W" = SWI issue).
