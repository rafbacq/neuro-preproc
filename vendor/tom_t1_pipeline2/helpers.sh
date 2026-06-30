#!/bin/sh

# Helper functions for tom_t1_pipeline

# Get the BIDS subject name of a subject
get_bidssubject() {
	if [[ $1 == sub-* ]]
	then
		echo $1
	else
		echo sub-$1
	fi
}
	
# Get the BIDS visit name of a visit
get_bidsvisit() { 
	if [[ $1 == ses-* ]]
	then
		echo $1
	else
		echo ses-$1
	fi
}

# Find an input file with a given regex pattern
find_input_file_usage() {
	echo "HELPTEXT"
}

find_input_file() {
	local OPTIND o a
	while getopts hp:f: arg
	do
		case $arg in
		h)	find_input_file_usage
			exit 0;;
		p) 	argpattern=${OPTARG};;
		f) 	argfolder=${OPTARG};;
		?)	echo ""
			echo "Unknown arguments passed; exiting."
			echo ""
			find_input_file_usage
			exit 1;;
		esac
	done
	shift $((OPTIND-1))
	
	if [[ $argpattern == 'null' ]]
	then
		echo >&2 ""
		echo >&2 "ERROR: Pattern passed is empty; exiting."
		echo >&2 ""
		exit 1
	fi

	# for now, stop if more than one file is found
	# could handle this by processing multiple files if found
	# or could make user update config.json to be more specific
	output=`find $argfolder -name "$argpattern"`
	if [[ -z $output ]]
	then
		echo >&2 ""
		echo >&2 "ERROR: No valid input file found with pattern $argpattern at $argfolder; exiting."
		echo >&2 ""
		exit 1
	fi
	
	if [[ ! $(echo `echo $output | wc -l`) == '1' ]]
	then
		echo >&2 ""
		echo >&2 "ERROR: More than one valid input file found with pattern $argpattern at $argfolder; exiting."
		echo >&2 ""
		exit 1
	fi
	
	# return
	echo $output
}

# helper script for submitting generic commands to SLURM
# more arguments need to be added to get at more options of sbatch
slurm_submit_helper_usage() {
	echo "HELPTEXT"
}

slurm_submit_helper() {
	argdependency=''
	local OPTIND o a
	while getopts hc:d:J:l:T: arg
	do
		case $arg in
		h)	slurm_submit_helper_usage
			exit 0;;
		c) 	argcommand=${OPTARG};;
		d) 	argdependency=${OPTARG};;
		J) 	argjobname=${OPTARG};;
		l) 	arglogfile=${OPTARG};;
		T)	argtime=${OPTARG};;
		?)	echo ""
			echo "Unknown arguments passed; exiting."
			echo ""
			slurm_submit_helper_usage
			exit 1;;
		esac
	done
	shift $((OPTIND-1))
	
	mkdir -p `dirname $arglogfile`
	if [[ -z $argdependency ]]
	then
		sbatch\
			--parsable\
			-J $argjobname\
			--output=$arglogfile\
			--time=$argtime\
			$argcommand
	else
		sbatch\
			--parsable\
			-J $argjobname\
			--output=$arglogfile\
			--time=$argtime\
			--dependency=$argdependency\
			$argcommand
	fi
}

# find an ouputfile name from the configuration JSON file
#get_output_filename_usage() {
#	echo ""
#	echo "Usage:"
#	echo "get_output_filename -c <config.json> -s <sourcename> -j <jsonquery>"
#	echo ""
#}
#
#get_output_filename() {
#	local OPTIND o a
#	while getopts hc:s:j: arg
#	do
#		case $arg in
#		h)	get_output_filename_usage
#			exit 0;;
#		c) 	argconfig=${OPTARG};;
#		s) 	argsource=${OPTARG};;
#		j) 	argjson=${OPTARG};;
#		?)	echo >&2 ""
#			echo >&2 "Unknown arguments passed; exiting."
#			echo >&2 ""
#			get_output_filename_usage
#			exit 1;;
#		esac
#	done
#	shift $((OPTIND-1))
#	
#	jsonentry=`jq -r "$argjson // empty" ${argconfig}`
#	if [[ -z $jsonentry ]]
#	then
#		echo >&2 ""
#		echo >&2 "ERROR: Cannot find entry ${argjson} in ${argconfig}."
#		echo >&2 ""
#		exit 1
#	fi
#	source_replaced=${jsonentry/SOURCE/"$argsource"}
#	echo ${source_replaced}
#}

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

# convert the output of FAST (which has default names for the PVEs) to BIDS compliant names
# also removes some unneeded files
handle_fast_output_usage() {
	echo ""
	echo "Usage:"
	echo "handle_fast_output -i <fast_output_directory> -s <sourcename> -c <config.json>"
	echo ""
}

handle_fast_output() {
	local OPTIND o a
	while getopts hi:s:c: arg
	do
		case $arg in
		h)	handle_fast_output_usage
			exit 0;;
		c) 	argconfig=${OPTARG};;
		i) 	arginput=${OPTARG};;
		s) 	argname=${OPTARG};;
		?)	echo >&2 ""
			echo >&2 "Unknown arguments passed; exiting."
			echo >&2 ""
			handle_fast_output_usage
			exit 1;;
		esac
	done
	shift $((OPTIND-1))
	
	# find the desired names for the PVEs
	pve_csf=${arginput}/`get_output_filename -c $argconfig -s $argname -j ".names.segmentation.pve_csf"`
	pve_gm=${arginput}/`get_output_filename -c $argconfig -s $argname -j ".names.segmentation.pve_gm"`
	pve_wm=${arginput}/`get_output_filename -c $argconfig -s $argname -j ".names.segmentation.pve_wm"`
	
	# move the FAST output to desired names
	mv ${arginput}/${argname}_pve_0.nii.gz $pve_csf
	mv ${arginput}/${argname}_pve_1.nii.gz $pve_gm
	mv ${arginput}/${argname}_pve_2.nii.gz $pve_wm
	
	# remove FAST outputs we aren't using
	rm ${arginput}/${argname}_mixeltype.nii.gz 
	rm ${arginput}/${argname}_pveseg.nii.gz
	rm ${arginput}/${argname}_seg.nii.gz 
	
}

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
