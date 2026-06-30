#!/bin/bash
# NOTE: shebang changed from /bin/sh -> /bin/bash. This script uses bash arrays
# and [[ ]] tests, which dash (/bin/sh on Debian/Ubuntu) does not support.
#
# This is the lab `process_gm_ants.sh` with the following fixes applied
# (see docs/CHANGES_process_gm.md):
#   1. add_to_json -h handler called undefined handle_fast_output_usage -> add_to_json_usage
#   2. ImageMath added to the dependency check (it is used for modulation)
#   3. JACOBIAN_CREATED initialised to 0 (was only set when -j omitted)
#   4. JSON typo $REFERNCE -> $REFERENCE
#   5. modulation multiplicand $OUTPUT_ONLY_WARP -> $TEMPFILE (the -A copy is
#      optional; in light mode it is empty, which silently broke modulation)

# Prepare GM segmentations for VBM type analysis (or NMF).

# Takes a GM PVE as input.  Warps that to that standard
# space, applies Jacobian modulation, and smooths.

# This script must be applied after segmentation, but also
# after registration.  The necessary files for warping
# the PVE to MNI space must be provided.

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
		h)	add_to_json_usage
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
	echo "Usage:	process_gm.sh -i <gm> -r <ref> -w <warp> -o <output> [-j <jacobian>] [-s <mm>]"
	echo ""
	echo "Description:"
	echo "    Apply final VBM processing for a gray matter segmentation (or PVE)."
	echo "    The segmentation is warped into a common space (-r).  Jacobian modulation"
	echo "    is applied to correct for volume changes due to this deformation.  Smoothing "
	echo "    is then applied with a settable intensity."
	echo ""
	echo "Required Input Arguments:"
	echo "    -i <path>    path to a gray matter segmentation or PVE"
	echo "    -r <path>    path to a reference file (to where the PVE is being warped)"
	echo "    -w <path>    path to the warp field defining the deformation to apply;"
	echo "                 this should include the affine translation if desired"
	echo "    -o <output>  Path for output with all steps applied (warping, modulating, smoothing)"
	echo ""
	echo "Optinal Output Arguments:"
	echo "    -A <output>  Path to output image with only warping applied."
	echo "    -B <output>  Path to output image with only warping modulating applied (not smoothed)"
	echo ""
	echo "Optional Arguments:"
	echo "    -j <path>    path to a Jacobian determinant for the provided (-w).  This just saves "
	echo "                 a small amount of time; it will be created if not provided"
	echo "    -s <mm>      Size of sigma for Gaussian kernel used for smoothing, in millimeters."
	echo "                 See fslmaths for more information.  Default is '2.54'."
	echo "                 Units must be input as Gaussian sigma (b/c this is what fslmaths uses)."
	echo "                 To convert sigma to FWHM, use sigma = fwhm / 2.355."
	echo "                 See here: https://brainder.org/2011/08/20/gaussian-kernels-convert-fwhm-to-sigma/"
	echo ""
	}

SMOOTHING=2.54
JACOBIAN_CREATED=0
while getopts hi:r:w:o:A:B:j:s: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	INPUT=${OPTARG};;
	r)  REFERENCE=${OPTARG};;
	w)  WARP=${OPTARG};;
	o)	OUTPUT=${OPTARG};;
	A)  OUTPUT_ONLY_WARP=${OPTARG};;
	B)  OUTPUT_ONLY_MOD=${OPTARG};;
	j)  JACOBIAN=${OPTARG};;
	s)  SMOOTHING=${OPTARG};;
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

if [[ -z $INPUT || -z $REFERENCE || -z $WARP || -z $OUTPUT ]]
then
	echo ""
	echo "ERROR: Some required arguments are missing; check -i,- r, -w, and -o.  Exiting."
	echo ""
	usage;
	exit 1
fi

if [[ ! -f $INPUT ]]
then
	echo ""
	echo "ERROR: Cannot find input -i '$INPUT'.  Exiting."
	echo ""
	exit 1
fi

if [[ ! -f $REFERENCE ]]
then
	echo ""
	echo "ERROR: Cannot find input -r '$REFERENCE'.  Exiting."
	echo ""
	exit 1
fi

if [[ ! -f $WARP ]]
then
	echo ""
	echo "ERROR: Cannot find input -w '$WARP'.  Exiting."
	echo ""
	exit 1
fi

if [[ ! -z $JACOBIAN && ! -f $JACOBIAN ]]
then
	echo ""
	echo "ERROR: Cannot find input -j '$JACOBIAN'.  Exiting."
	echo ""
	exit 1
fi

##########################################################
# CHECK DEPENDENCIES
##########################################################

SOFTWARE_NEEDED="antsApplyTransforms fslmaths CreateJacobianDeterminantImage ImageMath"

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
echo "-------------------------"
echo "Gray Matter Preprocessing"
echo "-------------------------"
echo ""

echo "Input GM segmentation: $INPUT"
echo "Reference Image: $REFERENCE"
echo "Warp File: $WARP"
echo "Smoothing Intensity (mm, Gaussian sigma): $SMOOTHING"
echo "Jacobian Determinant Image: $JACOBIAN"
echo "Output Image (Warped): $OUTPUT_ONLY_WARP"
echo "Output Image (Warped + Modulated): $OUTPUT_ONLY_MOD"
echo "Output Image (Warped + Modulated + Smoothed): $OUTPUT"

# find original jsonpath
inputname=`basename $INPUT`
JSONPATH=`dirname $INPUT`/`basename $inputname .nii.gz`.json
if [[ ! -f $JSONPATH ]]
then
	echo "WARNING: No JSON sidecar file found for $INPUT; one will be created."
fi

##########################################################
# TEMPORARY WORKING DIRECTORY
##########################################################

echo ""
echo "Creating temporary working directory for running ANTS VBM."

STARTINGDIR=`pwd`
WORKINGDIR=`mktemp -d /tmp/ants_vbm_XXXXXXXX`
TEMPFILE=$WORKINGDIR/VBM_TEMP.nii.gz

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
# WARP
##########################################################

WARP_COMMAND=(antsApplyTransforms -d 3 -i $INPUT -r $REFERENCE -t $WARP -o $TEMPFILE -v)

echo ""
echo "Warping segmentation to reference with antsApplyTransforms:"
echo "     ${WARP_COMMAND[@]}"

echo ""
echo "----BEGIN ANTS OUTPUT----"
"${WARP_COMMAND[@]}"
echo "----END ANTS OUTPUT------"

if [[ ! -z $OUTPUT_ONLY_WARP ]]
then
	echo ""
	echo "Saving output with only the warp applied."
	cp $TEMPFILE $OUTPUT_ONLY_WARP
fi

##########################################################
# JACOBIAN MODULATION
##########################################################

if [[ -z $JACOBIAN ]]
then
	echo ""
	echo "-j argument not provided; creating determinant image for $WARP"
	
	JACOBIAN_CREATED='1'
	JACOBIAN=$(dirname $WARP)/JACOBIAN.nii.gz
	
	CreateJacobianDeterminantImage 3 $WARP $JACOBIAN
fi

MOD_COMMAND=(ImageMath 3 $TEMPFILE m $JACOBIAN $TEMPFILE)

echo ""
echo "Applyying Jacobian modulation wth fslmaths:"
echo "     ${MOD_COMMAND[@]}"

echo ""
echo "----BEGIN FSL OUTPUT----"
"${MOD_COMMAND[@]}"
echo "----END FSL OUTPUT------"

if [[ $JACOBIAN_CREATED == '1' ]]
then
	rm $JACOBIAN
fi

if [[ ! -z $OUTPUT_ONLY_MOD ]]
then
	echo ""
	echo "Saving output with only the warp and Jacobian modulation applied."
	cp $TEMPFILE $OUTPUT_ONLY_MOD
fi

##########################################################
# SMOOTHING
##########################################################

if [[ $SMOOTHING == '0' ]]
then
	echo "Smoothing set to 0; omitting..."
else

	SMOOTH_COMMAND=(fslmaths $TEMPFILE -s $SMOOTHING $OUTPUT)

	echo ""
	echo "Smoothing final warped GM:"
	echo "     ${SMOOTH_COMMAND[@]}"

	echo ""
	echo "----BEGIN FSL OUTPUT----"
	"${SMOOTH_COMMAND[@]}"
	echo "----END FSL OUTPUT------"

fi

echo ""
echo "Augmenting JSON for final output..."

FINAL_JSON=`dirname "$OUTPUT"`/`basename "$OUTPUT" .nii.gz`.json
json="{\"VbmProcessing\":{\"Input\": \"$INPUT\", \"Reference\": \"$REFERENCE\", \"Warp\": \"$WARP\", \"JacobianModulation\": \"1\", \"SmoothingMm\": \"$SMOOTHING\", \"Date\": \"$(date +%Y-%m-%d)\"}}"
add_to_json -i $JSONPATH -j "$json" -o "$FINAL_JSON" -l '.Preprocessing'

#####################################
#####################################
#####################################
#####################################

