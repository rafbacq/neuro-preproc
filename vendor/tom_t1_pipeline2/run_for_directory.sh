#!/bin/sh

# Applies run_single.sh to all the T1 images in a directory.

##########################################################

##########################################################
# LOCATE MYSELF
##########################################################

# try to find directory of this script
# this fails if being sbatched
current_dir=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )

# if fails
if [[ ! -f ${current_dir}/run_for_image.sh ]]
then

	# default to using current working directory (and use --chdir with sbatch!)
	echo ""
	echo "Warning: Cannot find main 'run_for_image.sh' script at ${current_dir}."
	echo "Setting to current working directory: ${PWD}"
	current_dir=$PWD
fi

##########################################################
# PARSE ARGUMENTS
##########################################################

usage() { 	
	echo "Usage:"
	echo "run_for_directory.sh -i <inputdirectory> -o <outputdir> [options]"
	echo ""
	echo "Description:"
	echo "    Preprocess all the T1 images in a given directory."
	echo ""
	echo "    This script DOES NOT use SLURM by default; specify the -S flag to use SLURM."
	echo ""
	echo "Required Arguments:"
	echo "    -i <path>    input BIDS directory"
	echo "    -o <path>    output folder"
	echo ""
	echo "Optional Arguments:"
	echo ""
	echo "    -S           use SLURM"
	echo "    -c <path>    path to config.json file for determining BIDS file names and other paths"
	echo "    -X <method>  Method for brain extraction.  Either 'deepmrseg' (default) or 'multimodal_jlf'."
	echo "    -R <method>  Registration method.  Either 'ants' (default) or 'dramms'."
	echo "    -p <number>  Do part of of the pipeline.  See run_for_image.sh.  Default is '123456'."
	echo "    -O           runs the pipeline even if there are existing outputs."
	echo "    -P <pattern> Pattern for capturing images.  Default is '*_T1w.nii.gz'."
	echo "    -M <method>  Method for determining the BIDS subject/visit label of images to use."
	echo "                 Either the default 'dir' (checks the parent directories to find the IDs)"
	echo "                 or 'file' (checks the image name to pull the IDs).  These BOTH assume some"
	echo "                 sort of BIDS input; a different wrapper will need to be created to handle non-BIDS data."
	echo "    -f           Don't ask for confirmation before starting pipeline."
	echo
}

# ~~~~
# DEFAULTS

# config
if [[ -z $(command -v sbatch) ]] # check if on CHPC
then
	config=$current_dir/config.json
else
	config=$current_dir/configCHPC.json
fi

# using CHPC
slurm=0

# software
skullstrip_method='deepmrseg'
registration_method='ants'

# parts; defaults to running the whole pipeline
parts='123456'

# overwrite; rerun parts of the pipeline
overwrite=0

# image capture pattern
pattern="*_T1w.nii.gz"

# method to get subject/visit
method_bidsname="dir"

# ask confirmation
force=0

# ~~~~

while getopts hi:o:c:SX:R:p:OP:M:f arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	inputdir=${OPTARG};;
	o)	outputdir=${OPTARG};;
	c)	config=${OPTARG};;
	R)  registration_method=${OPTARG};;
	X)  skullstrip_method=${OPTARG};;
	S)  slurm=1;;
	p)  parts=${OPTARG};;
	O)  overwrite=0;;
	P)  pattern=${OPTARG};;
	M)  method_bidsname=${OPTARG};;
	f)  force=1;;
	?)	echo ""
		echo "Unknown arguments passed; exiting."
		echo ""
		usage;
		exit 1;;
	esac
done

##########################################################
# JOB IDENTIFIER
##########################################################

logname=run_$(date +%m%d%y_%H%M%S) # create a log name for this series of jobs


##########################################################
# MAIN FUNCTION
##########################################################

main () {

	if [[ -z $inputdir || -z $outputdir ]]
	then
		echo ""
		echo 'ERROR: One of the required arguments (-i, -o) is missing. Exiting.'
		echo ""
		usage
		exit 1
	fi

	if [[ ! -d $inputdir ]]
	then
		echo ""
		echo "ERROR: Cannot find input directory at $inputdir; exiting."
		echo ""
		exit 1
	fi

	if [[ ! -f $config ]]
	then
		echo ""
		echo "ERROR: Cannot find config file at $config; exiting."
		echo ""
		exit 1
	fi

	if [[ $method_bidsname != 'dir' && $method_bidsname != 'file' ]]
	then
		echo ""
		echo "ERROR: -M must be 'dir' or 'name', not $method_bidsname."
		echo ""
		exit 1
	fi

	echo ""
	echo "--- TOM'S T1 PIPELINE ---"
	echo ""
	echo "Running for directory: $inputdir"
	echo "Outputting to directory: $outputdir"
	echo "Configuration file: $config"
	echo "Use SLURM: $slurm"
	echo "Skullstripping Software: $skullstrip_method"
	echo "Registration Software: $registration_method"
	echo "Image Capture Pattern: $pattern"

	echo ""
	echo "---                   ---"
	
	# find all the images
	images=$(find $inputdir -name "$pattern")
	N=$(echo $images | wc -w)
	echo ""
	echo "Found $N images matching pattern '$pattern'"
	
	if [[ $force == 1 ]]
	then
		ans='y'
	else
		echo "Continue? [y/n]"
		read ans
	fi
	
	
	if [[ $ans == 'y' || $ans == 'Y' || $ans == 'yes' ]]
	then
	
		echo ""
		echo "Creating output directory: '$outputdir'"
		mkdir -p $outputdir # create outputdir
	
		for img in $images
		do

			if [[ $method_bidsname == 'dir' ]]
			then
				subject=$(basename $(dirname $(dirname $(dirname $img))))
				visit=$(basename $(dirname $(dirname $img)))

			elif [[ $method_bidsname == 'file' ]]
			then
				base=$(basename $img)
				subject=$(echo $base | grep -Eo "sub-[a-zA-Z0-9]+")
				visit=$(echo $base | grep -Eo "ses-[a-zA-Z0-9]+")
			fi

			if [[ -z $subject || -z $visit ]]
			then
				echo "Skipping '$img' (could not determine BIDS subject/visit.)"
				continue
			fi

			command=(${current_dir}/run_for_image.sh -i $img -o $outputdir -s $subject -v $visit -c $config -l $logname -X $skullstrip_method -R $registration_method -p $parts)
			
			if [[ $overwrite == 1 ]]
			then
				command+=(-O)
			fi

			if [[ $slurm == 1 ]]
			then
				command+=(-S)
			fi

			echo ""
			echo "Applying pipeline for '$img' with subject='$subject' and visit='$visit'..."
			echo ""
			echo "COMMAND: ${command[@]}"

			# submit
			${command[@]}
		
		done
	fi
}

##########################################################
# MAIN
##########################################################

mkdir -p ${outputdir}/logs
touch ${outputdir}/logs/${logname}.txt
main 2>&1 | tee -i ${outputdir}/logs/${logname}.txt

##########################################################
##########################################################
##########################################################
##########################################################
