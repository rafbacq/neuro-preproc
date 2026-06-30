# tom_t1_pipeline2
This repo contains code for Tom's pipeline for preprocessing T1-weighted MRI images.  It is being develop/tested with data from ADNI.  The "2" is in reference to my [prior attempt](https://github.com/sotiraslab/tom_t1_pipeline) at creating a pipeline for this purpose.  That code is essentially obsolete; this has better code and functionality.

## Overview

### BIDS

This pipeline is intended to input and output **BIDS formatted data... approximately** (strictly speaking this fails some BIDS checks, but is currently close enough for the purposes of our lab).  The current wrapper scripts I have written (`run_for_image.sh` for running a single subject, and `run_for_directory.sh` for applying across a directory, and `run_for_list.sh` for running on a list of subjects) are specifically speaking BIDS.  However, the individual scripts for applying pre-processing steps are BIDS-ignorant, and could be collected into new wrapper scripts.

BIDS formatting is in part managed by configuration files (`config.json` & `configCHPC.json`) which provide the naming conventions for outputs produced by the pipeline.  The wrapper scripts consult these files in order to set names.  Hopefully, altering these files (and some associated helper functions) will allow for quick alterations of I/O without altering the pipeline dramatically.

### Processing Steps

The specific softwares used here are meant to be more state-of-the-art (than pure FSL), but also allowing for more modular selection of tools (though right now, few steps have options).  The specific steps and software applied by the program are described below:

| #    | **Step**           | **Description**                                              | **Options**                                                  |
| ---- | ------------------ | ------------------------------------------------------------ | ------------------------------------------------------------ |
| 1    | pre-skullstripping | Apply any steps needed to prepare the T1 image for skull-stripping, currently reorientation and bias correction. | AFNI 3dresample + ANTS N4 (`preskullstripping.sh`)           |
| 2    | skullstripping     | Remove non-brain tissue from the image                       | [DeepMRSeg](https://github.com/CBICA/DeepMRSeg) (`skullstripping_deepmrseg.sh`); Multimodal Joint Label Fusion with ANTS (`skullstripping_multimodal_jlf.sh`) |
| 3    | registration       | Register the skull-stripped image to MNI space               | ANTS SyN (`brain_registration_ants.sh`); DRAMMS (`brain_registration_dramms.sh`) |
| 4    | segmentation       | Create partial volume estimation (PVE) images for gray matter, white matter, and CSF | FSL FAST (`segmentation_fast.sh`)                            |
| 5    | VBM                | Create Jacobian-modulated gray matter estimates in MNI space | Mix of ANTS + FSL (`process_gm_ants.sh`); DRAMMS (`process_gm_dramms.sh`) |
| 6    | CSF                | Move the CSF PVE into MNI space                              | Mix of ANTS + FSL (`process_gm_ants.sh`); DRAMMS (`process_gm_dramms.sh`) |

*where applicable, the first entry under "Options" is default*

### Cross-sectional

This pipeline is currently entirely *cross-sectional*; it treats each subject and visit as independent.  Longitudinal changes within subjects are not accounted for when doing registrations, for instance.  This will likely be implemented in a future pipeline.

### SLURM

The entire pipeline should be able to run with or without SLURM.  But SLURM is recommended, as several steps are prohibitively time consuming otherwise.

## Installation

Download the contents of this repo.  As it is private, I believe it is easiest to download the ZIP file from above.  Unzip, and you will have access to the scripts.

## Dependencies

The specific dependencies depend on which software options you are using, but overall:

- FSL
- ANTS
- AFNI
- [DeepMRSeg](https://github.com/CBICA/DeepMRSeg) (if being used for skullstripping)
  - Note for usage on the CHPC, DeepMRSeg has to be installed with a conda environment.  Currently, my code **assumes** the conda environment will be called "DeepMRSeg", as [shown here](https://github.com/CBICA/DeepMRSeg#2-installation-in-conda-environment).  Additionally, you will have to download the `dlicv` model with `deepmrseg_downloadmodel`.  
- DRAMMS

## Usage

Running on a single image - note that a BIDS subject and visit also have to be passed (for producing outputs in approximate BIDS format):

```bash
run_for_image.sh -i image.nii.gz -o /output/folder -s sub-A -v ses-bl
```

Do the same, but with SLURM:

```bash
run_for_image.sh -i image.nii.gz -o /output/folder -s sub-A -v ses-bl -S
```

Run the pipeline on all the available subjects in a BIDS directory [with or without SLURM]:

```bash
run_for_directory.sh -i /my/bids/folder -o /output/folder [-S]
```

Most scripts should have input argument checking and help documentation available with `-h` ; check for more information.