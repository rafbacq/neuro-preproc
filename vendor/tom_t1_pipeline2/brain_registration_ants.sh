#!/bin/bash

# Script for registering a brain to MNI

##########################################################

##########################################################
# HELPER FUNCTIONS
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
	echo "     brain_registration_ants.sh -i <brain> -r <reference> [-o <output>] [-a <affine.mat>] [-w <warp.nii>] [-j <jacobian.nii>] [-c <transformation.nii.gz>]"
	echo ""
	echo "Description:"
	echo "     Register a brain to MNI space.  Provide a skull-stripped T1 image (-i) and an MNI template (-r) and apply"
	echo "     ANTS registration (antsRegistrationSyn.sh).  Other outputs can be saved using supplemental arguments (see below)."
	echo ""
	echo "Required Arguments:"
	echo "     -i <path.nii.gz>     Path to a skull-stripped T1 image (.nii.gz)"
	echo ""
	echo "Optional Arguments (*):"
	echo "     -r <path.nii.gz>     Path to an MNI template.  If not specified, tries to use the 1mm MNI template from FSL."
	echo "     -o <path.nii.gz>     Path to save the registered image."
	echo "     -a <path.mat>        Path to save initial affine transformation matrix."
	echo "     -w <path.nii.gz>     Path to save warp field."
	echo "     -j <path.nii.gz>     Path to save the Jacobian determinant of the warp field."
	echo "     -c <path.nii.gz>     Path to save the combined transformation (affine + warp field)"
	echo ""
	echo "     * At least one optional argument must be provided."
	echo ""
	}

# default argument
reference=${FSLDIR}/data/standard/MNI152_T1_1mm_brain.nii.gz

while getopts hi:r:o:a:w:j:c: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	brainpath=${OPTARG};;
	r)  reference=${OPTARG};;
	o)	registered=${OPTARG};;
	a)  affinemat=${OPTARG};;
	w)  warp=${OPTARG};;
	j)  jacobian=${OPTARG};;
	c)  combowarp=${OPTARG};;
	?)	echo ""
		echo "Unknown arguments passed; exiting."
		echo ""
		usage;
		exit 1;;
	esac
done

##########################################################
# CHECK INPUT
##########################################################

# required arguments
if [[ -z $brainpath || -z $reference ]]
then
	echo ""
	echo "Error: Input brain (-i) and reference (-r) are required arguments.  Exiting."
	usage
	exit 1
fi

# find brain
if [[ ! -f $brainpath ]]
then
	echo ""
	echo "Error: Cannot find brain input file '$brainpath'.  Exiting."
	echo ""
	exit 1
fi

# find reference
if [[ ! -f $reference ]]
then
	echo ""
	echo "Error: Cannot find brain input file '$reference'.  Exiting."
	usage
	exit 1
fi

# require at least one output
if [[ -z $registered && -z $affinemat && -z $warp && -z $jacobian && -z $combowarp ]]
then
	echo ""
	echo "Error: At least one output argument (-o, -a, -w, -j, -c) must be provided."
	usage
	exit 1
fi

##########################################################
# CHECK DEPENDENCIES
##########################################################

module load ants > /dev/null 2>&1

SOFTWARE_NEEDED="antsRegistrationSyN.sh antsApplyTransforms CreateJacobianDeterminantImage"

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

echo ''
echo "------------------"
echo 'Brain Registration'
echo '------------------'
echo ""

echo "Moving Brain Image: $brainpath"
echo "Reference Image: $reference"
echo "Output Image: $registered"
echo "Output Affine Matrix: $affinemat"
echo "Output Warp Field: $warp"
echo "Output Jacobian Determinant: $jacobian"
echo "Output Combined Affine + Warp: $combowarp"

#find the original JSON path
brainname=`basename $brainpath`
jsonpath=`dirname $brainpath`/`basename $brainname .nii.gz`.json
if [[ ! -f $jsonpath ]]
then
	echo ""
	echo "WARNING: No JSON sidecar file found for $brainpath; one will be created."
	echo ""
fi

echo -n "Starting in 5 seconds: "
sleep 1
echo -n "."
sleep 1
echo -n "."
sleep 1
echo -n "."
sleep 1
echo -n "."
sleep 1
echo -n "."
echo " Begin!"

##########################################################
# TEMPORARY WORKING DIRECTORY
##########################################################

echo ""
echo "Creating temporary working directory for running ANTS registration."

STARTINGDIR=`pwd`
WORKINGDIR=`mktemp -d /tmp/ants_registration_XXXXXXXX`

echo ""
echo "Moving into temporary working directory at '$WORKINGDIR'."

cd $WORKINGDIR

# cleanup function
cleanup() {
	echo ""
	echo "RETURNING TO STARTING DIRECTORY '$STARTINGDIR'."
	cd $STARTINGDIR
	echo "REMOVING TEMPORARY WORKING DIRECTORY '$WORKINGDIR'."
	rm -rf $WORKINGDIR
	echo ""
	exit
}
trap cleanup EXIT
trap cleanup INT

##########################################################
# REGISTRATION
##########################################################

# -j 0 means NO histogram matching; -j 1 instead uses it

PREFIX="MyANTSReg"
REGISTRATION_COMMAND=(antsRegistrationSyN.sh -d 3 -m $brainpath -f $reference -o $PREFIX -t 's' -j '0' -n 1)

echo ""
echo "Running ANTS registration command:"
echo "     ${REGISTRATION_COMMAND[@]}"

# run 
"${REGISTRATION_COMMAND[@]}"

##########################################################
# MOVE OUTPUTS
##########################################################

# define outputs created by ANTS registration
ANTS_AFFINE=${PREFIX}0GenericAffine.mat
ANTS_WARP=${PREFIX}1Warp.nii.gz
ANTS_REGISTERED=${PREFIX}Warped.nii.gz
ANTS_INVWARP=${PREFIX}1InverseWarp.nii.gz

# -a: affine transformation matrix
if [[ ! -z $affinemat ]]
then

	ANTS_OUTPUT=${ANTS_AFFINE}
	TARGET=$affinemat
	
	echo ""
	echo "AFFINE MATRIX"
	echo "-------------"
	echo "Moving $ANTS_OUTPUT to $TARGET."
	cp $ANTS_OUTPUT $TARGET
	
fi

# -w: warp field
if [[ ! -z $warp ]]
then

	ANTS_OUTPUT=${ANTS_WARP}
	TARGET=$warp
	
	echo ""
	echo "WARP FIELD"
	echo "----------"
	echo "Moving $ANTS_OUTPUT to $TARGET."
	cp $ANTS_OUTPUT $TARGET
	
fi

# -j: Jacobian (which needs to be created)
if [[ ! -z $jacobian || ! -z $combowarp ]]
then

	ANTS_COMBINED_TRANSFORM=COMBINED_TRANSFORM.nii.gz
	ANTS_JACOBIAN=JACOBIAN.nii.gz
	
	echo ""
	echo "COMBINED WARP / JACOBIAN"
	echo "------------------------"
	echo "Creating concatenated warp field (affine transformation + deformation field)."
	
	# combine the transforms
	COMBINE_COMMAND=(antsApplyTransforms -d 3 -i $brainpath -r $reference -t $ANTS_WARP $ANTS_AFFINE -o [$ANTS_COMBINED_TRANSFORM,1] -v 1)
	echo "Combining transforms $ANTS_AFFINE and $ANTS_WARP:"
	echo "     ${COMBINE_COMMAND[@]}"
	
	echo ""
	echo "********* COMMAND OUTPUT START *********"
	"${COMBINE_COMMAND[@]}"
	echo "********* COMMAND OUTPUT END   **********"
	
	# move
	ANTS_OUTPUT=${ANTS_COMBINED_TRANSFORM}
	TARGET=$combowarp
	
	echo ""
	echo "Moving $ANTS_OUTPUT to $TARGET."
	cp $ANTS_OUTPUT $TARGET
	
	if [[ ! -z $jacobian ]]
	then
	
		# create the jacobian
		DET_COMMAND=(CreateJacobianDeterminantImage 3 $ANTS_COMBINED_TRANSFORM $ANTS_JACOBIAN)
		echo ""
		echo "Creating Jacobian determinant image:"
		echo "     ${DET_COMMAND[@]}"
		"${DET_COMMAND[@]}"

		# move
		ANTS_OUTPUT=${ANTS_JACOBIAN}
		TARGET=$jacobian

		echo "Moving $ANTS_OUTPUT to $TARGET."
		cp $ANTS_OUTPUT $TARGET
	
	fi
	
fi

# -o: brain registered to MNI
if [[ ! -z $registered ]]
then

	ANTS_OUTPUT=${ANTS_REGISTERED}
	TARGET=$registered
	
	echo ""
	echo "REGISTERED IMAGE"
	echo "----------------"
	echo "Moving $ANTS_OUTPUT to $TARGET."
	cp $ANTS_OUTPUT $TARGET
	
	echo "Augmenting JSON for output image..."
	
	registered_json=`dirname "$registered"`/`basename "$registered" .nii.gz`.json
	json="{\"MNIRegistration\": {\"Program\": \"antsRegistrationSyn.sh\", \"Input\": \"$brainpath\", \"Date\": \"$(date +%Y-%m-%d)\", \"AffineMatrix\": \"$affinemat\", \"WarpField\":\"$warp\", \"JacobianDeterminant\":\"$jacobian\", \"AntsTransformType\":\"s\"}}"
	add_to_json -i $jsonpath -j "$json" -o "$registered_json" -l ".Preprocessing"
	
	echo "Done."
fi

##########################################################
##########################################################
##########################################################
##########################################################
