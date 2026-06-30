#!/bin/sh

# Script for applying tissue segmentation using FSL FAST.

# This must be done AFTER skullstripping; a brain image
# must be provided to FAST.

# This script only produces the tissue segmentation PVEs;
# it does not preprocess them at all or move them into
# standard space.  That will be accomplished in a 
# subsequent scipt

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
	echo "Usage:	segmentation_fast.sh -i <brain> [-outputs] "
	echo ""
	echo "Description:"
	echo "    Create tissue segmentations of a brain image using FSL's FAST tool."
	echo ""
	echo "Required Arguments:"
	echo "    -i <path>    path to an input T1 image that HAS BEEN SKULLSTRIPPED"
	echo ""
	echo "Output Arguments (at least one required)"
	echo "    -g <path>    where to output gray matter PVE"
	echo "    -w <path>    where to output white matter PVE"
	echo "    -c <path>    where to output CSF PVE"
	echo ""
	}

while getopts hi:g:w:c: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	brainpath=${OPTARG};;
	g)	GM_PVE=${OPTARG};;
	w)  WM_PVE=${OPTARG};;
	c)  CSF_PVE=${OPTARG};;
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

if [[ -z $brainpath ]]
then
	echo ""
	echo "ERROR: An input image (-i) is required.  Exiting."
	echo ""
	usage;
	exit 1
fi

if [[ ! -f $brainpath ]]
then
	echo ""
	echo "ERROR: Cannot find input (-i) '$brainpath'.  Exiting."
	echo ""
	exit 1
fi

if [[ -z $GM_PVE && -z $WM_PVE && -z $CSF_PVE ]]
then
	echo ""
	echo "ERROR: At least one output (-g, -w, or -c) must be specified.  Exiting."
	echo ""
	usage;
	exit 1
fi

##########################################################
# CHECK DEPENDENCIES
##########################################################

SOFTWARE_NEEDED="fast"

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
echo "--------------------------"
echo "Tissue Segmentation (FAST)"
echo "--------------------------"
echo ""

echo "Input: $brainpath"
echo "Output gray matter PVE: $GM_PVE"
echo "Output white matter PVE: $WM_PVE"
echo "Output CSF PVE: $CSF_PVE"

# find original jsonpath
brainname=`basename $brainpath`
jsonpath=`dirname $brainpath`/`basename $brainname .nii.gz`.json
if [[ ! -f $jsonpath ]]
then
	echo "WARNING: No JSON sidecar file found for $brainpath; one will be created."
fi

##########################################################
# TEMPORARY WORKING DIRECTORY
##########################################################

echo ""
echo "Creating temporary working directory for doing segmentation."

STARTINGDIR=`pwd`
WORKINGDIR=`mktemp -d /tmp/tissueseg_XXXXXXXX`

echo ""
echo "Moving into temporary working directory at '$WORKINGDIR'."

cd $WORKINGDIR

# cleanup function; but only used if running sequentially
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
# MAIN
##########################################################

PREFIX=FAST
SEG_COMMAND=(fast -o $PREFIX -v $brainpath)

echo ""
echo "Running segmentation with FAST:"
echo "     ${SEG_COMMAND[@]}"

echo ""
echo "----BEGIN FAST OUTPUT----"
"${SEG_COMMAND[@]}"
echo "----END FAST OUTPUT------"

##########################################################
# LABEL FAST OUTPUTS
##########################################################

FULLPREFIX=${WORKING_DIR}/${PREFIX}

FAST_MIXELTYPE=${PREFIX}_mixeltype.nii.gz
FAST_GM_PVE=${PREFIX}_pve_1.nii.gz
FAST_WM_PVE=${PREFIX}_pve_2.nii.gz
FAST_CSF_PVE=${PREFIX}_pve_0.nii.gz
FAST_SEG=${PREFIX}_seg.nii.gz
FAST_PVE_SEG=${PREFIX}_pveseg.nii.gz

##########################################################
# MOVE OUTPUTS
##########################################################

if [[ ! -z $GM_PVE ]]
then
	echo ""
	echo "Moving FAST GM PVE to $GM_PVE..."
	
	cp $FAST_GM_PVE $GM_PVE
	
	echo "Augmenting JSON..."
	
	gm_json=`dirname "$GM_PVE"`/`basename "$GM_PVE" .nii.gz`.json
	json="{\"TissueSegmentation\":{\"Program\": \"FAST\", \"Input\": \"$brainpath\", \"SegmentationType\": \"GM\", \"PVE\": \"1\", \"Date\": \"$(date +%Y-%m-%d)\"}}"
	add_to_json -i $jsonpath -j "$json" -o "$gm_json" -l '.Preprocessing'
	
fi

if [[ ! -z $WM_PVE ]]
then
	echo ""
	echo "Moving FAST WM PVE to $WM_PVE..."
	
	cp $FAST_WM_PVE $WM_PVE
	
	echo "Augmenting JSON..."
	
	wm_json=`dirname "$WM_PVE"`/`basename "$WM_PVE" .nii.gz`.json
	json="{\"TissueSegmentation\":{\"Program\": \"FAST\", \"Input\": \"$brainpath\", \"SegmentationType\": \"WM\", \"PVE\": \"1\", \"Date\": \"$(date +%Y-%m-%d)\"}}"
	add_to_json -i $jsonpath -j "$json" -o "$wm_json" -l '.Preprocessing'
	
fi

if [[ ! -z $CSF_PVE ]]
then
	echo ""
	echo "Moving FAST CSF PVE to $CSF_PVE..."
	
	cp $FAST_CSF_PVE $CSF_PVE
	
	echo "Augmenting JSON..."
	
	csf_json=`dirname "$CSF_PVE"`/`basename "$CSF_PVE" .nii.gz`.json
	json="{\"TissueSegmentation\":{\"Program\": \"FAST\", \"Input\": \"$brainpath\", \"SegmentationType\": \"CSF\", \"PVE\": \"1\", \"Date\": \"$(date +%Y-%m-%d)\"}}"
	add_to_json -i $jsonpath -j "$json" -o "$csf_json" -l '.Preprocessing'
	
fi

#####################################
#####################################
#####################################
#####################################

