# tom_pet_registration
This repository contain's Tom's scripts for registering PET images to MNI space.  It is primarily intended for registering the PET images which come from ADNI ([with a fair amount of preprocessing already applied](http://adni.loni.usc.edu/methods/pet-analysis-method/pet-analysis/)).  I have recently been adding some additional functions for processing the A4 data.

The main code currently is `pet_registration.sh`, which does the registration of a single image.  This script requires several additional inputs which should be produced in a separate T1 preprocessing pipeline:

- a corresponding T1 structural MRI scan (with skull)
- the same T1 image, skullstripped
- the binary mask of the brain (this could be created quickly from the skullstripped image, but for now is a mandatory argument)
- the warp field defining the registration of the T1 brain to MNI
- the MNI brain reference image

I will be adding additional wrapper scripts to hopefully automate some of the I/O.

The basic steps of the script are:

- Rigidly register the PET image to the T1 image (using either FSL or ANTS, see the `-A` option).
- Move the subject brain mask to the PET space in order to remove the non-brain material of the PET image.
- Concatenate the PET rigid transformation (PET-space to T1-space) and T1 non-linear transformation (T1-space to MNI-space)
- Apply the concatenated transformation to warp the PET image to MNI space.

## Examples 

I've added this section to show how the code is used, as well as documenting how I have run preprocessing for my particular project.
