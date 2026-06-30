# Pipeline detail

End-to-end: **raw DICOM in S3 → BIDS → longitudinal structural + PET derivatives
→ QC + harmonized feature matrices**, orchestrated by Nextflow on AWS Batch
(Spot), one container image per stage.

## Stage A — scan selection (`pipeline/stageA/`)

Pure-stdlib Python so it runs on any box (no pandas). Two selection **sources**:

- **`csv`** (ADNI, HABS-HD): join the LONI study CSV to S3 by ImageID
  (`Image Data ID`). The worklist's `s3_prefix_glob` =
  `<modprefix>/<subject>/*/*/<ImageID>/`; Stage B resolves the two wildcard folders
  with one `aws s3 ls` since ImageID is unique.
- **`s3keys`** (SCAN, OASIS): no usable study CSV, so the worklist is derived
  **directly from S3 key listings** (`refresh_listings.py`, read-only). SCAN's
  series-folder name carries subject+ImageID+description; OASIS's BIDS filename
  carries sub/ses/run/acq. These rows carry an **exact** `s3_prefix`.

Files:
- `common.py` — IDs/dates/tracer + the shared include/exclude/priority rule engine
  and `classify_pet_modality()` (amyloid-vs-tau from a description).
- `s3keys.py` — `parse_s3_key()` (LONI), `parse_scan_folder()` (SCAN),
  `parse_oasis_key()` (tokenises BIDS entities; tolerant of `ses`/`sess` and
  run/acq order) — all pure & unit-tested.
- `select_scans.py` — applies `config/datasets.json` rules → BIDS labels, tracer →
  dedups to one **primary** per `(subject, session[, tracer])` → writes
  `worklist_selected.csv`, `worklist_full.csv`, and **`worklist_manual_review.csv`**
  (PET with no resolvable tracer — surfaced, never dropped).
- `refresh_listings.py` — read-only (re)generation of the SCAN/OASIS listings; rerun
  as the bucket grows, then rerun `select_scans.py`.
- `build_manifest.py` — ImageID inventory for the csv datasets (cross-check / n_dcm).

## Stage B — raw → BIDS (`stageB_bids/dcm_to_bids.sh`, `dcm2bids` image)

Two input formats (worklist `input_format` column), one canonical output naming:

- **`dicom`** (ADNI, HABS-HD, SCAN): resolve prefix (`--s3-prefix` exact for SCAN,
  else ImageID glob) → `aws s3 cp` the `.dcm` → `dcm2niix -z y -b y` (keeps 4D
  dynamic PET) → BIDS name → optional `pydeface` → provenance JSON → upload.
- **`nifti`** (OASIS): **passthrough** — the data is already NIfTI+BIDS, so copy it
  through (no dcm2niix), **rename to the canonical stem**, add provenance, optional
  deface, upload.

Both emit identical names — `sub-XXX_ses-YYY_T1w` / `sub-XXX_ses-YYY_trc-<tracer>_pet`
— so Stages C/D never branch on dataset. Target: the **rawdata-bids** bucket.

## Stage C — longitudinal structural (`stageC_structural/`, `ants` image)

**`run_t1_structural.sh` (Option B, default)** — the lab's *validated modular*
steps wrapped in a within-subject-template longitudinal loop, with a QC gate.
Per **subject** (all sessions):

1. Per session: `preskullstripping.sh` (reorient RPI + N4) → **`skullstripping_
   deepmrseg.sh`** (explicit DeepMRSeg/DLICV brain extraction) → **[QC: brainmask]**
   → `segmentation_fast.sh` (FSL FAST GM/WM/CSF PVEs, native).
2. Build an unbiased **within-subject template (SST)** from the session brains
   (`antsMultivariateTemplateConstruction2`; SST = the single brain if N=1).
3. Register **SST→MNI** once with SyN (`brain_registration_ants.sh`) → **[QC:
   registration]**.
4. Per session: register session-brain→SST (SyN), **compose** session→SST→MNI into
   one displacement field with **deterministic transform names** (no globbing of
   antsCT output), **[QC: registration]**, then run the **fixed** `process_gm_ants.sh`
   (warp → Jacobian-modulate → smooth σ=2.54 ≈ 6 mm FWHM) → VBM GM in MNI.
5. Upload to `structural/<sub>/<ses>/`: N4 head, brain, brain-mask, GM PVE, brain-in-MNI,
   the composite **T1→MNI warp** (reused by Stage D), and the modulated-smoothed GM.
   QC PNGs + a per-subject `…_qc.csv` go to `qc/structural/<sub>/`.

**QC gate** (`qc_structural.py`): numeric checks (intracranial volume plausibility,
mask edge-bleed, masked correlation + Dice to the template) are the gate and use only
numpy+nibabel; overlay PNGs (nilearn) are best-effort. `--qc-mode gate` *quarantines*
a session that FAILs the brain-mask check (recorded, skipped — never silent) and
*aborts* a subject whose SST→MNI registration FAILs; `--qc-mode warn` records and
continues. Thresholds are CLI-overridable.

This replaces the monolithic `antsLongitudinalCorticalThickness` approach
(`run_t1_longitudinal.sh`, kept as Option A) precisely to make skull stripping
explicit/inspectable and the transform plumbing deterministic/fail-loud.

## Stage D — PET (`stageD_pet/run_pet.sh`, `ants` image)

Per PET scan:

1. `pet_preprocessing.sh` (vendored): zero negatives → MCFLIRT realign frames →
   average → smooth to **8 mm** FWHM isotropic (AFNI `3dFWHMx` + nilearn).
2. Find the matching Stage-C T1 session (exact session, else nearest by day across
   both `ses-YYYYMMDD` and OASIS `ses-dNNNN`, else the only/first T1 with a logged
   warning); pull its brain, mask, and composite T1→MNI warp by their explicit
   Stage-C names (fail-loud if absent).
3. `pet_registration.sh` (vendored): rigid PET→T1 (ANTs) → concatenate with the
   T1→template warp → resample to template → SUVR-normalise by the reference
   mask (`-K`): whole cerebellum (amyloid) / inferior cerebellar GM (tau).
4. ROI table: mean SUVR per atlas label (Centiloid cortical target / Braak
   stages) → CSV. Outputs → `pet/` in derivatives.

PVC (PETPVC) is a planned **parallel** output; non-PVC SUVR is primary.

## Stage E — QC + harmonization (`stageE_qc_harmonize/`)

- `run_mriqc.sh` (`qc` image): MRIQC IQMs per subject → group TSV → derivatives.
  Feeds QC gating and ComBat batch diagnostics.
- `longcombat.R` (`harmonize` image): assemble the wide feature matrices (VBM GM,
  ROI SUVR, NMF components) + covariates, then **longitudinal ComBat**
  (`longCombat`, batch = scanner, preserve age/sex/dx/ICV, random subject
  intercept). Output: harmonized matrices for VBM/NMF/ROI analysis.

## Orchestration (`workflow/`)

`main.nf` (DSL2) reads the worklist channel, fans out Stage B per scan, groups
T1 by subject for Stage C, gates each PET on its subject's Stage C completion for
Stage D, and runs MRIQC per subject. `nextflow.config` targets an AWS Batch Spot
queue with per-label resource requests and retry-on-reclaim
(`errorStrategy=retry`, `maxRetries=3`). Reports/timeline/trace go to S3.

## Datasets currently wired

All four families in the bucket are enabled in `config/datasets.json`:

| dataset | prefixes | source | format | notes |
|---------|----------|--------|--------|-------|
| ADNI    | `T1W/`, `AmyloidPET/`, `TAUPET/` | csv | DICOM | ImageID join |
| HABS-HD | `HABSHD_T1W/`, `HABSHD_Amyloid/`, `HABSHD_TAU/` | csv | DICOM | T1=SWI blocker |
| SCAN    | `scan/{MRI,PET,FMRI}/` | s3keys | DICOM | `ses-<ImageID>`; tracer from folder |
| OASIS   | `oasis3/{T1w,PET_AV45,…}/` | s3keys | **NIfTI** | passthrough; `ses-dNNNN` |

To add a new dataset: land it in the bucket, add its block to
`config/datasets.json` (`source` = `csv` or `s3keys`, plus the layout/listing
fields), run `refresh_listings.py` (s3keys only) then `select_scans.py`. Everything
downstream is dataset-agnostic because Stage B normalises names.
