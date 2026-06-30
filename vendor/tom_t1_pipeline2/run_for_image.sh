#!/bin/sh

# This script is for running the preprocessing on a single T1 image, creating output in BIDS* format.

# * output is not strictly in BIDS format; this may be improved eventually.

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
	echo "run_for_image.sh -i <input> -o <outputdir> [options]"
	echo ""
	echo "Description:"
	echo "    Preprocess a single T1 image.  The following steps are applied to the image: preskullstripping (bias correction & reorientation),"
	echo "    skullstripping, registration to MNI, segmentation, gray matter warping/modulation, CSF warping.  An output directory for each of"
	echo "    these steps is created, each in a pseudo-BIDS format."
	echo ""
	echo "Required Arguments:"
	echo "    -i <path>    input BIDS directory"
	echo "    -o <path>    output folder"
	echo "    -s <sub>     The ID to use for the BIDS subject, WITH the 'sub-' prefix (e.g. sub-002S0413)."
	echo "    -v <ses>     The ID for the session code, WITH the 'ses-' prefix (e.g. ses-20120327)."
	echo ""
	echo "Optional Arguments (Method Selection)"
	echo "    -X <method>  Mehtod for brain eXtraction.  Default is 'deepmrseg', other options are 'multimodal_jlf'."
	echo "    -R <method>  Registration software, currently can be 'ants' (default) or 'dramms'."
	echo ""
	echo "Optional Arguments (Other)"
	echo "    -c <path>    path to config.json file for determining BIDS file names and other paths"
	echo "    -S           use SLURM"
	echo "    -l <name>    A name to use for identifying the job when logging."
	echo "    -p <numbers> Do part of of the pipeline.  For each number in the string passed to -p, the corresponding step is run:"
	echo "                     1 = preskullstripping, 2 = skullstripping, 3 = registration,"
	echo "                     4 = segmentation, 5 = GM VBM, 6 = CSF Warping"
	echo "                 Default is '123456', which runs the whole pipeline."
	echo "    -O           Overwrite; runs the pipeline even if there are existing outputs."
    echo "    -L           'Light mode' - omits creation of some intermediary files during registration & VBM."
	echo ""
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

# method args
PRE_SKULL_STRIPPING_OPT='preskullstripping'
SKULL_STRIPPING_OPT='deepmrseg'
REGISTRATION_OPT='ants'
SEGMENTATION_OPT='fast'
VBM_OPT='ants'
CSF_OPT='ants'

# default software for registration (can overwrite above args)
REGISTRATION_SOFTWARE='ants'

# other args
slurm=0
logname=run_$(date +%m%d%y_%H%M%S)
parts='123456'
overwrite=0

# sleep time
SLEEPTIME=.25

# light mode
LIGHTMODE=0

# ~~~~

while getopts hi:o:s:v:V:IX:R:c:Sl:p:OL arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	input=${OPTARG};;
	o)	outputdir=${OPTARG};;
	s)  subject=${OPTARG};;
	v)	visit=${OPTARG};;
	c)	config=${OPTARG};;
	l)  logname=${OPTARG};;
	S)  slurm=1;;
	p)  parts=${OPTARG};;
	X)  SKULL_STRIPPING_OPT=${OPTARG};;
	R)  REGISTRATION_SOFTWARE=${OPTARG};;
	O)  overwrite=1;;
    L)  LIGHTMODE=1;;
	?)	echo ""
		echo "Unknown arguments passed; exiting."
		echo ""
		usage;
		exit 1;;
	esac
done

##########################################################
# CHECK ARGUMENTS
##########################################################

echo ''
echo 'Preprocessing Single Subject'
echo '----------------------------'
echo ""

# HELPERS

if [[ ! -f $current_dir/helpers.sh ]]
then
	echo ""
	echo 'ERROR: Cannot find required script "helpers.sh;" check the source code.'
	echo ""
	exit 1
else
	echo "- Found helpers.sh scripts at $current_dir/helpers.sh"
	source $current_dir/helpers.sh
	export HELPERS=$current_dir/helpers.sh
fi

# REQUIRED 

if [[ -z $input || -z $outputdir || -z $subject || -z $visit ]]
then
	echo ""
	echo 'ERROR: One of the required arguments (-i, -o, -s, -v) is missing. Exiting.'
	echo ""
	usage
	exit 1
else
	echo  "- All required arguments passed; continuing."
fi

if [[ ! -f $input ]]
then
	echo ""
	echo "ERROR: Cannot find input image at $input; exiting."
	echo ""
	exit 1
else
	echo  "- Found input image: $input."
fi

# CONFIG

if [[ ! -f $config ]]
then
	echo ""
	echo "ERROR: Cannot find config file at $config; exiting."
	echo ""
	exit 1
else
	echo  "- Found configuration JSON file at '$config'."
	export CONFIG=$config
fi

# BIDS SUBJECT / VISIT

echo  "- Setting subject='$subject', visit='$visit'."

# SLURM

if [[ $slurm == 1 ]]
then
	if [[ -z $(command -v sbatch) ]]
	then
		echo ""
		echo "ERROR: SLURM enabled (-S), but SLURM not found; exiting."
		echo ""
		exit 1
	else
		echo  "- Running with SLURM."
	fi
else
	echo  "- Running without SLURM."
fi

# REGISTRATION SOFTWARE

if [[ $REGISTRATION_SOFTWARE == 'ants' ]]
then
	REGISTRATION_OPT='ants'
	VBM_OPT='ants'
	CSF_OPT='ants'
fi

if [[ $REGISTRATION_SOFTWARE == 'dramms' ]]
then
	REGISTRATION_OPT='dramms'
	VBM_OPT='dramms'
	CSF_OPT='dramms'
fi


##########################################################
# DEPENDENCIES
##########################################################

# this could be more contditional on what tools are being used
# but keeping it more general for now

module load fsl > /dev/null 2>&1
module load ants > /dev/null 2>&1
module load afni > /dev/null 2>&1
module load dramms > /dev/null 2>&1

if [[ -z $(command -v fsl) ]]
then
	echo ""
	echo "ERROR: Cannot find required dependency, FSL.  Exiting."
	echo ""
	exit 1
else
	echo  "- Loaded dependency FSL, version: `cat $FSLDIR/etc/fslversion`"
fi

if [[ -z $(command -v ANTS) ]]
then
	echo ""
	echo "ERROR: Cannot find required dependency, ANTS.  Exiting."
	echo ""
	exit 1
else
	echo  "- Loaded dependency ANTS."
fi

if [[ -z $(command -v afni) ]]
then
	echo ""
	echo "ERROR: Cannot find required dependency, AFNI.  Exiting."
	echo ""
	exit 1
else
	echo  "- Loaded dependency AFNI, version: $(afni --version)"
fi

if [[ -z $(command -v dramms) && $REGISTRATION_SOFTWARE == 'dramms' ]]
then
	echo ""
	echo "ERROR: Cannot find required dependency, DRAMMS.  Exiting."
	echo ""
	exit 1
else
	echo  "- Loaded dependency DRAMMS, version: $(dramms --version | head -n 1)"
fi

# NOTE: DeepMRSeg is activated within the script by using the -C flag

##########################################################
# SET I/O NAMES
##########################################################

# pre-skullstripping
# ~~~~~~~~~~~~~~~~~~

# select a base name to use for all followup BIDS derivatives
# check whether input image is in BIDS format or not

baseinput=$(basename $input)
check_subject=$(echo $baseinput | grep -Eo "sub-[a-zA-Z0-9]+")
check_session=$(echo $baseinput | grep -Eo "ses-[a-zA-Z0-9]+")
if [[ ! -z $check_subject && ! -z $check_session ]]
then
	STARTING_BIDS_FILE=$input
else
	STARTING_BIDS_FILE=$(dirname $input)/${subject}_${visit}.nii.gz
fi

PSS_INPUT=$input
PSS_OUTPUT_DIR=$outputdir/preskullstripping/$subject/$visit/anat

PSS_OUTPUT_PAT=`jq -r ".names.preskullstripping.output" $CONFIG`
PSS_OUTPUT=${PSS_OUTPUT_DIR}/`get_bids_output -i $STARTING_BIDS_FILE -p $PSS_OUTPUT_PAT`

# skull-stripping
# ~~~~~~~~~~~~~~~

SS_INPUT=$PSS_OUTPUT

SS_OUTPUT_DIR=$outputdir/skullstripping/$subject/$visit/anat

BRAIN_PAT=`jq -r ".names.skullstripping.brain" $CONFIG`
BRAIN=${SS_OUTPUT_DIR}/`get_bids_output -i $SS_INPUT -p $BRAIN_PAT`

BRAINMASK_PAT=`jq -r ".names.skullstripping.brainmask" $CONFIG`
BRAINMASK=${SS_OUTPUT_DIR}/`get_bids_output -i $SS_INPUT -p $BRAINMASK_PAT`

T1LIST=`jq -r ".templates.t1" $CONFIG`
T2LIST=`jq -r ".templates.t2" $CONFIG`
LABELLIST=`jq -r ".templates.labels" $CONFIG`

# registration
# ~~~~~~~~~~~~

REG_INPUT=$BRAIN
MNI_BRAIN=${FSLDIR}/data/standard/MNI152_T1_1mm_brain.nii.gz

REG_OUTPUT_DIR=$outputdir/registration/$subject/$visit/anat

REG_OUTPUT_PAT=`jq -r ".names.registration.nonlinear_reg" $CONFIG`
REG_OUTPUT=${REG_OUTPUT_DIR}/`get_bids_output -i $REG_INPUT -p $REG_OUTPUT_PAT`

AFFINE_PAT=`jq -r ".names.registration.affine_mat" $CONFIG`
AFFINE=${REG_OUTPUT_DIR}/`get_bids_output -i $REG_INPUT -p $AFFINE_PAT`

WARP_PAT=`jq -r ".names.registration.warp" $CONFIG`
WARP=${REG_OUTPUT_DIR}/`get_bids_output -i $REG_INPUT -p $WARP_PAT`

COMBINEDTRANSFORM_PAT=`jq -r ".names.registration.combined_transform" $CONFIG`
COMBINEDTRANSFORM=${REG_OUTPUT_DIR}/`get_bids_output -i $REG_INPUT -p $COMBINEDTRANSFORM_PAT`

JACOBIAN_PAT=`jq -r ".names.registration.jacobian" $CONFIG`
JACOBIAN=${REG_OUTPUT_DIR}/`get_bids_output -i $REG_INPUT -p $JACOBIAN_PAT`

# segmentation
# ~~~~~~~~~~~~

SEG_INPUT=$BRAIN

SEG_OUTPUT_DIR=${outputdir}/segmentation/$subject/$visit/anat

GM_PVE_PAT=`jq -r ".names.segmentation.pve_gm" $CONFIG`
GM_PVE=${SEG_OUTPUT_DIR}/`get_bids_output -i $SEG_INPUT -p $GM_PVE_PAT`

WM_PVE_PAT=`jq -r ".names.segmentation.pve_wm" $CONFIG`
WM_PVE=${SEG_OUTPUT_DIR}/`get_bids_output -i $SEG_INPUT -p $WM_PVE_PAT`

CSF_PVE_PAT=`jq -r ".names.segmentation.pve_csf" $CONFIG`
CSF_PVE=${SEG_OUTPUT_DIR}/`get_bids_output -i $SEG_INPUT -p $CSF_PVE_PAT`

# VBM (GM)
# ~~~~~~~~

VBM_INPUT=${GM_PVE}

VBM_OUTPUT_DIR=$outputdir/vbm/$subject/$visit/anat

VBM_GM_OUTPUT_PAT=`jq -r ".names.segmentation.pve_gm_std_mod_smooth" $CONFIG`
VBM_GM_OUTPUT=${VBM_OUTPUT_DIR}/`get_bids_output -i $GM_PVE -p $VBM_GM_OUTPUT_PAT`

VBM_GM_OUTPUT_NOMOD_PAT=`jq -r ".names.segmentation.pve_gm_std" $CONFIG`
VBM_GM_OUTPUT_NOMOD=${VBM_OUTPUT_DIR}/`get_bids_output -i $GM_PVE -p $VBM_GM_OUTPUT_NOMOD_PAT`

VBM_GM_OUTPUT_NOSMOOTH_PAT=`jq -r ".names.segmentation.pve_gm_std_mod" $CONFIG`
VBM_GM_OUTPUT_NOSMOOTH=${VBM_OUTPUT_DIR}/`get_bids_output -i $GM_PVE -p $VBM_GM_OUTPUT_NOSMOOTH_PAT`

VBM_WARP=$COMBINEDTRANSFORM

VBM_REFERENCE=$MNI_BRAIN

VBM_JACOBIAN=$JACOBIAN

VBM_SMOOTHING='2.54'

# WARP CSF
# ~~~~~~~~

CSF_INPUT=${CSF_PVE}

CSF_OUTPUT_DIR=$outputdir/csf/$subject/$visit/anat

CSF_WARPED_PAT=`jq -r ".names.segmentation.pve_csf_std" $CONFIG`
CSF_WARPED=${CSF_OUTPUT_DIR}/`get_bids_output -i $CSF_INPUT -p $CSF_WARPED_PAT`

CSF_WARPED_MOD_PAT=`jq -r ".names.segmentation.pve_csf_std_mod" $CONFIG`
CSF_WARPED_MOD=${CSF_OUTPUT_DIR}/`get_bids_output -i $CSF_INPUT -p $CSF_WARPED_MOD_PAT`

##########################################################
# IDENTIFY STEPS
##########################################################

DO_PRESKULLSTRIP=$(echo $parts | grep 1)
DO_SKULLSTRIP=$(echo $parts | grep 2)
DO_REGISTRATION=$(echo $parts | grep 3)
DO_SEGMENTATION=$(echo $parts | grep 4)
DO_VBM=$(echo $parts | grep 5)
DO_CSF=$(echo $parts | grep 6)

##########################################################
# MAIN
##########################################################

# STEP 1: PRE-SKULL STRIPPING #
# --------------------------- #

echo ""
if [[ ! -z $DO_PRESKULLSTRIP ]]
then
	mkdir -p $PSS_OUTPUT_DIR
fi

BASE_PSS_COMMAND=(${current_dir}/preskullstripping.sh -i $PSS_INPUT -o $PSS_OUTPUT)

# ~~~ EXISTING OUTPUT
if [[ -f $PSS_OUTPUT && $overwrite == 0 ]]
then
	echo ""
	echo "Existing pre-skullstripped output '$PSS_OUTPUT', not rerunning."
	echo ""
	
	PSS_COMMAND=""
	
elif [[ -z $DO_PRESKULLSTRIP ]]
then
	
	echo ""
	echo "Preskullstripping not selected; not running."
	echo ""
	
	PSS_COMMAND=""

# ~~~ PRESKULL STRIPPING WITHOUT SLURM
elif [[ $PRE_SKULL_STRIPPING_OPT == 'preskullstripping' && $slurm == 0 ]]
then

	echo ""
	echo "Running pre-skullstripping for $baseinput WITHOUT SLURM."
	
	# build command
	PSS_COMMAND=("${BASE_PSS_COMMAND[@]}")
	
	# run
	"${PSS_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1


# ~~~ PRESKULL STRIPPING WITH SLURM
elif [[ $PRE_SKULL_STRIPPING_OPT == 'preskullstripping' && $slurm == 1 ]]
then
	
	echo ""
	echo "Running pre-skullstripping for $baseinput WITH SLURM."
	
	# make logging dir
	log=${outputdir}/preskullstripping/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
	
	# build command
	PSS_COMMAND=(sbatch -J preSS_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1 --mem=8gb "${BASE_PSS_COMMAND[@]}")
	
	# submit
	PSS_DEPEND=`"${PSS_COMMAND[@]}"`
	echo $PSS_DEPEND
	
# ~~~ INVALID OPTIONS
else

	echo ""
	echo "ERROR: Pipeline options of '$PRE_SKULL_STRIPPING_OPT' with SLURM == $slurm are not valid. Exiting"
	exit 1
	echo ""

fi

if [[ -z $PSS_COMMAND ]]
then
	echo "COMMAND USED: NA"
else
	echo "COMMAND USED: ${PSS_COMMAND[@]}"
	sleep $SLEEPTIME
fi

# STEP 2: SKULL STRIPPING #
# ----------------------- #

echo ""
if [[ ! -z $DO_SKULLSTRIP ]]
then
	mkdir -p $SS_OUTPUT_DIR
fi

BASE_MMJLF=(${current_dir}/skullstripping_multimodal_jlf.sh -i $SS_INPUT -x $T1LIST -y $T2LIST -l $LABELLIST -b $BRAIN -m $BRAINMASK)
BASE_DEEPMRSEG=(${current_dir}/skullstripping_deepmrseg.sh -i $SS_INPUT -b $BRAIN -m $BRAINMASK -C)

# ~~~ EXISTING OUTPUT
if [[ -f $BRAIN && $overwrite == 0 ]]
then
	echo ""
	echo "Existing skullstripped output '$BRAIN', not rerunning."
	echo ""
	
	SS_COMMAND=""
	
elif [[ -z $DO_SKULLSTRIP ]]
then
	
	echo ""
	echo "Skullstripping not selected; not running."
	echo ""
	
	SS_COMMAND=""
	
# ~~~ MULTIMODAL JLF WITHOUT SLURM
elif [[ $SKULL_STRIPPING_OPT == 'multimodal_jlf' && $slurm == 0 ]]
then
	
	echo ""
	echo "Running multimodal JLF skullstripping for $baseinput WITHOUT SLURM."
	
	# build command
	SS_COMMAND=("${BASE_MMJLF[@]}")
	
	# run
	"${SS_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ MULTIMODAL JLF WITH SLURM
elif [[ $SKULL_STRIPPING_OPT == 'multimodal_jlf' && $slurm == 1 ]]
then
	
	echo ""
	echo "Running multimodal JLF skullstripping for $baseinput WITH SLURM."

	# set logging directory
	jlflog=${outputdir}/skullstripping/logs/$logname/JLF_${subject}_${visit}
	mkdir -p $jlflog

	# build command
	SS_COMMAND=("${BASE_MMJLF[@]}" -S -L $jlflog)

	# FOR MULTIMODAL JLF, THIS SHOULD NOT BE SBATCHED (IT SUBMITS ITS OWN JOBS)
	# RATHER, PASS A DEPENDENCY TO THE -d ARGUMENT

	if [[ ! -z $PSS_DEPEND ]]
	then
		SS_COMMAND+=(-d $PSS_DEPEND)
	fi

	# run
	"${SS_COMMAND[@]}"

	# get the dependency from the logged text file
	SS_DEPEND=`cat $jlflog/JLF_ID.txt`
	
# ~~~ DEEPMRSEG WITHOUT SLURM
elif [[ $SKULL_STRIPPING_OPT == 'deepmrseg' && $slurm == 0 ]]
then
	
	echo ""
	echo "Running DeepMRSeg skullstripping for $baseinput WITHOUT SLURM."
	
	# build command
	SS_COMMAND=("${BASE_DEEPMRSEG[@]}")
	
	# run
	"${SS_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1
	
# ~~~ DEEPMRSEG WITH SLURM
elif [[ $SKULL_STRIPPING_OPT == 'deepmrseg' && $slurm == 1 ]]
then

	echo ""
	echo "Running DeepMRSEG skullstripping for $baseinput WITH SLURM."

	# make logging dir
	log=${outputdir}/skullstripping/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
	
	# build command, add dependency if needed
	
	# FOR NOW, RUNNING WITHOUT GPU
	# MIGHT WANT TO SET THIS AS A PARAMETER LATER
	
	SS_COMMAND=(sbatch -J DeepMRSeg_${subject}_${visit} --output=$log --time='04:00:00' --parsable  --mem=32gb -N 1 -n 1)
	
	if [[ ! -z $PSS_DEPEND ]]
	then
		SS_COMMAND+=(-d $PSS_DEPEND)
	fi
	
	SS_COMMAND+=("${BASE_DEEPMRSEG[@]}")
	
	# submit
	SS_DEPEND=`"${SS_COMMAND[@]}"`
	echo $SS_DEPEND
	
# ~~~ INVALID OPTIONS
else

	echo ""
	echo "ERROR: Pipeline options of '$SKULL_STRIPPING_OPT' with SLURM == $slurm are not valid. Exiting"
	exit 1
	echo ""

fi

if [[ -z $SS_COMMAND ]]
then
	echo "COMMAND USED: NA"
else
	echo "COMMAND USED: ${SS_COMMAND[@]}"
	sleep $SLEEPTIME
fi

# STEP 3: REGISTRATION        #
# --------------------------- #

echo ""
if [[ ! -z $DO_REGISTRATION ]]
then
	mkdir -p $REG_OUTPUT_DIR
fi

BASE_ANTS=(${current_dir}/brain_registration_ants.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -a $AFFINE -w $WARP -j $JACOBIAN -c $COMBINEDTRANSFORM)
BASE_DRAMMS=(${current_dir}/brain_registration_dramms.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -w $COMBINEDTRANSFORM -j $JACOBIAN)

if [[ $LIGHTMODE == 1 ]]
then
    BASE_ANTS=(${current_dir}/brain_registration_ants.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -c $COMBINEDTRANSFORM)
    BASE_DRAMMS=(${current_dir}/brain_registration_dramms.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -w $COMBINEDTRANSFORM)
fi

# ~~~ EXISTING OUTPUT
if [[ -f $REG_OUTPUT && $overwrite == 0 ]]
then
	echo ""
	echo "Existing registered output '$REG_OUTPUT', not rerunning."
	echo ""
	
	REG_COMMAND=""
	
elif [[ -z $DO_REGISTRATION ]]
then
	
	echo ""
	echo "Registration not selected; not running."
	echo ""
	
	REG_COMMAND=""
	
# ~~~ ANTS REGISTRATION WITHOUT SLURM
elif [[ $REGISTRATION_OPT == 'ants' && $slurm == 0 ]]
then

	echo ""
	echo "Running brain registration with ANTS for $baseinput WITHOUT SLURM."

	REG_COMMAND=("${BASE_ANTS[@]}")
	"${REG_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ ANTS REGISTRATION WITH SLURM
elif [[ $REGISTRATION_OPT == 'ants' && $slurm == 1 ]]
then

	echo ""
	echo "Running brain registration with ANTS for $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/registration/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	REG_COMMAND=(sbatch -J BrainReg_${subject}_${visit} --output=$log --time='04:00:00' --parsable -N 1 -n 1 --mem=32gb)
	if [[ ! -z $SS_DEPEND ]]
	then
		REG_COMMAND+=("--dependency=afterok:$SS_DEPEND")
	fi
	REG_COMMAND=("${REG_COMMAND[@]}" "${BASE_ANTS[@]}")

	# submit, saving dependency
	REG_DEPEND=`"${REG_COMMAND[@]}"`
	echo $REG_DEPEND
	
# ~~~ DRAMMS REGISTRATION WITHOUT SLURM
elif [[ $REGISTRATION_OPT == 'dramms' && $slurm == 0 ]]
then

	echo ""
	echo "Running brain registration with DRAMMS for $baseinput WITHOUT SLURM."

	REG_COMMAND=("${BASE_DRAMMS[@]}")
	"${REG_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1
	
# ~~~ DRAMMS REGISTRATION WITH SLURM
elif [[ $REGISTRATION_OPT == 'dramms' && $slurm == 1 ]]
then

	echo ""
	echo "Running brain registration with DRAMMS for $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/registration/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	REG_COMMAND=(sbatch -J BrainReg_${subject}_${visit} --output=$log --time='12:00:00' --parsable -N 1 -n 1 --mem=32gb)
	if [[ ! -z $SS_DEPEND ]]
	then
		REG_COMMAND+=("--dependency=afterok:$SS_DEPEND")
	fi
	REG_COMMAND=("${REG_COMMAND[@]}" "${BASE_DRAMMS[@]}")

	# submit, saving dependency
	REG_DEPEND=`"${REG_COMMAND[@]}"`
	echo $REG_DEPEND
	
# ~~~ INVALID OPTIONS
else

	echo ""
	echo "ERROR: Pipeline options of '$REGISTRATION_OPT' with SLURM == $slurm are not valid. Exiting"
	exit 1
	echo ""

fi

if [[ -z $REG_COMMAND ]]
then
	echo "COMMAND USED: NA"
else
	echo "COMMAND USED: ${REG_COMMAND[@]}"
	sleep $SLEEPTIME
fi

# STEP 4: SEGMENTATION #
# -------------------- #

echo ""
if [[ ! -z $DO_SEGMENTATION ]]
then
	mkdir -p $SEG_OUTPUT_DIR
fi

BASE_SEG=(${current_dir}/segmentation_fast.sh -i $SEG_INPUT -g $GM_PVE -c $CSF_PVE -w $WM_PVE)

# ~~~ EXISTING OUTPUT
if [[ -f $GM_PVE && $overwrite == 0 ]]
then
	echo ""
	echo "Existing segmentation output '$GM_PVE', not rerunning."
	echo ""
	
	SEG_COMMAND=""
	
elif [[ -z $DO_SEGMENTATION ]]
then
	
	echo ""
	echo "Segmentation not selected; not running."
	echo ""
	
	SEG_COMMAND=""
	
# ~~~ FAST WITHOUT SLURM
elif [[ $SEGMENTATION_OPT == 'fast' && $slurm == 0 ]]
then

	echo ""
	echo "Running tissue segmentation with FAST for $baseinput WITHOUT SLURM."

	SEG_COMMAND=("${BASE_SEG[@]}")
	"${SEG_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ FAST WITH SLURM
elif [[ $SEGMENTATION_OPT == 'fast' && $slurm == 1 ]]
then

	echo ""
	echo "Running tissue segmentation with FAST for $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/segmentation/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	SEG_COMMAND=(sbatch -J SegmentationFAST_${subject}_${visit} --output=$log --time='04:00:00' --parsable -N 1 -n 1 --mem=8gb)
	if [[ ! -z $REG_DEPEND ]]
	then
		SEG_COMMAND+=("--dependency=afterok:$REG_DEPEND")
	fi
	SEG_COMMAND=("${SEG_COMMAND[@]}" "${BASE_SEG[@]}")

	# submit, saving dependency
	SEG_DEPEND=`"${SEG_COMMAND[@]}"`
	echo $SEG_DEPEND
	
# ~~~ INVALID OPTIONS
else

	echo ""
	echo "ERROR: Pipeline options of '$SEGMENTATION_OPT' with SLURM == $slurm are not valid. Exiting"
	exit 1
	echo ""

fi

if [[ -z $SEG_COMMAND ]]
then
	echo "COMMAND USED: NA"
else
	echo "COMMAND USED: ${SEG_COMMAND[@]}"
	sleep $SLEEPTIME
fi

# STEP 5: VBM #
# ----------- #

echo ""
if [[ ! -z $DO_VBM ]]
then
	mkdir -p $VBM_OUTPUT_DIR
fi

BASE_ANTS=(${current_dir}/process_gm_ants.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_GM_OUTPUT -A $VBM_GM_OUTPUT_NOMOD -B $VBM_GM_OUTPUT_NOSMOOTH -j $JACOBIAN)
BASE_DRAMMS=(${current_dir}/process_gm_dramms.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_GM_OUTPUT -A $VBM_GM_OUTPUT_NOMOD -B $VBM_GM_OUTPUT_NOSMOOTH -j $JACOBIAN)

if [[ $LIGHTMODE == 1 ]]
then
    BASE_ANTS=(${current_dir}/process_gm_ants.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_GM_OUTPUT)
    BASE_DRAMMS=(${current_dir}/process_gm_dramms.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_GM_OUTPUT)
fi

# ~~~ EXISTING OUTPUT
if [[ -f $VBM_GM_OUTPUT && $overwrite == 0 ]]
then
	echo ""
	echo "Existing VBM output '$VBM_OUTPUT', not rerunning."
	echo ""
	
	VBM_COMMAND=""
	
elif [[ -z $DO_VBM ]]
then
	
	echo ""
	echo "VBM not selected; not running."
	echo ""
	
	VBM_COMMAND=""
	
# ~~~ ANTS SCRIPT WITHOUT SLURM
elif [[ $VBM_OPT == 'ants' && $slurm == 0 ]]
then

	echo ""
	echo "Running gray matter VBM $baseinput WITHOUT SLURM."

	VBM_COMMAND=("${BASE_ANTS[@]}")
	"${VBM_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ ANTS SCRIPT WITH SLURM
elif [[ $VBM_OPT == 'ants' && $slurm == 1 ]]
then

	echo ""
	echo "Running gray matter VBM $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/vbm/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	VBM_COMMAND=(sbatch -J ProcessGM_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1 --mem=8gb)
	if [[ ! -z $SEG_DEPEND ]]
	then
		VBM_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	VBM_COMMAND=("${VBM_COMMAND[@]}" "${BASE_ANTS[@]}")

	# submit, saving dependency
	VBM_DEPEND=`"${VBM_COMMAND[@]}"`
	echo $VBM_DEPEND
	
# ~~~ DRAMMS SCRIPT WITHOUT SLURM
elif [[ $VBM_OPT == 'dramms' && $slurm == 0 ]]
then

	echo ""
	echo "Running DRAMMS gray matter VBM $baseinput WITHOUT SLURM."

	VBM_COMMAND=("${BASE_DRAMMS[@]}")
	"${VBM_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ DRAMMS SCRIPT WITH SLURM
elif [[ $VBM_OPT == 'dramms' && $slurm == 1 ]]
then

	echo ""
	echo "Running DRAMMS gray matter VBM $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/vbm/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	VBM_COMMAND=(sbatch -J ProcessGM_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1 --mem=8gb)
	if [[ ! -z $SEG_DEPEND ]]
	then
		VBM_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	VBM_COMMAND=("${VBM_COMMAND[@]}" "${BASE_DRAMMS[@]}")

	# submit, saving dependency
	VBM_DEPEND=`"${VBM_COMMAND[@]}"`
	echo $VBM_DEPEND
	
# ~~~ INVALID OPTIONS
else

	echo ""
	echo "ERROR: Pipeline options of '$VBM_OPT' with SLURM == $slurm are not valid. Exiting"
	exit 1
	echo ""

fi

if [[ -z $VBM_COMMAND ]]
then
	echo "COMMAND USED: NA"
else
	echo "COMMAND USED: ${VBM_COMMAND[@]}"
	sleep $SLEEPTIME
fi

# STEP 6: CSF #
# ----------- #

BASE_ANTS=(${current_dir}/process_csf_ants.sh -i $CSF_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $CSF_WARPED -J $CSF_WARPED_MOD -j $JACOBIAN)
BASE_DRAMMS=(${current_dir}/process_csf_dramms.sh -i $CSF_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $CSF_WARPED -J $CSF_WARPED_MOD -j $JACOBIAN)

echo ""
if [[ ! -z $DO_CSF ]]
then
	mkdir -p $CSF_OUTPUT_DIR
fi

# ~~~ EXISTING OUTPUT
if [[ -f $CSF_WARPED && $overwrite == 0 ]]
then
	echo ""
	echo "Existing warped CSF output '$CSF_WARPED', not rerunning."
	echo ""
	
	CSF_COMMAND=""
	
elif [[ -z $DO_CSF ]]
then
	
	echo ""
	echo "CSF warping not selected; not running."
	echo ""
	
	CSF_COMMAND=""
	
# ~~~ ANTS SCRIPT WITHOUT SLURM
elif [[ $CSF_OPT == 'ants' && $slurm == 0 ]]
then

	echo ""
	echo "Running ANTS CSF warp for $baseinput WITHOUT SLURM."

	CSF_COMMAND=("${BASE_ANTS[@]}")
	"${CSF_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ ANTS SCRIPT WITH SLURM
elif [[ $CSF_OPT == 'ants' && $slurm == 1 ]]
then

	echo ""
	echo "Running ANTS CSF warp for $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/csf/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	CSF_COMMAND=(sbatch -J ProcessCSF_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1 --mem=8gb)
	if [[ ! -z $SEG_DEPEND ]]
	then
		CSF_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	CSF_COMMAND=("${CSF_COMMAND[@]}" "${BASE_ANTS[@]}")

	# submit, saving dependency
	CSF_DEPEND=`"${CSF_COMMAND[@]}"`
	echo $CSF_DEPEND
	
# ~~~ DRAMMS SCRIPT WITHOUT SLURM
elif [[ $CSF_OPT == 'dramms' && $slurm == 0 ]]
then

	echo ""
	echo "Running DRAMMS CSF warp for $baseinput WITHOUT SLURM."

	CSF_COMMAND=("${BASE_DRAMMS[@]}")
	"${CSF_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ DRAMMS SCRIPT WITH SLURM
elif [[ $CSF_OPT == 'dramms' && $slurm == 1 ]]
then

	echo ""
	echo "Running DRAMMS CSF warp for $baseinput WITH SLURM."

	# create logging directory
	log=${outputdir}/csf/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	CSF_COMMAND=(sbatch -J ProcessCSF_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1 --mem=8gb)
	if [[ ! -z $SEG_DEPEND ]]
	then
		CSF_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	CSF_COMMAND=("${CSF_COMMAND[@]}" "${BASE_DRAMMS[@]}")

	# submit, saving dependency
	CSF_DEPEND=`"${CSF_COMMAND[@]}"`
	echo $CSF_DEPEND
	
# ~~~ INVALID OPTIONS
else

	echo ""
	echo "ERROR: Pipeline options of '$CSF_OPT' with SLURM == $slurm are not valid. Exiting"
	exit 1
	echo ""

fi

if [[ -z $CSF_COMMAND ]]
then
	echo "COMMAND USED: NA"
else
	echo "COMMAND USED: ${CSF_COMMAND[@]}"
	sleep $SLEEPTIME
fi

