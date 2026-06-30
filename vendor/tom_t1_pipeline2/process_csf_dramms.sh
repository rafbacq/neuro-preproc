#!/bin/sh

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
	echo "Usage:	process_csf_dramms.sh -i <gm> -r <ref> -w <warp> -o <output> [-j <jacobian>] []"
	echo ""
	echo "Description:"
	echo "    Warp a CSF PVE into the standard space.  Input is a CSF segmentation or PVE, a reference (target)"
	echo "    image, and a warp field defining the entire transformation from the subject space to the target."
	echo "    An output path is provided to save the warped image.  Optionally, an additional image with Jacobian"
	echo "    modulation can be saved. This script must be applied after segmentation, but also after registration."
	echo "    This script specifically works with registrations performed with DRAMMS."
	echo ""
	echo "Required Input Arguments:"
	echo "    -i <path>    path to a CSF segmentation or PVE"
	echo "    -r <path>    path to a reference file (to where the PVE is being warped)"
	echo "    -w <path>    path to the warp field defining the deformation to apply;"
	echo "                 this should include the affine translation if desired"
	echo "    -o <output>  Path to output image with only warping applied."
	echo ""
	echo "Optinal Output Arguments (at least one must be provided):"
	echo "    -J <output>  Path to output image with warping and Jacobian modulating applied."
	echo ""
	echo "Optional Arguments:"
	echo "    -j <path>    path to a Jacobian determinant for the provided (-w).  This just saves "
	echo "                 a small amount of time; it will be created if not provided"
	echo ""
	}

SMOOTHING=6
while getopts hi:r:w:o:j:J: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	INPUT=${OPTARG};;
	r)  REFERENCE=${OPTARG};;
	w)  WARP=${OPTARG};;
	o)	OUTPUT=${OPTARG};;
	J)  OUTPUT_WITH_MOD=${OPTARG};;
	j)  JACOBIAN=${OPTARG};;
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

SOFTWARE_NEEDED="dramms dramms-warp dramms-jacobian fslmaths"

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
echo "CSF Preprocessing"
echo "-------------------------"
echo ""

echo "Input CSF segmentation: $INPUT"
echo "Reference Image: $REFERENCE"
echo "Warp File: $WARP"
echo "Jacobian Determinant Image: $JACOBIAN"
echo "Output Image (Warped): $OUTPUT"
echo "Output Image (Warped + Modulated): $OUTPUT_WITH_MOD"

# find original jsonpath
inputname=`basename $INPUT`
JSONPATH=`dirname $INPUT`/`basename $inputname .nii.gz`.json
if [[ ! -f $JSONPATH ]]
then
	echo "WARNING: No JSON sidecar file found for $INPUT; one will be created."
fi

##########################################################
# WARP
##########################################################

WARP_COMMAND=(dramms-warp $INPUT $WARP $OUTPUT -v)

echo ""
echo "Warping segmentation to reference with dramms-warp:"
echo "     ${WARP_COMMAND[@]}"

echo ""
echo "----BEGIN DRAMMS OUTPUT----"
"${WARP_COMMAND[@]}"
echo "----END DRAMMS OUTPUT------"

echo ""
echo "Augmenting JSON for final output..."

FINAL_JSON=`dirname "$OUTPUT"`/`basename "$OUTPUT" .nii.gz`.json
json="{\"CSFProcessing\":{\"Input\": \"$INPUT\", \"Reference\": \"$REFERNCE\", \"Warp\": \"$WARP\", \"JacobianModulation\": \"0\",  \"Date\": \"$(date +%Y-%m-%d)\"}}"
add_to_json -i $JSONPATH -j "$json" -o "$FINAL_JSON" -l '.Preprocessing'

##########################################################
# JACOBIAN MODULATION
##########################################################

if [[ ! -z $OUTPUT_WITH_MOD ]]
then

	if [[ -z $JACOBIAN ]]
	then
		echo ""
		echo "-j argument not provided; creating determinant image for $WARP"

		JACOBIAN_CREATED='1'
		JACOBIAN=$(dirname $WARP)/JACOBIAN.nii.gz

		dramms-jacobian $WARP $JACOBIAN -f $INPUT -t $REFERENCE
	fi

	MOD_COMMAND=(fslmaths $OUTPUT -mul $JACOBIAN $OUTPUT_WITH_MOD)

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
fi


#####################################
#####################################
#####################################
#####################################

