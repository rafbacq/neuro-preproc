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

##########################################################
# PARSE ARGUMENTS
##########################################################

usage() {
	echo ""
	echo "Usage:"
	echo "     pet_preprocessing.sh -i <pet> -o <output> [options]"
	echo ""
	echo "Description:"
	echo "     Apply some operations to PET images to prepare them for registstration (with pet_registration.sh)."
	echo ""
	echo "     Major things this script can do:"
	echo "         - Remove negative voxels"
	echo "         - Coregistration for files with multiple frames"
	echo "         - Averaging of multiple frames"
	echo "         - Smoothing"
	echo ""
	echo "Required Arguments:"
	echo "     -i <path.nii.gz>     Path to an input PET image"
	echo "     -o <outputdir>       Path to save output image"
	echo ""
	echo "Optional Arguments (steps are applied in order shown below, if requested):"
	echo "     -Z                   Replaces all negative-values in the input image with zero.  This was found in some ADNI PET images,"
	echo "                          and is a problem for Non-negative Matrix Factorization."
	echo "     -C                   Run coregistration with MCFLIRT.  Assumes all frames are in one image."
	echo "     -A                   Average across frames in the image."
	echo "     -S <value>           Smooth to isotropic resolution (mm FWHM).  This step requires a few extra things:"
	echo "                              - AFNI to estimate the resolution in each plane (3dFWHMx)"
	echo "                              - Python to run 'smooth_to_fwhm_3d.py', which uses nibabel and nilearn."
	echo "     -s                   Path to 'smooth_to_fwhm_3d.py'.  Tries to find this automatically but may be safer to specify."
	echo "                          Currently: '${SMOOTH_SCRIPT}'"
	echo "     -L                   Load the CHPC modules required for this script."
	echo "     -E <name>            Conda environment to activate if doing smoothing.  This must have nibabel and nilearn."
	echo ""
	}


LOADCHPC=0
ZERO_NEGATIVES=0
COREGISTER=0
AVERAGE=0

# try automatically finding the smoothing script
# note: this first block fails if being sbatched
current_dir=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )

# if fails
if [[ ! -f ${current_dir}/smooth_to_fwhm_3d.py ]]
then

	# default to using current working directory (and use --chdir with sbatch!)
	echo ""
	echo "Warning: Cannot smoothing script 'smooth_to_fwhm_3d.py' script at ${current_dir}."
	echo "Setting to current working directory: ${PWD}"
	current_dir=$PWD
fi

SMOOTH_SCRIPT=$current_dir/smooth_to_fwhm_3d.py

while getopts hi:o:LE:ZN:CAS:s: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	PET=${OPTARG};;
	o)  OUTPUT=${OPTARG};;
	L)  LOADCHPC=1;;
	E)  PYTHON_ENV=${OPTARG};;
	Z)  ZERO_NEGATIVES=1;;
	C)  COREGISTER=1;;
	A)  AVERAGE=1;;
	S)  SMOOTH=${OPTARG};;
	s)  SMOOTH_SCRIPT=${OPTARG};;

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
	echo ""
	echo "Loading CHPC modules: fsl, afni, python..."
	module load fsl
	module load afni
	module load python
	echo "Done."
fi

if [[ ! -z $PYTHON_ENV ]]
then
	echo ""
	echo "Loading conda environment '$PYTHON_ENV'..."
	source activate $PYTHON_ENV
	echo "Done."
fi

##########################################################
# CHECK ARGUMENTS
##########################################################

# check required
if [[ -z $PET || -z $OUTPUT ]]
then
	echo ""
	echo "ERROR: Must provide input (-i) and output (-o).  Exiting."
	echo ""
	usage;
	exit 1
fi

# warn for non-sense call

if [[ $ZERO_NEGATIVES == 0 && $COREGISTER == 0 && $AVERAGE == 0 && -z $SMOOTH ]]
then
	NULLRUN=1
	echo
	echo "WARNING: No preprocessing options specified!  Input image is simply copied to output."
	echo ""
fi

if [[ ! -z $SMOOTH && ! -f $SMOOTH_SCRIPT ]]
then
	echo ""
	echo "ERROR: Cannot find smoothing script at '$SMOOTH_SCRIPT'.  Specify explicitly with '-X' Exiting."
	echo ""
	exit 1
fi

##########################################################
# CHECK DEPENDENCIES
##########################################################

SOFTWARE_NEEDED='fslmaths mcflirt'

if [[ ! -z $SMOOTH ]]
then
	SOFTWARE_NEEDED='fslmaths mcflirt 3dFWHMx python'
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
echo "-----------------"
echo "PET Preprocessing"
echo "-----------------"

echo ""
echo "Inputs"
echo "PET Image: $PET"
echo ""
echo "Outputs"
echo "Output file: $OUTPUT"
echo ""
echo "Options"
echo "Removing zero voxels: $ZERO_NEGATIVES"
echo "Coregistration: $COREGISTER"
echo "Averaging: $AVERAGE"
echo "Smoothing: $SMOOTH"

#find the original JSON path
petname=`basename $PET`
OGJSON=`dirname $PET`/`basename $petname .nii.gz`.json
if [[ ! -f $OGJSON && -z $NULLRUN ]]
then
	echo ""
	echo "WARNING: No JSON sidecar file found at $OGJSON; one will be created."
fi

##########################################################
# SETUP OUTPUTS
##########################################################

OGDIR=$(pwd)
OUTPUT_FOLDER=$(dirname $OUTPUT)
cd $OUTPUT_FOLDER

# inital copy to start preprocessing
cp $PET $OUTPUT

OUTPUT_JSON=`basename "$OUTPUT" .nii.gz`.json
if [[ -f $OGJSON ]]
then
	cp $OGJSON $OUTPUT_JSON
fi

##########################################################
# BEGIN MAIN
##########################################################

echo ""
echo ">>>>> BEGIN MAIN SCRIPT <<<<<"

##########################################################
# ZERO NEGATIVES
##########################################################

# first process the negatives	
if [[ $ZERO_NEGATIVES == 1 ]]
then

	COMMAND=(fslmaths $OUTPUT -max 0 $OUTPUT)

	echo ""
	echo "Replacing negative voxel values with zero (-Z)."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN FSLMATHS OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END FSLMATHS OUTPUT  -----"

	# augment JSON
	echo ""
	echo "Augmenting JSON for removing zero values..."

	json="{\"RemoveZeros\": {\"Program\": \"fslmaths\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
	add_to_json -i $OUTPUT_JSON -j "$json" -o "$OUTPUT_JSON" -l ".Preprocessing"

	echo "Done."
fi

##########################################################
# COREGISTRATION
##########################################################

# Might need to update the parameters here, still learning

if [[ $COREGISTER == 1 ]]
then

	COMMAND=(mcflirt -in $OUTPUT -out $OUTPUT -report -stages 4)

	echo ""
	echo "Using MCFLIRT to coregister time series."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN MCFLIRT OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END MCFLIRT OUTPUT  -----"

	# augment JSON
	echo ""
	echo "Augmenting JSON for coregistration..."

	json="{\"Coregistration\": {\"Program\": \"MCFLIRT\", \"Parameters\": \"-stages 4\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
	add_to_json -i $OUTPUT_JSON -j "$json" -o "$OUTPUT_JSON" -l ".Preprocessing"

	echo "Done."

fi

##########################################################
# AVERAGING
##########################################################

if [[ $AVERAGE == 1 ]]
then

	COMMAND=(fslmaths $OUTPUT -Tmean $OUTPUT)

	echo ""
	echo "Using FSL to mean the average across 4th dimension"
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN FSLMATHS OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END FSLMATHS OUTPUT  -----"

	# augment JSON
	echo ""
	echo "Augmenting JSON for coregistration..."

	json="{\"Averaging\": {\"Program\": \"fslmaths\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\"}}"
	add_to_json -i $OUTPUT_JSON -j "$json" -o "$OUTPUT_JSON" -l ".Preprocessing"

	echo "Done."

fi

##########################################################
# SMOOTHING
##########################################################

if [[ ! -z $SMOOTH ]]
then
	
	# set up files to read
	PRE_FWHM='pre_fwhm.txt'
	POST_FWHM='post_fwhm.txt'

	# apply FWHMx to get initial estimate of resolution
	COMMAND=(3dFWHMx -input $OUTPUT -2difMAD -automask -out $PRE_FWHM -acf NULL)

	echo ""
	echo "Using AFNI to estimate smoothness in each direction."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN AFNI OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END AFNI OUTPUT  -----"

	# read in the numbers
	echo ""
	echo "Reading in estimates from 3dFWHMx..."
	TEXT_READ=$(cat $PRE_FWHM)
	read -a FWHM_ARR_PRE <<< "$TEXT_READ"
	pre_x=${FWHM_ARR_PRE[0]}
	pre_y=${FWHM_ARR_PRE[1]}
	pre_z=${FWHM_ARR_PRE[2]}
	echo "FWHM estimate in x: $pre_x"
	echo "FWHM estimate in y: $pre_y"
	echo "FWHM estimate in z: $pre_z"
	
	# run the python script to smooth
	COMMAND=(python -u $SMOOTH_SCRIPT -i $OUTPUT -o $OUTPUT -t $SMOOTH -x $pre_x -y $pre_y -z $pre_z)

	echo ""
	echo "Calling Python script to apply smoothing to $SMOOTH mm (FWHM)."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN PYTHON OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END PYTHON OUTPUT  -----"

	# apply FWHMx to get final estimate of resolution
	COMMAND=(3dFWHMx -input $OUTPUT -2difMAD -automask -out $POST_FWHM -acf NULL)

	echo ""
	echo "Using AFNI to estimate smoothness in each direction after smoothing."
	echo "  ${COMMAND[@]}"

	echo ""
	echo "----- BEGIN AFNI OUTPUT -----"
	${COMMAND[@]}
	echo "-----  END AFNI OUTPUT  -----"

	# read in the numbers
	echo ""
	echo "Reading in estimates from 3dFWHMx..."
	TEXT_READ=$(cat $POST_FWHM)
	read -a FWHM_ARR_POST <<< "$TEXT_READ"
	post_x=${FWHM_ARR_POST[0]}
	post_y=${FWHM_ARR_POST[1]}
	post_z=${FWHM_ARR_POST[2]}
	echo "FWHM estimate in x: $post_x"
	echo "FWHM estimate in y: $post_y"
	echo "FWHM estimate in z: $post_z"

	# augment JSON
	echo ""
	echo "Augmenting JSON for coregistration..."

	json="{\"Smoothing\":\
	{\"Program\": \"fslmaths\", \"FWHMmm\": \"$SMOOTH\", \"Date\": \"$(date '+%Y-%m-%d %H:%M:%S')\",\
	\"PreX\":\"$pre_x\", \"PreY\":\"$pre_y\", \"PreZ\":\"$pre_z\",\
	\"PostX\":\"$post_x\", \"PostY\":\"$post_y\", \"PostZ\":\"$post_z\"}}"
	add_to_json -i $OUTPUT_JSON -j "$json" -o "$OUTPUT_JSON" -l ".Preprocessing"

	echo "Done."

	# rm 3dFWHM files
	rm $PRE_FWHM
	rm $POST_FWHM

fi

echo
echo ">>>>> END MAIN SCRIPT <<<<<"

echo ""
echo "Finished; output file: $OUTPUT"
echo ""