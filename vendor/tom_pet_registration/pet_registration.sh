#!/bin/bash

# This script is for registering a PET image to MNI space.  It requires several inputs,
# which should be generated from a prior registration of a corresponding MRI image.

##########################################################
# HELPER FUNCS
##########################################################

# add to JSON
add_to_json_usage() {
	echo ""
	echo "Usage:"
	echo "add_to_json [-i <json_file>] -j <json_string> -o <output_file> [-l level] "
	echo ""
}


add_to_json() {
	arginput=""
	argnull=""
	arglevel="."
	local OPTIND o a
	while getopts hi:j:o:l: arg
	do
		case $arg in
		h)	handle_fast_output_usage
			exit 0;;
		i) 	arginput=${OPTARG};;
		j) 	argjson=${OPTARG};;
		o)  argoutput=${OPTARG};;
		l)  arglevel=${OPTARG};;
		?)	echo >&2 ""
			echo >&2 "Unknown arguments passed; exiting."
			echo >&2 ""
			add_to_json_usage
			exit 1;;
		esac
	done
	shift $((OPTIND-1))
	
	if [[ ! -f $arginput ]]
	then
		arginput=""
		argnull='--null-input'
	fi
	
	tmpdir=$(mktemp -d)
	tmpjson=$tmpdir/temp.json
	jq \
		$argnull \
		"$arglevel += $argjson" \
		$arginput \
		> $tmpjson

	mv $tmpjson $argoutput
	rm -rf $tmpdir
}

get_bids_output_usage() {
	echo ""
	echo "Usage:"
	echo "get_bids_output -i <inputfile> -p <outputpattern>"
	echo ""
}

get_bids_output() {
	local OPTIND o a
	while getopts hi:p: arg
	do
		case $arg in
		h)	get_output_filename_usage
			exit 0;;
		i) 	arginput=${OPTARG};;
		p) 	argpat=${OPTARG};;
		?)	echo >&2 ""
			echo >&2 "Unknown arguments passed; exiting."
			echo >&2 ""
#			get_output_filename_usage
			exit 1;;
		esac
	done
	shift $((OPTIND-1))
	
	# get the name of the file without the full path
	base_input=`basename $arginput`
	
	# get only the bids key-value pairs in input file
	# this is basically trying to grab the bit SOURCE that is replaced in the output pattern
	# e.g. "SOURCE_space-orig_desc-brain_T1w.nii.gz"
	# see the default config.json file for examples
	# note that the \. is capturing having the decimal for images with '1.5T' in the name
	# might be worth recodingt the 1.5T so that we can have all numbers/letters
	SOURCE=`echo $base_input | grep -oE "([a-zA-Z0-9]*-[a-zA-Z0-9\.]*_)*"`
	
	# find the bids flags in the output that conflict with the SOURCE
	# remove them from SOURCE
	output_bids_flags=`echo $argpat | grep -oE [a-zA-Z0-9]*-`	
	sourcename=$base_input
	for flag in $output_bids_flags
	do	
		SOURCE=$(sed s/$flag[a-zA-Z0-9]*_//g <<< $SOURCE)
	done
	
	# now place the source in the output pattern
	# first removing a trailing -
	SOURCE=$(sed 's/.$//g' <<< $SOURCE)
	final=${argpat/SOURCE/"$SOURCE"}
	
	echo $final
}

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
	echo "     -m <path.nii.gz>     Path to the brain mask for the T1 image."
	echo "     -b <path.nii.gz>     Path to the skullstripped T1 image."
	echo "     -w <path.nii.gz>     Path to the warp field defining registration of T1 image to MNI.  This should already"
	echo "                          incorporate any intial affine steps if used."
	echo "     -o <outputdir>       Path to folder where to save outputs"
	echo ""
	echo "Optional Arguments:"
	echo "     -P <prefix>          Prefix to apply to all output file names.  Default is 'PetReg'"
	echo "     -n <value>           Normalize the PET image with a given value (i.e. divide all voxels by the value), applied BEFORE registration."
	echo "     -N <value>           Normalize the PET image with a given value (i.e. divide all voxels by the value), applied AFTER registration."
	echo "     -K <path>            Normalize the image with the SUVR in a mask in the target space (should be the same dimensions
	                                as the -r reference).  This is applied after registration (and before modulation, if passed)."
	echo "     -M                   Apply Jacobian modulation to warped PET image.  Saves an additional modulated image and Jacobian determinant."
	echo "     -A <method>          Algorithm/software to use for rigid registration; either 'fsl' (default) or 'ants'."
	echo "     -r <path.nii.gz>     Path to MNI reference image (same as used for T1 registration).  This should be skull-stripped!"
	echo "                          If not passed, tries to use \${FSLDIR}/data/standard/MNI152_T1_1mm_brain.nii.gz"
	echo "     -L                   Load the CHPC modules required for this script."
	echo "     -B                   Rename the output to be BIDS format.  See also -f option"
	echo "     -f                   File name to use as a base for determining BIDS output file names (with -B)."
	echo "                          Useful when input is not a BIDS file, but you want outputs to be."
	echo "     -q                   Generate images of PET overlayed onto T1 for quality control.  This will be stored in a new directory called"
	echo "                          'QC'.  Note: Tom's `visualizations` package must be installed; see the lab's github for instructions to"
	echo "                          install"
	echo ""
	}

PREFIX="PetReg"
RIGID_REG_TYPE='fsl'
MODULATE=0
LOADCHPC=0
RENAME_BIDS=0
MAKE_QC=0

while getopts hi:t:m:b:w:r:o:P:n:N:K:R:MA:LBf:q arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	PET=${OPTARG};;
	t)  T1_SUBJECT=${OPTARG};;
	m)	T1_SUBJECT_MASK=${OPTARG};;
	b)  T1_SUBJECT_BRAIN=${OPTARG};;
	w)  WARP=${OPTARG};;
	r)  MNI_BRAIN=${OPTARG};;
	o)  OUTPUT_FOLDER=${OPTARG};;
	P)  PREFIX=${OPTARG};;
	n)  PRE_NORMALIZER=${OPTARG};;
	N)  POST_NORMALIZER=${OPTARG};;
	K)  ROI_REGSPACE=${OPTARG};;
	M)  MODULATE=1;;
	A)  RIGID_REG_TYPE=${OPTARG};;
	L)  LOADCHPC=1;;
	B)  RENAME_BIDS=1;;
	f)  BIDS_STUB=${OPTARG};;
	q)  MAKE_QC=1;;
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
	MNI_BRAIN="${FSLDIR}/data/standard/MNI152_T1_1mm_brain.nii.gz"
fi

##########################################################
# CHECK ARGUMENTS
##########################################################

# check required
if [[ -z $PET || -z $T1_SUBJECT_MASK || -z $T1_SUBJECT_BRAIN || -z $WARP || -z $MNI_BRAIN || -z $OUTPUT_FOLDER ]]
then
	echo ""
	echo "ERROR: Some required arguments are missing; check -i, -t, -m, -b, -w, -r, and -o.  Exiting."
	echo ""
	usage;
	exit 1
fi

# check existing
FLAGS=(i t m b w r)
VALS=("$PET" "$T1_SUBJECT" "$T1_SUBJECT_MASK" "$T1_SUBJECT_BRAIN" "$WARP" "$MNI_BRAIN")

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

if [[ ! -z $ROI_REGSPACE && ! -f $ROI_REGSPACE ]]
then
	echo ""
	echo "ERROR: Cannot find file '$ROI_REGSPACE' passed to -K.  Exiting."
	echo ""
	exit 1
fi

# check conflicts
if [[ ! -z $POST_NORMALIZER && ! -z $ROI_REGSPACE ]]
then
	echo ""
	echo "ERROR: Cannot supply two methods for post-normalization (-N & -K).  Exiting."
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

# if -q specified, check for `nifti_overlay` script in `visualizations` package
if [[ $MAKE_QC == '1' && -z $(which nifti_overlay) ]]
then
	echo ""
	echo "Error; 'nift_overlay' in 'visualizations' python package not installed"
	echo "Install 'visualizations' here: https://github.com/sotiraslab/visualizations"
	echo "Exiting."
	echo ""
	exit 1
fi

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
echo "Subject Skullstripped T1: $T1_SUBJECT_BRAIN"
echo "Subject Brain Mask: $T1_SUBJECT_MASK"
echo "Warp Field (T1 to MNI): $WARP"
echo "Jacobian Determinant Image: $JACOBIAN"
echo "MNI Reference: $MNI_BRAIN"

echo ""
echo "Outputs:"
echo "Output Folder: $OUTPUT_FOLDER"
echo "Output Prefix: $PREFIX"

#find the original JSON path
petname=`basename $PET`
OGJSON=`dirname $PET`/`basename $petname .nii.gz`.json
if [[ ! -f $OGJSON ]]
then
	echo ""
	echo "WARNING: No JSON sidecar file found at $OGJSON; one will be created."
	echo ""
fi

##########################################################
# SET UP OUTPUTS
##########################################################

# create output folder
mkdir -p $OUTPUT_FOLDER

# move into it
cd $OUTPUT_FOLDER

# establish output names
PET_PREPROC=${PREFIX}_PreRegNormalize.nii.gz # this overwrites images produced by pet_preprocessing.sh, by defauly
PET_T1_SPACE=${PREFIX}_RigidRegisteredSubject.nii.gz
PET_TO_T1_MAT=${PREFIX}_RigidRegMat.mat
BRAINMASK_PET_SPACE=${PREFIX}_PETBrainMask.nii.gz
PET_BRAIN=${PREFIX}_PETBrain.nii.gz
PET_TO_MNI_WARP=${PREFIX}_NonLinearWarp.nii.gz
PET_MNI_REGISTERED=${PREFIX}_BrainRegisteredMNI.nii.gz
PET_POST_NORMALIZED=${PREFIX}_BrainRegisteredMNIPostNormalized.nii.gz
PET_TO_MNI_WARP_JACOBIAN=${PREFIX}_Jacobian.nii.gz
PET_MNI_MODULATED=${PREFIX}_BrainRegisteredMNI_Modulated.nii.gz

##########################################################
# PRENORMALIZATION
##########################################################

# starts by copying pet image to output
# if no normalization is done, this image is deleted

cp $PET $PET_PREPROC
PET_PREPROC_JSON=`basename "$PET_PREPROC" .nii.gz`.json
if [[ -f $OGJSON ]]
then
	cp $OGJSON $PET_PREPROC_JSON
fi
	
if [[ ! -z $PRE_NORMALIZER ]]
then

	COMMAND=(ImageMath 3 $PET_PREPROC / $PET_PREPROC $PRE_NORMALIZER)

	echo ""
	echo "Normalizing image (-n $PRE_NORMALIZER)."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN IMAGEMATH OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END IMAGEMATH OUTPUT  -----"

	# augment JSON
	echo ""
	echo "Augmenting JSON for normalization..."

	json="{\"PreNormalization\": {\"Program\": \"ImageMath\", \"Value\": \"$PRE_NORMALIZER\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
	add_to_json -i $PET_PREPROC_JSON -j "$json" -o "$PET_PREPROC_JSON" -l ".Preprocessing"

	echo "Done."
		
fi

##########################################################
# REGISTRATION: PET TO SUBJECT T1
##########################################################

# fork based on using FSL or ANTs

if [[ $RIGID_REG_TYPE == 'fsl' ]]
then

	RIGID_REG_COMMAND=(flirt -in $PET_PREPROC -ref $T1_SUBJECT -out $PET_T1_SPACE -omat $PET_TO_T1_MAT -dof 6 -cost mutualinfo -v)

	echo ""
	echo "Rigidly registering PET image to subject T1 space:"
	echo "  ${RIGID_REG_COMMAND[@]}"

	echo ""
	echo "----- BEGIN FSL FLIRT OUTPUT -----"
	${RIGID_REG_COMMAND[@]}
	echo "-----  END FSL FLIRT OUTPUT  -----"

	CONVERT_MAT_COMMAND=(c3d_affine_tool -ref $T1_SUBJECT -src $PET_PREPROC $PET_TO_T1_MAT -fsl2ras -oitk $PET_TO_T1_MAT)

	echo ""
	echo "Converting the transformation matrix to ITK format:"
	echo "  ${CONVERT_MAT_COMMAND[@]}"

	echo "----- BEGIN CONVERT3D OUTPUT -----"
	${CONVERT_MAT_COMMAND[@]}
	echo "-----  END CONVERT3D OUTPUT  -----"
	
elif [[ $RIGID_REG_TYPE == 'ants' ]]
then

	RIGID_REG_COMMAND=(antsRegistrationSyNQuick.sh -d 3 -m $PET_PREPROC -f $T1_SUBJECT -o ${PREFIX} -t 'r')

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

# augment JSON
echo ""
echo "Augmenting JSON for rigid registration..."

PET_T1_SPACE_JSON=`basename "$PET_T1_SPACE" .nii.gz`.json

jsoninput=$PET_PREPROC_JSON
jsonoutput=$PET_T1_SPACE_JSON
json="{\"LinearRegistration\": {\"Program\": \"$RIGID_REG_TYPE\", \"OriginalPET\": \"$PET\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\", \"DOF\": \"6\"}}"
add_to_json -i $jsoninput -j "$json" -o "$jsonoutput" -l ".Preprocessing"

echo "Done."

##########################################################
# SKULLSTRIP THE PET IMAGE
##########################################################

echo ""
echo "Creating brain-only PET image"
echo "    Step 1: Move T1 brain mask to PET space."
echo "    Step 2: Apply mask to PET image."

# Step 1

MOVE_MASK_COMMAND=(antsApplyTransforms -d 3 -i $T1_SUBJECT_MASK -r $PET_PREPROC -o $BRAINMASK_PET_SPACE -t [$PET_TO_T1_MAT,1] -n NearestNeighbor -v)

echo ""
echo "Moving T1 brain mask to PET space:"
echo "  ${MOVE_MASK_COMMAND[@]}"

echo ""
echo "----- BEGIN FSL FLIRT OUTPUT -----"
${MOVE_MASK_COMMAND[@]}
echo "-----  END FSL FLIRT OUTPUT  -----"

# Step 2

APPLY_MASK_COMMAND=(ImageMath 3 $PET_BRAIN m $BRAINMASK_PET_SPACE $PET_PREPROC)

echo ""
echo "Applying mask to PET image:"
echo "  ${APPLY_MASK_COMMAND[@]}"
echo ""

${APPLY_MASK_COMMAND[@]}

# augment JSON
echo ""
echo "Augmenting JSON for PET skull stripping..."

PET_BRAIN_JSON=`basename "$PET_BRAIN" .nii.gz`.json

jsoninput=$PET_T1_SPACE_JSON
jsonoutput=$PET_BRAIN_JSON
json="{\"SkullStripping\": {\"T1BrainMask\": \"$T1_SUBJECT_MASK\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
add_to_json -i $jsoninput -j "$json" -o "$jsonoutput" -l ".Preprocessing"

echo "Done."

##########################################################
# COMBINE THE TRANSFORM
##########################################################

COMBINE_REGISTRATIONS_COMMAND=(antsApplyTransforms -d 3 -i $PET_PREPROC -r $MNI_BRAIN -t $WARP $PET_TO_T1_MAT -o [$PET_TO_MNI_WARP,1] -v 1)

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

PET_WARP_COMMAND=(antsApplyTransforms -d 3 -i $PET_BRAIN -r $MNI_BRAIN -t $PET_TO_MNI_WARP -o $PET_MNI_REGISTERED -v 1)

echo ""
echo "Combining the registration of PET-to-subject and subject-to-MNI."
echo "   ${PET_WARP_COMMAND[@]}"

echo ""
echo "----- BEGIN ANTS OUTPUT -----"
${PET_WARP_COMMAND[@]}
echo "-----  END ANTS OUTPUT  -----"

# augment JSON
echo ""
echo "Augmenting JSON for registered PET..."

PET_MNI_REGISTERED_JSON=`basename "$PET_MNI_REGISTERED" .nii.gz`.json

jsoninput=$PET_BRAIN_JSON
jsonoutput=$PET_MNI_REGISTERED_JSON
json="{\"NonLinearRegistration\": {\"WarpFieldT1ToMNI\": \"$WARP\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
add_to_json -i $jsoninput -j "$json" -o "$jsonoutput" -l ".Preprocessing"

echo "Done."

##########################################################
# POST NORMALIZATION
##########################################################

# update this if normalization occurs
IMAGE_TO_MODULATE=$PET_MNI_REGISTERED
IMAGE_TO_MODULATE_JSON=$PET_MNI_REGISTERED_JSON

if [[ ! -z $ROI_REGSPACE ]]
then

	TMPFILE='_temporary_mask_image.nii.gz'
	fslmaths $PET_MNI_REGISTERED -mul $ROI_REGSPACE $TMPFILE
	POST_NORMALIZER=$(fslstats $TMPFILE -M)
	rm $TMPFILE

	echo ""
	echo "Calculated new normalization value from mask: ${POST_NORMALIZER}"
	
fi

if [[ ! -z $POST_NORMALIZER ]]
then

	COMMAND=(ImageMath 3 $PET_POST_NORMALIZED / $PET_MNI_REGISTERED $POST_NORMALIZER)

	echo ""
	echo "Normalizing image with value '$POST_NORMALIZER'."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN IMAGEMATH OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END IMAGEMATH OUTPUT  -----"

	# augment JSON
	echo ""
	echo "Augmenting JSON for normalization..."

	PET_POST_NORMALIZED_JSON=`basename "$PET_POST_NORMALIZED" .nii.gz`.json

	jsoninput=$PET_MNI_REGISTERED_JSON
	jsonoutput=$PET_POST_NORMALIZED_JSON
	json="{\"PostNormalization\": {\"Program\": \"ImageMath\", \"Value\": \"$POST_NORMALIZER\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
	add_to_json -i $jsoninput -j "$json" -o "$jsonoutput" -l ".Preprocessing"

	echo "Done."

	IMAGE_TO_MODULATE=$PET_POST_NORMALIZED
	IMAGE_TO_MODULATE_JSON=$PET_POST_NORMALIZED_JSON
		
fi

##########################################################
# JACOBIAN MODULATION
##########################################################

if [[ $MODULATE == 1 ]]
then

	JACOBIAN_CREATION_COMMAND=(CreateJacobianDeterminantImage 3 $PET_TO_MNI_WARP $PET_TO_MNI_WARP_JACOBIAN)
	APPLY_JACOBIAN_COMMAND=(ImageMath 3 $PET_MNI_MODULATED m $PET_TO_MNI_WARP_JACOBIAN $IMAGE_TO_MODULATE)

	echo ""
	echo "Creating Jacobian determinant image AND modulating:"
	echo "   ${JACOBIAN_CREATION_COMMAND[@]}"
	echo "   ${APPLY_JACOBIAN_COMMAND[@]}"

	echo ""
	echo "----- BEGIN ANTS OUTPUT -----"
	${JACOBIAN_CREATION_COMMAND[@]}
	${APPLY_JACOBIAN_COMMAND[@]}
	echo "-----  END ANTS OUTPUT  -----"
	
	# augment JSON
	echo ""
	echo "Augmenting JSON for registered, modulated PET..."

	PET_MNI_MODULATED_JSON=`basename "$PET_MNI_MODULATED" .nii.gz`.json

	jsoninput=$IMAGE_TO_MODULATE_JSON
	jsonoutput=$PET_MNI_MODULATED_JSON
	json="{\"JacobianModulation\": {\"Program\": \"ants\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
	add_to_json -i $jsoninput -j "$json" -o "$jsonoutput" -l ".Preprocessing"

	echo "Done."

fi

##########################################################
# CLEAR NON-PREPROCESSED IMAGE
##########################################################

if [[ -z $PRE_NORMALIZER ]]
then
	rm $PET_PREPROC
	rm $PET_PREPROC_JSON
fi

##########################################################
# GENERATE QC IMAGES
##########################################################

if [[ $MAKE_QC == '1' ]]
then

	# make directory to store QC images
	QC_DIR="${OUTPUT_FOLDER}/qc"

	echo ""
	echo "Making QC directory: ${QC_DIR}"

	mkdir ${QC_DIR}

	# make temporary directory to generate MNI-normalized T1 image (for visualization purposes only, hence temporary)
	tempdir_qc=$(mktemp -d)

	# ----- NATIVE SPACE -----

	# run `nifti_overlay` to overlay PET on T1 in native space
	QC_COMMAND_NATIVE=(nifti_overlay -A "${T1_SUBJECT}" -A "${PET_T1_SPACE}" -c jet -a 0.5 -o "${QC_DIR}/QC_native.png")

	echo ""
	echo "Generating images for QC in native T1 space:"
	echo "   ${QC_COMMAND_NATIVE[@]}"

	${QC_COMMAND_NATIVE[@]} # run

	# ----- MNI SPACE -----

	# first apply MNI warp on orig T1
	T1_MNI_TEMP="${tempdir_qc}/t1_mni.nii.gz"
	T1_WARP_COMMAND=(antsApplyTransforms -d 3 -i ${T1_SUBJECT} -r ${MNI_BRAIN} -o ${T1_MNI_TEMP} -t ${WARP} -v 1)

	echo ""
	echo "Temporarily transforming native T1 to MNI space for visualization purposes:"
	echo "   ${T1_WARP_COMMAND[@]}"

	echo "----- BEGIN ANTS OUTPUT -----"
	${T1_WARP_COMMAND[@]}
	echo "-----  END ANTS OUTPUT  -----"

	# run `nifti_overlay` to overlay PET on T1 in MNI space
	QC_COMMAND_MNI=(nifti_overlay -A "${T1_MNI_TEMP}" -A "${PET_MNI_REGISTERED}" -c jet -a 0.5 -o "${QC_DIR}/QC_MNI.png")

	echo ""
	echo "Generating images for QC in MNI T1 space:"
	echo "   ${QC_COMMAND_MNI[@]}"

	${QC_COMMAND_MNI[@]} # run

	# remove temporary directory
	rm -rf ${tempdir_qc}
	
fi

##########################################################
# RENAME OUTPUTS
##########################################################

if [[ -z $BIDS_STUB ]]
then
	BIDS_STUB=$PET
fi

if [[ $RENAME_BIDS == 1 ]]
then

	echo ""
	echo "Renaming outputs with BIDS-derivative names."

	OUTPUTS=("$PET_PREPROC"
	         "$PET_PREPROC_JSON"
	         "$PET_T1_SPACE"
	         "$PET_T1_SPACE_JSON"
	         "$PET_TO_T1_MAT"
			 "$BRAINMASK_PET_SPACE"
			 "$PET_BRAIN"
			 "$PET_BRAIN_JSON"
			 "$PET_TO_MNI_WARP"
			 "$PET_MNI_REGISTERED"
			 "$PET_MNI_REGISTERED_JSON"
			 "$PET_POST_NORMALIZED"
			 "$PET_POST_NORMALIZED_JSON"
			 "$PET_TO_MNI_WARP_JACOBIAN"
			 "$PET_MNI_MODULATED"
			 "$PET_MNI_MODULATED_JSON")
	BIDSPATTERNS=('SOURCE_space-pet_desc-preprocessed_pet.nii.gz'
	              'SOURCE_space-pet_desc-preprocessed_pet.json'
				  'SOURCE_space-T1w_desc-rigid_pet.nii.gz'
	              'SOURCE_space-T1w_desc-rigid_pet.json'
	              'SOURCE_from-pet_to-T1w_desc-rigid_transform.mat'
				  'SOURCE_space-pet_desc-brain_mask.nii.gz'
				  'SOURCE_space-pet_desc-brain_pet.nii.gz'
				  'SOURCE_space-pet_desc-brain_pet.json'
				  'SOURCE_from-pet_to-MNI152NLin6ASym_desc-nonlinear_warpfield.nii.gz'
				  'SOURCE_space-MNI152NLin6ASym_desc-nonlinear_pet.nii.gz'
				  'SOURCE_space-MNI152NLin6ASym_desc-nonlinear_pet.json'
				  'SOURCE_space-MNI152NLin6ASym_desc-nonlinearPostNormalized_pet.nii.gz'
				  'SOURCE_space-MNI152NLin6ASym_desc-nonlinearPostNormalized_pet.json'
				  'SOURCE_from-pet_to-MNI152NLin6ASym_jacobian.nii.gz'
				  'SOURCE_space-MNI152NLin6ASym_desc-modulated_pet.nii.gz'
				  'SOURCE_space-MNI152NLin6ASym_desc-modulated_pet.json')
				  
	for i in ${!OUTPUTS[@]} # iterates over indicies of OUTPUTS
	do
		output=${OUTPUTS[$i]}
		pattern=${BIDSPATTERNS[$i]}
		newname=$(get_bids_output -i $BIDS_STUB -p $pattern)
		if [[ -f ${OUTPUT_FOLDER}/$output ]]
		then
			echo ""
			echo "Input file: $output"
			echo "New name: ${newname}"
			mv ${OUTPUT_FOLDER}/$output ${OUTPUT_FOLDER}/$newname
			echo "Done."
		fi
	done
	
fi
