#!/bin/sh

# Script for running skull stripping multimodal JLF (using ANTS tools)

##########################################################

##########################################################
# PARSE ARGUMENTS
##########################################################

# Define help text for the script.
usage() {
	echo "Usage:	skullstripping_multimodal_jlf.sh -i <t1path> -x <t1_atlas_list> -y <t2_atlas_list> -l <label_list> -L <logdir> [outputs] [options] "
	echo ""
	echo "Description:"
	echo "    Skullstrip a T1 image with multimodal joint label fusion.  Each 'atlas' requires a "
	echo "    T1 scan, a T2 scan, and binary brain labels.  The T1 and T2 are used to register the "
	echo "    labels to the input, and ANTS joint label fusion is used to merge the labels."
	echo ""
	echo "Required Arguments:"
	echo "    -i <path>    path to an input T1 image"
	echo "    -x <file>    path to a text file containing newline-separated paths to T1 atlases to use"
	echo "    -y <file>    path to a text file containing newline-separated paths to T2 atlases to use"
	echo "    -l <file>    path to a text file containing newline-separated paths to atlas-labels"
	echo ""
	echo "Output Arguments (one must be provided):"
	echo "    -b <path>    where to output skullstripped image"
	echo "    -m <path>    where to output brain mask"
	echo ""
	echo "Optional Arguments"
	echo "    -S           Use SLURM (recommmended; running without SLURM is very long and untested!)"
	echo "    -L <dir>     directory where to copy text/log/script files create by this program"
	echo "    -d <jobid>   SLURM dependency to make the registration jobs wait for (not required even if using SLURM)"
	echo "    -H <path>    path to the HELPERS.sh script; which contains code for augmenting the JSON of outputs.  This should be automatically located."
	echo ""
	}

# read arguments
USE_SLURM='0'
while getopts hi:x:y:l:b:m:L:d:S arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	t1path=${OPTARG};;
	x)	t1list=${OPTARG};;
	y)  t2list=${OPTARG};;
	l)	labellist=${OPTARG};;
	b)	brain=${OPTARG};;
	m)  brainmask=${OPTARG};;
	L)  loggingdir=${OPTARG};;
	d)  dependency=${OPTARG};;
	S)  USE_SLURM='1';;
	H)  helpersarg=${OPTARG};;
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

if [[ -z $t1path || -z $t1list || -z $t2list || -z $labellist ]]
then
	echo ""
	echo "ERROR: The input image (-i) and atlas path text files (-x, -y, -l) are all required argmuments.  Exiting."
	echo ""
	usage;
	exit 1
fi

if [[ ! -f $t1path || ! -f $t1list || ! -f $t2list || ! -f $labellist ]]
then
	if [[ $USE_SLURM == '1' ]]
	then
		echo ""
		echo "WARNING: One of the inputs -i, -x, -y, -l does not exist at time of call.  Will still try to submit SLURM scripts."
		echo ""
	else
		echo ""
		echo "ERROR: Cannot find at least one of the -i, -x, -y, or -l arguments.  Exiting."
		echo ""
		exit 1
	fi
fi

if [[ -z $brain && -z $brainmask ]]
then
	echo ""
	echo "ERROR: At least one output (-m or -b) must be specified.  Exiting."
	echo ""
	usage;
	exit 1
fi

if [[ ! -z $loggingdir && ! -d $loggingdir ]]
then
	echo ""
	echo "ERROR: Cannot find specified logging directory (-L) '$loggingdir'.  Exiting."
	echo ""
	exit 1
fi

SLURM_FOUND=`command -v sbatch`
if [[ $USE_SLURM == '1' && -z $SLURM_FOUND ]]
then
	echo ""
	echo "ERROR: SLURM requested (-S), but can't find sbatch.  Exiting."
	echo ""
	exit 1
fi

n_t1=`cat $t1list | wc -l`
n_t2=`cat $t2list | wc -l`
n_labels=`cat $labellist | wc -l`
if [[ $n_t1 != $n_t2 ]] || [[ $n_t1 != $n_labels ]]
then
	echo ""
	echo "ERROR: Number of T1 atlases ($n_t1) does not match number of T2 atlases ($n_t2) or labels ($n_labels).  Check the text files.  Exiting."
	echo ""
	exit 1
fi

##########################################################
# HANDLE HELPERS
##########################################################

if [[ -z $HELPERS ]]
then
	if [[ ! -z $helpersarg ]]
	then
		HELPERS=$helpersarg
	else
		SCRIPT_DIR=`dirname $(realpath ${0})`
		HELPERS=${SCRIPT_DIR}/helpers.sh
	fi
fi

if [[ ! -f $HELPERS ]]
then
	echo ""
	echo "ERROR: Problem locating 'helpers.sh' script (required for writing to batch scripts). Exiting."
	echo ""
	exit 1
fi

source $HELPERS

##########################################################
# SET JOB ID LOG FILES
##########################################################

# used when running with SLURM
# saves the job IDs so that other scripts can access them

REG_IDS_TXT="REG_IDS.txt"
JLF_ID_TXT="JLF_ID.txt"

##########################################################
# CHECK DEPENDENCIES
##########################################################

SOFTWARE_NEEDED="antsRegistrationSyNQuick.sh antsApplyTransforms antsJointFusion ImageMath fslmaths"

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
echo "--------------"
echo "Multimodal JLF"
echo "--------------"
echo ""

echo "Input: $t1path"
echo "Output brain: $brain"
echo "Output brain mask: $brainmask"
echo "T1 Atlases: $t1list"
echo "T2 Atlases: $t2list"
echo "Atlas Labels: $labellist"
echo "Number Atlases: $n_t1"
echo "Logging Directory: $loggingdir"
echo "Using SLURM (1=yes, 0=no): $USE_SLURM"
echo "SLURM Dependency: $dependency"

# find original jsonpath
t1name=`basename $t1path`
jsonpath=`dirname $t1path`/`basename $t1name .nii.gz`.json
if [[ ! -f $jsonpath ]]
then
	echo "WARNING: No JSON sidecar file found for $t1path; one will be created."
	echo ""
fi

##########################################################
# TEMPORARY WORKING DIRECTORY
##########################################################

echo ""
echo "Creating temporary working directory for doing skullstripping."

STARTINGDIR=`pwd`
WORKINGDIR=`mktemp -d /tmp/jlf_XXXXXXXX`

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

if [[ $USE_SLURM == '0' ]]
then
	trap cleanup EXIT
	trap cleanup INT
fi

##########################################################
# ATLAS REGISTRATION
##########################################################

echo ""
echo "Step 1 : Registration"
echo "#####################"
echo ""

echo "Creating batch scripts for each registration."
echo ""

# save a subject specifier
id=`basename $t1name .nii.gz`

# counter for each registration
c=1

# save job ids and output names
jlf_depend_ids=""
reg_atlases=""
reg_labels=""

# main registration loop
while [[ $c -le $n_t1 ]]
do
	# collect files
	t1=`sed -n "${c}p" $t1list`
	t2=`sed -n "${c}p" $t2list`
	lab=`sed -n "${c}p" $labellist`
	
	# build reg command
	prefix="Reg_${c}"
	reg_command="antsRegistrationSyNQuick.sh -d 3 -p f -j 1 -n 1 -f $t1path -m $t1 -f $t1path -m $t2 -o ${prefix}_"

	# build transforms command
	aff_file="${prefix}_0GenericAffine.mat"
	warp_file="${prefix}_1Warp.nii.gz"
	labels_warped="Labels_${c}_Warped.nii.gz"
	warp_command="antsApplyTransforms -d 3 --float 1 -n NearestNeighbor -i $lab -r $t1path -o $labels_warped.nii.gz -t $warp_file -t $aff_file"
	
	# create an actual batch script
	batch_script=${prefix}.batch
	echo "#!/bin/bash" > $batch_script
	echo "module load ants" >> $batch_script
	echo "$reg_command" >> $batch_script
	echo "$warp_command" >> $batch_script
	
	# log
	echo ""
	echo "JLF REGISTRATION JOB ${c}/${n_t1}"
	echo "Registration Command: $reg_command"
	echo "Label Warp Command: $warp_command"
	
	# fork based on whether SLURM is used
	
	if [[ $USE_SLURM == '0' ]]
	then
		
		# with no SLURM, simply bash the batch script; they will run sequentially
		bash $batch_script
		
	else
		# create an sbatch command
		sbatch_command=(sbatch -J ${prefix}_${id} --chdir=$WORKINGDIR --parsable --time='03:00:00' --mem=8gb --output=${prefix}.log --export=ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=1 -N 1 -n 1)
		if [[ ! -z $dependency ]]
		then
			sbatch_command+=("--dependency=afterok:$dependency")
		fi
		sbatch_command+=($batch_script)
		
		echo "sbatch Command: ${sbatch_command[@]}"

		# submit the script
		jobid=`"${sbatch_command[@]}"`

		echo "Job ID: $jobid"
		echo ""
		sleep 1
	fi

	# keep track of files for each registration
	jlf_depend_ids="$jlf_depend_ids $jobid"
	reg_atlases="$reg_atlases ${prefix}_Warped.nii.gz"
	reg_labels="$reg_labels ${labels_warped}"
	
	c=$((c+1))
	
done

# record the job ids if SLURM is used
if [[ $USE_SLURM == '1' ]]
then
	echo "Recording job ids for registration at $REG_IDS_TXT"
	echo $jlf_depend_ids > $REG_IDS_TXT
	
	# immediately copy to logging dir if provided
	if [[ ! -z $loggingdir ]]
	then
		cp $REG_IDS_TXT $loggingdir
	fi
fi

##########################################################
# JOINT LABEL FUSION
##########################################################

echo ""
echo "Step 2 : Label Fusion"
echo "#####################"
echo ""

echo "Registered Atlases: $reg_atlases"
echo "Registered Labels: $reg_labels"
if [[ $USE_SLURM == '1' ]]
then
	echo "Job Dependencies: $jlf_depend_ids"
fi

echo""
echo "Creating batch script for JLF."
echo ""

# set in and out names
mvimg="MVImage.nii.gz"
mvmask="$(basename $mvimg .nii.gz)_Mask.nii.gz"
jlfmask_partial="partial_JLF_mask.nii.gz"
output="JLF_Mask.nii.gz"

# convert string of files to array
labels=($reg_labels)
atlases=($reg_atlases)

# build jlf command
jlf_command="antsJointFusion -d 3 -t $t1path --verbose -o $jlfmask_partial -x $mvmask"

for i in ${!labels[@]}
do 
	jlf_command="$jlf_command -g ${atlases[i]} -l ${labels[i]}"
done

# create jlf batch script
batch2=jlf.batch
echo "#!/bin/bash" > $batch2
echo "" >> $batch2

# - add JLF commands
echo "module load ants" >> $batch2
echo "module load fsl" >> $batch2
echo "" >> $batch2
echo "ImageMath 3 $mvimg MajorityVoting 0.8 ${labels[@]}" >> $batch2
echo "$jlf_command" >> $batch2
echo "ImageMath 3 $output max $jlfmask_partial $mvimg" >> $batch2
echo "" >> $batch2

# - load the helper scripts
echo "source $HELPERS" >> $batch2
echo "" >> $batch2

# - create brain segmentation and copy if desired
if [[ ! -z $brain ]]
then 
	tmp_brain=BRAIN.nii.gz
	brain_json=`dirname "$brain"`/`basename "$brain" .nii.gz`.json
	json="{\"SkullStripped\":{\"Program\": \"Ants JLF (Multimodal)\", \"T1Atlases\": \"$t1list\", \"T2Atlases\": \"$t2list\", \"Labels\": \"$labellist\", \"Input\": \"$t1path\", \"SLURM\": \"1\", \"Date\": \"$(date +%Y-%m-%d)\"}}"

	echo "fslmaths $t1path -mul $output $tmp_brain" >> $batch2
	echo "cp $tmp_brain $brain" >> $batch2
	echo "add_to_json -i $jsonpath -j '$json' -o '$brain_json' -l .Preprocessing" >> $batch2
	echo "" >> $batch2
fi

# - copy mask if desired
if [[ ! -z $brainmask ]]
then
	echo "cp $output $brainmask" >> $batch2
	echo "" >> $batch2
fi

# - copy text outputs if desired
if [[ ! -z $loggingdir ]]
then
	echo "cp $WORKINGDIR/*.batch $loggingdir" >> $batch2
	echo "cp $WORKINGDIR/*.log $loggingdir" >> $batch2
	echo "cp $WORKINGDIR/*.txt $loggingdir" >> $batch2
	echo "" >> $batch2
fi	

# - cleanup
echo "" >> $batch2
echo "cd $STARTINGDIR" >> $batch2
echo "rm -rf $WORKINGDIR" >> $batch2
echo "" >> $batch2

# fork based on whether SLURM is used
if [[ $USE_SLURM == '0' ]]
then

	# bash the jlf script
	bash $batch2

else

	jlf_id=`sbatch \
		-J "JLF_${id}" \
		--time='06:00:00' \
		--mem=8gb \
		--output=JLF.log \
		--chdir=$WORKINGDIR \
		--parsable \
		--export=HELPERS=$HELPERS,ITK_GLOBAL_DEFAULT_NUMBER_OF_THREADS=1 \
		-N 1 \
		-n 1 \
		--dependency=afterok${jlf_depend_ids//" "/":"} \
		$batch2`

	echo "JLF Job ID: $jlf_id"
	echo "Recording job ids for JLF at $JLF_ID_TXT"
	echo $jlf_id > $JLF_ID_TXT
	
	# immediately copy to logging dir if provided
	if [[ ! -z $loggingdir ]]
	then
		cp $JLF_ID_TXT $loggingdir
	fi

fi
	
# return to starting dir
cd $STARTINGDIR

#####################################
#####################################
#####################################
#####################################
