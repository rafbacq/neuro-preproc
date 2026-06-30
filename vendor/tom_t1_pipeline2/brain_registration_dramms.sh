#!/bin/bash

# Script for registering a brain to MNI, using DRAMMS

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
	echo "     brain_registration_dramms.sh -i <brain> [-r <reference>] [-o <output>] [-a <affine.mat>] [-w <warp.nii>] [-j <jacobian.nii>]"
	echo ""
	echo "Description:"
	echo "     Register a brain to MNI space.  Provide a skull-stripped T1 image (-i) apply DRAMMS to register the image"
	echo "     to an MNI template.  Other outputs can be saved using supplemental arguments (see below)."
	echo "     Note that DRAMMS internally calls FLIRT to intialization the registration with an affine step.  "
	echo ""
	echo "Required Arguments:"
	echo "     -i <path.nii.gz>     Path to a skull-stripped T1 image (.nii.gz)"
	echo ""
	echo "Optional Arguments (*):"
	echo "     -r <path.nii.gz>     Path to an MNI template.  If not specified, tries to use the 1mm MNI template from FSL."
	echo "     -o <path.nii.gz>     Path to save the registered image."
	echo "     -w <path.nii.gz>     Path to save warp field.  THIS WILL INCLUDE THE AFFINE & NONLINEAR REGISTRATION STEPS."
	echo "     -j <path.nii.gz>     Path to save the Jacobian determinant of the warp field. THIS WILL INCLUDE THE AFFINE &" 
	echo "                          NONLINEAR REGISTRATION STEPS."
	echo ""
	echo "     * At least one optional argument must be provided."
	echo ""
	}

# default argument
reference=${FSLDIR}/data/standard/MNI152_T1_1mm_brain.nii.gz

while getopts hi:r:o:w:j: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	brainpath=${OPTARG};;
	r)  reference=${OPTARG};;
	o)	registered=${OPTARG};;
	w)  warp=${OPTARG};;
	j)  jacobian=${OPTARG};;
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
if [[ -z $brainpath ]]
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
if [[ -z $registered && -z $warp && -z $jacobian ]]
then
	echo ""
	echo "Error: At least one output argument (-o, -w, -j) must be provided."
	usage
	exit 1
fi

##########################################################
# CHECK DEPENDENCIES
##########################################################

module load ants > /dev/null 2>&1

SOFTWARE_NEEDED="flirt dramms"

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
echo "Output Warp Field (Affine + Nonlinear): $warp"
echo "Output Jacobian Determinant (Affine + Nonlinear): $jacobian"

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
# REGISTRATION
##########################################################

REGISTRATION_COMMAND=(dramms -S $brainpath -T $reference)

if [[ ! -z $registered ]]
then
	REGISTRATION_COMMAND+=(-O $registered)
fi

if [[ ! -z $warp ]]
then
	REGISTRATION_COMMAND+=(-D $warp)
fi

if [[ ! -z $jacobian ]]
then
	REGISTRATION_COMMAND+=(-J $jacobian)
fi

# parameters added with guidance from Aris
# -e 1 : Composition of transforms instead of addition
# -m 2 : Cubic B-spline interpolation
# -H   : rate to convert from global to local search
# -c 1 : use mutual-saliency but don't save map

REGISTRATION_COMMAND+=(-e 1 -m 2 -H "0.8" -c 1 -v -g '0.3' -n '10' -x 6 -y 7 -z 6)


echo ""
echo "Running DRAMMS registration command:"
echo "     ${REGISTRATION_COMMAND[@]}"

# run 

echo ""
echo "----- BEGIN DRAMMS OUTPUT -----"
"${REGISTRATION_COMMAND[@]}"
echo "-----  END DRAMMS OUTPUT  -----"

# -o: brain registered to MNI
if [[ ! -z $registered ]]
then
	
	echo ""
	echo "Augmenting JSON for output image..."
	
	registered_json=`dirname "$registered"`/`basename "$registered" .nii.gz`.json
	json="{\"MNIRegistration\": {\"Program\": \"DRAMMS\", \"Input\": \"$brainpath\", \"Date\": \"$(date +%Y-%m-%d)\", \"WarpField\":\"$warp\", \"JacobianDeterminant\":\"$jacobian\",}}"
	add_to_json -i $jsonpath -j "$json" -o "$registered_json" -l ".Preprocessing"
	
	echo "Done."
fi

echo ""

##########################################################
##########################################################
##########################################################
##########################################################
