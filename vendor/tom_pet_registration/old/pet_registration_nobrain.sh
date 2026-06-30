#!/bin/bash

# This script is for registering a PET image to MNI space.  It requires several inputs,
# which should be generated from a prior registration of a corresponding MRI image.

##########################################################
# PARSE ARGUMENTS
##########################################################

usage() {
	echo ""
	echo "Usage:"
	echo "     pet_registration.sh -i <pet> -t <t1> -m <t1mask> -b <t1brain> -w <warp> -r <reference> -o <outputdir> [options]"
	echo ""
	echo "Description:"
	echo "     Register a PET image to MNI space.  Requires several inputs from prior registration of a correspodning"
	echo "     T1 MRI image to MNI space."
	echo ""
	echo "     The PET image is first rigidly registered to the subject T1 image.  This can be done with FSL or ANTS"
	echo "     (see the -A option).  A combined transformation is created from this rigid registration and the warp field"
	echo "     defining the registration of the T1 MRI to MNI space.  The PET image is then resampled to MNI space, and"
	echo "     the output image is optionally Jacobian modulated."
	echo ""
	echo "Required Arguments:"
	echo "     -i <path.nii.gz>     Path to an input PET image, which should have any necessary pre-processsing"
	echo "                          for registration already applied."
	echo "     -t <path.nii.gz>     Path to a corresponding T1 image (with skull) used for the first rigid registration."
	echo "     -w <path.nii.gz>     Path to the warp field defining registration of T1 image to MNI.  This should already"
	echo "                          incorporate any intial affine steps if used."
	echo "     -o <outputdir>       Path to folder where to save outputs"
	echo ""
	echo "Optional Arguments:"
	echo "     -P <prefix>          Prefix to apply to all output file names.  Default is 'PetReg'"
	echo "     -M                   Apply Jacobian modulation to warped PET image."
	echo "     -A <method>          Algorithm/software to use for rigid registration; either 'fsl' (default) or 'ants'."
	echo "     -r <path.nii.gz>     Path to MNI reference image (same as used for T1 registration).  This should be skull-stripped!"
	echo "                          If not passed, tries to use \${FSLDIR}/data/standard/MNI152_T1_1mm.nii.gz"
	echo "     -L                   Load the CHPC modules required for this script."
	echo ""
	}

PREFIX="PetReg"
RIGID_REG_TYPE='fsl'
MODULATE=0
LOADCHPC=1

while getopts hi:t:w:r:o:P:MA:L arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	PET=${OPTARG};;
	t)  T1_SUBJECT=${OPTARG};;
	w)  WARP=${OPTARG};;
	r)  MNI=${OPTARG};;
	o)  OUTPUT_FOLDER=${OPTARG};;
	P)  PREFIX=${OPTARG};;
	M)  MODULATE=1;;
	A)  RIGID_REG_TYPE=${OPTARG};;
	L)  LOADCHPC=1;;
	?)	echo ""
		echo "Unknown arguments passed; exiting."
		echo ""
		usage;
		exit 1;;
	esac
done

##########################################################
# LOAD DEPENDENCIES
##########################################################

if [[ $LOADCHPC == '1' ]]
then
	module load fsl
	module load ants
	module load c3d
fi

# must defaul MNI_BRAIN after loading fsl
if [[ -z $MNI_BRAIN ]]
then
	MNI="${FSLDIR}/data/standard/MNI152_T1_1mm.nii.gz"
fi

##########################################################
# CHECK ARGUMENTS
##########################################################

# check required
if [[ -z $PET || -z $T1_SUBJECT || -z $WARP || -z $MNI || -z $OUTPUT_FOLDER ]]
then
	echo ""
	echo "ERROR: Some required arguments are missing; check -i,-t, -w, -r, and -o.  Exiting."
	echo ""
	usage;
	exit 1
fi

# check existing
FLAGS=(i t w r)
VALS=("$PET" "$T1_SUBJECT" "$WARP" "$MNI")

for i in ${!FLAGS[@]}
do
	FLAG=${FLAGS[$i]}
	VAL=${VALS[$i]}
	if [[ ! -f $VAL ]]
	then
		echo ""
		echo "ERROR: File '${VAL}' passed to '-$FLAG' does not exist.  Exiting."
		echo ""
		exit 1
	fi
done

if [[ $RIGID_REG_TYPE != 'fsl' && $RIGID_REG_TYPE != 'ants' ]]
then
	echo ""
	echo "ERROR: -A must be 'fsl' or 'ants', not '$RIGID_REG_TYPE'."
	echo ""
	exit 1
fi 

##########################################################
# CHECK DEPENDENCIES
##########################################################

if [[ $RIGID_REG_TYPE == 'fsl' ]]
then
	SOFTWARE_NEEDED='flirt c3d_affine_tool antsApplyTransforms ImageMath CreateJacobianDeterminantImage'
else
	SOFTWARE_NEEDED='antsRegistrationSyNQuick.sh c3d_affine_tool antsApplyTransforms ImageMath CreateJacobianDeterminantImage'
fi

for tool in $SOFTWARE_NEEDED
do
	found=`command -v $tool`
	if [[ -z $found ]]
	then
		echo ""
		echo "Error; cannot find at least one required software dependency: $tool"
		echo "Exiting."
		echo ""
		exit 1
	fi
done

##########################################################
# PRINT STATUS
##########################################################

echo ""
echo "----------------"
echo "PET Registration"
echo "----------------"

echo ""
echo "Inputs:"

echo ""
echo "PET Image: $PET"
echo "Subject T1: $T1_SUBJECT"
echo "Warp Field (T1 to MNI): $WARP"
echo "Jacobian Determinant Image: $JACOBIAN"
echo "MNI Reference: $MNI"

echo ""
echo "Outputs:"
echo "Output Folder: $OUTPUT_FOLDER"
echo "Output Prefix: $PREFIX"

##########################################################
# SET UP OUTPUTS
##########################################################

# create output folder
mkdir -p $OUTPUT_FOLDER

# move into it
cd $OUTPUT_FOLDER

# establish output names
PET_T1_SPACE=${PREFIX}_RigidRegisteredSubject.nii.gz
PET_TO_T1_MAT=${PREFIX}_RigidRegMat.mat
PET_TO_MNI_WARP=${PREFIX}_NonLinearWarp.nii.gz
PET_MNI_REGISTERED=${PREFIX}_NonLinearRegisteredMNI.nii.gz
PET_TO_MNI_WARP_JACOBIAN=${PREFIX}_Jacobian.nii.gz
PET_MNI_MODULATED=${PREFIX}_NonLinearRegisteredMNI_Modulated.nii.gz

##########################################################
# REGISTRATION: PET TO SUBJECT T1
##########################################################

# fork based on using FSL or ANTs

if [[ $RIGID_REG_TYPE == 'fsl' ]]
then

	RIGID_REG_COMMAND=(flirt -in $PET -ref $T1_SUBJECT -out $PET_T1_SPACE -omat $PET_TO_T1_MAT -dof 6 -cost mutualinfo -v)

	echo ""
	echo "Rigidly registering PET image to subject T1 space:"
	echo "  ${RIGID_REG_COMMAND[@]}"

	echo ""
	echo "----- BEGIN FSL FLIRT OUTPUT -----"
	${RIGID_REG_COMMAND[@]}
	echo "-----  END FSL FLIRT OUTPUT  -----"

	CONVERT_MAT_COMMAND=(c3d_affine_tool -ref $T1_SUBJECT -src $PET $PET_TO_T1_MAT -fsl2ras -oitk $PET_TO_T1_MAT)

	echo ""
	echo "Converting the transformation matrix to ITK format:"
	echo "  ${CONVERT_MAT_COMMAND[@]}"

	echo "----- BEGIN CONVERT3D OUTPUT -----"
	${CONVERT_MAT_COMMAND[@]}
	echo "-----  END CONVERT3D OUTPUT  -----"
	
elif [[ $RIGID_REG_TYPE == 'ants' ]]
then

	RIGID_REG_COMMAND=(antsRegistrationSyNQuick.sh -d 3 -m $PET -f $T1_SUBJECT -o ${PREFIX} -t 'r')

	echo ""
	echo "Rigidly registering PET image to subject T1 space:"
	echo "  ${RIGID_REG_COMMAND[@]}"

	echo ""
	echo "----- BEGIN ANTSAPPLYTRASNFORMS OUTPUT -----"
	${RIGID_REG_COMMAND[@]}
	echo "-----  END ANTSAPPLYTRASNFORMS OUTPUT  -----"

	echo ""
	echo "Renaming ANTS outputs..."
	ANTS_MAT=${PREFIX}0GenericAffine.mat
	ANTS_WARPED=${PREFIX}Warped.nii.gz
	ANTS_INVWARPED=${PREFIX}InverseWarped.nii.gz

	mv $ANTS_MAT $PET_TO_T1_MAT
	mv $ANTS_WARPED $PET_T1_SPACE
	rm $ANTS_INVWARPED
	echo "Done."

fi

##########################################################
# COMBINE THE TRANSFORM
##########################################################

COMBINE_REGISTRATIONS_COMMAND=(antsApplyTransforms -d 3 -i $PET -r $MNI -t $WARP $PET_TO_T1_MAT -o [$PET_TO_MNI_WARP,1] -v 1)

echo ""
echo "Combining the registration of PET-to-subject and subject-to-MNI."
echo "   ${COMBINE_REGISTRATIONS_COMMAND[@]}"

echo ""
echo "----- BEGIN ANTS OUTPUT -----"
${COMBINE_REGISTRATIONS_COMMAND[@]}
echo "-----  END ANTS OUTPUT  -----"

##########################################################
# APPLY THE WARP
##########################################################

PET_WARP_COMMAND=(antsApplyTransforms -d 3 -i $PET -r $MNI -t $PET_TO_MNI_WARP -o $PET_MNI_REGISTERED -v 1)

echo ""
echo "Combining the registration of PET-to-subject and subject-to-MNI."
echo "   ${PET_WARP_COMMAND[@]}"

echo ""
echo "----- BEGIN ANTS OUTPUT -----"
${PET_WARP_COMMAND[@]}
echo "-----  END ANTS OUTPUT  -----"

##########################################################
# JACOBIAN MODULATION
##########################################################

if [[ $MODULATE != 1 ]]
then
	echo ""
	exit
fi

JACOBIAN_CREATION_COMMAND=(CreateJacobianDeterminantImage 3 $PET_TO_MNI_WARP $PET_TO_MNI_WARP_JACOBIAN)
APPLY_JACOBIAN_COMMAND=(ImageMath 3 $PET_MNI_MODULATED m $PET_TO_MNI_WARP_JACOBIAN $PET_MNI_REGISTERED)

echo ""
echo "Creating Jacobian determinant image AND modulating:"
echo "   ${JACOBIAN_CREATION_COMMAND[@]}"
echo "   ${APPLY_JACOBIAN_COMMAND}"

echo ""
echo "----- BEGIN ANTS OUTPUT -----"
${JACOBIAN_CREATION_COMMAND[@]}
${APPLY_JACOBIAN_COMMAND[@]}
echo "-----  END ANTS OUTPUT  -----"

echo ""
