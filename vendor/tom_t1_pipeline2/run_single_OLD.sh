#!/bin/sh

# This script is for running the preprocessing on a single BIDS* subject, and creating BIDS* output.

# * output is not strictly in BIDS format; this may be improved eventually.

##########################################################

##########################################################
# LOCATE MYSELF
##########################################################

current_dir=`dirname $(realpath ${0})`

##########################################################
# PARSE ARGUMENTS
##########################################################

usage() { 	
	echo "Usage:"
	echo "run_single.sh -i <inputdirectory> -o <outputdir> -s <subject> -v <visit> [-c <config>] [-S] [-l logname]"
	echo ""
	echo "Description:"
	echo "    Preprocess a single subject/visit in a BIDS directory.  The subject and visit must be specified with the -s and -v flags."
	echo "    The subject must have a T1 file in their anat folder (files ending *_T1w.nii.gz)."
	echo ""
	echo "Required Arguments:"
	echo "    -i <path>    input BIDS directory"
	echo "    -o <path>    output folder"
	echo "    -s <sub>     the ID of the subject, without the 'sub-' prefix (e.g. 002S0413 for sub-002S0413)"
	echo "    -v <ses>     the visit/session of the subject, without the 'ses-' prefix (e.g. bl for ses-bl)"
	echo ""
	echo "Optional Arguments (Method Selection)"
	echo "    -X <method>  Mehtod for brain eXtraction.  Default is 'deepmrseg', other options are 'multimodal_jlf'."
	echo "    -R <method>  Registration software, currently can be 'ants' (default) or 'dramms'."
	echo ""
	echo "Optional Arguments (Other)"
	echo "    -c <path>    path to config.json file for determining BIDS file names and other paths"
	echo "    -S           use SLURM"
	echo "    -l <name>    A name to use for identifying the job when logging."
	echo "    -p <number>  Do part of of the pipeline.  Number indicates how many steps to do:"
	echo "                 1 = preskullstripping, 2 = 1 + skullstripping, 3 = 1 + 2 + registration,"
	echo "                 4 = 1-3 + segmentation, 5 = 1-4 + GM VBM, 6 = 1-5 + CSF Warping"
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

# other args
slurm=0
logname=run_$(date +%m%d%y_%H%M%S)
stopnumber=6

# ~~~~

while getopts hi:o:s:v:c:Sl:p:X:R: arg
do
	case $arg in
	h)	usage
		exit 0;;
	i)	inputdir=${OPTARG};;
	o)	outputdir=${OPTARG};;
	s)  subject=${OPTARG};;
	v)	visit=${OPTARG};;
	c)	config=${OPTARG};;
	l)  logname=${OPTARG};;
	S)  slurm=1;;
	p)  stopnumber=${OPTARG};;
	X)  SKULL_STRIPPING_OPT=${OPTARG};;
	R)  REGISTRATION_SOFTWARE=${OPTARG};;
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

if [[ -z $inputdir || -z $outputdir || -z $subject || -z $visit ]]
then
	echo ""
	echo 'ERROR: One of the required arguments (-i, -o, -s, -v) is missing. Exiting.'
	echo ""
	usage
	exit 1
else
	echo  "- All required arguments passed; continuing."
fi

if [[ ! -d $inputdir ]]
then
	echo ""
	echo "ERROR: Cannot find input directory at $inputdir; exiting."
	echo ""
	exit 1
else
	echo  "- Found input directory."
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

echo  "- Setting subject='$subject', visit='$visit'"
subject=`get_bidssubject $subject`
visit=`get_bidsvisit $visit`
sub_vis_folder=$inputdir/$subject/$visit

if [[ ! -d $sub_vis_folder ]]
then
	echo ""
	echo "ERROR: Cannot find subject '$subject' with visit '$visit' in '$inputdir'; exiting."
	echo ""
	exit 1
else
	echo  "- Located BIDS directory for subject visit: '$sub_vis_folder'"
fi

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

if [[ -z $(command -v dramms) ]]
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

PSS_INPUT_PAT=`jq -r '.names.preskullstripping.input // null' $CONFIG`
PSS_INPUT=`find_input_file -p "$PSS_INPUT_PAT" -f $sub_vis_folder/anat`
[[ $? -ne 0 ]] && exit 1 # check exit status

PSS_OUTPUT_DIR=$outputdir/preskullstripping/$subject/$visit/anat

PSS_OUTPUT_PAT=`jq -r ".names.preskullstripping.output" $CONFIG`
PSS_OUTPUT=${PSS_OUTPUT_DIR}/`get_bids_output -i $PSS_INPUT -p $PSS_OUTPUT_PAT`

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

VBM_SMOOTHING='6'

# WARP CSF
# ~~~~~~~~

CSF_INPUT=${CSF_PVE}

CSF_OUTPUT_DIR=$outputdir/csf/$subject/$visit/anat

CSF_WARPED_PAT=`jq -r ".names.segmentation.pve_csf_std" $CONFIG`
CSF_WARPED=${CSF_OUTPUT_DIR}/`get_bids_output -i $CSF_INPUT -p $CSF_WARPED_PAT`

CSF_WARPED_MOD_PAT=`jq -r ".names.segmentation.pve_csf_std_mod" $CONFIG`
CSF_WARPED_MOD=${CSF_OUTPUT_DIR}/`get_bids_output -i $CSF_INPUT -p $CSF_WARPED_MOD_PAT`

##########################################################
# MAIN
##########################################################

# STEP 1: PRE-SKULL STRIPPING #
# --------------------------- #

echo ""
mkdir -p $PSS_OUTPUT_DIR

# ~~~ EXISTING OUTPUT
if [[ -f $PSS_OUTPUT ]]
then
	echo ""
	echo "Existing pre-skullstripped output '$PSS_OUTPUT', not rerunning."
	echo ""
	
	PSS_COMMAND=""

# ~~~ PRESKULL STRIPPING WITHOUT SLURM
elif [[ $PRE_SKULL_STRIPPING_OPT == 'preskullstripping' && $slurm == 0 ]]
then

	echo ""
	echo "Running pre-skullstripping for $subject, $visit WITHOUT SLURM."
	
	# build command
	PSS_COMMAND=(${current_dir}/preskullstripping.sh -i $PSS_INPUT -o $PSS_OUTPUT)
	
	# run
	"${PSS_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1


# ~~~ PRESKULL STRIPPING WITH SLURM
elif [[ $PRE_SKULL_STRIPPING_OPT == 'preskullstripping' && $slurm == 1 ]]
then
	
	echo ""
	echo "Running pre-skullstripping for $subject, $visit WITH SLURM."
	
	# make logging dir
	log=${outputdir}/preskullstripping/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
	
	# build command
	PSS_COMMAND=(sbatch -J preSS_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1 ${current_dir}/preskullstripping.sh -i $PSS_INPUT -o $PSS_OUTPUT)
	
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
	sleep 1
fi

if [[ $stopnumber == '1' ]]
then
	exit
fi

# STEP 2: SKULL STRIPPING #
# ----------------------- #

echo ""
mkdir -p $SS_OUTPUT_DIR

# ~~~ EXISTING OUTPUT
if [[ -f $BRAIN ]]
then
	echo ""
	echo "Existing skullstripped output '$BRAIN', not rerunning."
	echo ""
	
	SS_COMMAND=""
	
# ~~~ MULTIMODAL JLF WITHOUT SLURM
elif [[ $SKULL_STRIPPING_OPT == 'multimodal_jlf' && $slurm == 0 ]]
then
	
	echo ""
	echo "Running multimodal JLF skullstripping for $subject, $visit WITHOUT SLURM."
	
	# build command
	SS_COMMAND=(${current_dir}/skullstripping_multimodal_jlf.sh -i $SS_INPUT -x $T1LIST -y $T2LIST -l $LABELLIST -b $BRAIN -m $BRAINMASK)
	
	# run
	"${SS_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ MULTIMODAL JLF WITH SLURM
elif [[ $SKULL_STRIPPING_OPT == 'multimodal_jlf' && $slurm == 1 ]]
then
	
	echo ""
	echo "Running multimodal JLF skullstripping for $subject, $visit WITH SLURM."

	# set logging directory
	jlflog=${outputdir}/skullstripping/logs/$logname/JLF_${subject}_${visit}
	mkdir -p $jlflog

	# build command
	SS_COMMAND=(${current_dir}/skullstripping_multimodal_jlf.sh -i $SS_INPUT -x $T1LIST -y $T2LIST -l $LABELLIST -b $BRAIN -m $BRAINMASK -S -L $jlflog)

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
	echo "Running DeepMRSeg skullstripping for $subject, $visit WITHOUT SLURM."
	
	# build command
	SS_COMMAND=(${current_dir}/skullstripping_deepmrseg.sh -i $SS_INPUT -b $BRAIN -m $BRAINMASK -C)
	
	# run
	"${SS_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1
	
# ~~~ DEEPMRSEG WITH SLURM
elif [[ $SKULL_STRIPPING_OPT == 'deepmrseg' && $slurm == 1 ]]
then

	echo ""
	echo "Running DeepMRSEG skullstripping for $subject, $visit WITH SLURM."

	# make logging dir
	log=${outputdir}/skullstripping/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
	
	# build command, add dependency if needed
	
	# FOR NOW, RUNNING WITHOUT GPU
	# MIGHT WANT TO SET THIS AS A PARAMETER LATER
	
	SS_COMMAND=(sbatch -J DeepMRSeg_${subject}_${visit} --output=$log --time='04:00:00' --parsable  --mem=32gb -N 1 -n 4)
	
	if [[ ! -z $PSS_DEPEND ]]
	then
		SS_COMMAND+=(-d $PSS_DEPEND)
	fi
	
	SS_COMMAND+=(${current_dir}/skullstripping_deepmrseg.sh -i $SS_INPUT -b $BRAIN -m $BRAINMASK -C)
	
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
	sleep 1
fi

if [[ $stopnumber == '2' ]]
then
	exit
fi

# STEP 3: REGISTRATION        #
# --------------------------- #

echo ""
mkdir -p $REG_OUTPUT_DIR

# ~~~ EXISTING OUTPUT
if [[ -f $REG_OUTPUT ]]
then
	echo ""
	echo "Existing registered output '$REG_OUTPUT', not rerunning."
	echo ""
	
	REG_COMMAND=""
	
# ~~~ ANTS REGISTRATION WITHOUT SLURM
elif [[ $REGISTRATION_OPT == 'ants' && $slurm == 0 ]]
then

	echo ""
	echo "Running brain registration with ANTS for $subject, $visit WITHOUT SLURM."

	REG_COMMAND=(${current_dir}/brain_registration_ants.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -a $AFFINE -w $WARP -j $JACOBIAN -c $COMBINEDTRANSFORM)
	"${REG_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ ANTS REGISTRATION WITH SLURM
elif [[ $REGISTRATION_OPT == 'ants' && $slurm == 1 ]]
then

	echo ""
	echo "Running brain registration with ANTS for $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/registration/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	REG_COMMAND=(sbatch -J BrainReg_${subject}_${visit} --output=$log --time='04:00:00' --parsable -N 1 -n 1)
	if [[ ! -z $SS_DEPEND ]]
	then
		REG_COMMAND+=("--dependency=afterok:$SS_DEPEND")
	fi
	REG_COMMAND=("${REG_COMMAND[@]}" ${current_dir}/brain_registration_ants.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -a $AFFINE -w $WARP -j $JACOBIAN -c $COMBINEDTRANSFORM)

	# submit, saving dependency
	REG_DEPEND=`"${REG_COMMAND[@]}"`
	echo $REG_DEPEND
	
# ~~~ DRAMMS REGISTRATION WITHOUT SLURM
elif [[ $REGISTRATION_OPT == 'dramms' && $slurm == 0 ]]
then

	echo ""
	echo "Running brain registration with DRAMMS for $subject, $visit WITHOUT SLURM."

	REG_COMMAND=(${current_dir}/brain_registration_dramms.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -w $COMBINEDTRANSFORM -j $JACOBIAN)
	"${REG_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1
	
# ~~~ DRAMMS REGISTRATION WITH SLURM
elif [[ $REGISTRATION_OPT == 'dramms' && $slurm == 1 ]]
then

	echo ""
	echo "Running brain registration with DRAMMS for $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/registration/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	REG_COMMAND=(sbatch -J BrainReg_${subject}_${visit} --output=$log --time='12:00:00' --parsable -N 1 -n 1 --mem=32gb)
	if [[ ! -z $SS_DEPEND ]]
	then
		REG_COMMAND+=("--dependency=afterok:$SS_DEPEND")
	fi
	REG_COMMAND=("${REG_COMMAND[@]}" ${current_dir}/brain_registration_dramms.sh -i $REG_INPUT -r $MNI_BRAIN -o $REG_OUTPUT -w $COMBINEDTRANSFORM -j $JACOBIAN)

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
	sleep 1
fi

if [[ $stopnumber == '3' ]]
then
	exit
fi

# STEP 4: SEGMENTATION #
# -------------------- #

echo ""
mkdir -p $SEG_OUTPUT_DIR

# ~~~ EXISTING OUTPUT
if [[ -f $GM_PVE ]]
then
	echo ""
	echo "Existing segmentation output '$GM_PVE', not rerunning."
	echo ""
	
	SEG_COMMAND=""
	
# ~~~ FAST WITHOUT SLURM
elif [[ $SEGMENTATION_OPT == 'fast' && $slurm == 0 ]]
then

	echo ""
	echo "Running tissue segmentation with FAST for $subject, $visit WITHOUT SLURM."

	SEG_COMMAND=(${current_dir}/segmentation_fast.sh -i $SEG_INPUT -g $GM_PVE -c $CSF_PVE -w $WM_PVE)
	"${SEG_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ FAST WITH SLURM
elif [[ $SEGMENTATION_OPT == 'fast' && $slurm == 1 ]]
then

	echo ""
	echo "Running tissue segmentation with FAST for $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/segmentation/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	SEG_COMMAND=(sbatch -J SegmentationFAST_${subject}_${visit} --output=$log --time='04:00:00' --parsable -N 1 -n 1)
	if [[ ! -z $REG_DEPEND ]]
	then
		SEG_COMMAND+=("--dependency=afterok:$REG_DEPEND")
	fi
	SEG_COMMAND=("${SEG_COMMAND[@]}" ${current_dir}/segmentation_fast.sh -i $SEG_INPUT -g $GM_PVE -c $CSF_PVE -w $WM_PVE)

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
	sleep 1
fi

if [[ $stopnumber == '4' ]]
then
	exit
fi

# STEP 5: VBM #
# ----------- #

echo ""
mkdir -p $VBM_OUTPUT_DIR

# ~~~ EXISTING OUTPUT
if [[ -f $VBM_GM_OUTPUT ]]
then
	echo ""
	echo "Existing VBM output '$VBM_OUTPUT', not rerunning."
	echo ""
	
	VBM_COMMAND=""
	
# ~~~ ANTS SCRIPT WITHOUT SLURM
elif [[ $VBM_OPT == 'ants' && $slurm == 0 ]]
then

	echo ""
	echo "Running gray matter VBM $subject, $visit WITHOUT SLURM."

	VBM_COMMAND=(${current_dir}/process_gm_ants.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_OUTPUT -A $VBM_GM_OUTPUT_NOMOD -B $VBM_OUTPUT_NOSMOOTH)
	"${VBM_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ ANTS SCRIPT WITH SLURM
elif [[ $VBM_OPT == 'ants' && $slurm == 1 ]]
then

	echo ""
	echo "Running gray matter VBM $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/vbm/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	VBM_COMMAND=(sbatch -J ProcessGM_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1)
	if [[ ! -z $SEG_DEPEND ]]
	then
		VBM_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	VBM_COMMAND=("${VBM_COMMAND[@]}" ${current_dir}/process_gm_ants.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_GM_OUTPUT -A $VBM_GM_OUTPUT_NOMOD -B $VBM_GM_OUTPUT_NOSMOOTH)

	# submit, saving dependency
	VBM_DEPEND=`"${VBM_COMMAND[@]}"`
	echo $VBM_DEPEND
	
# ~~~ DRAMMS SCRIPT WITHOUT SLURM
elif [[ $VBM_OPT == 'dramms' && $slurm == 0 ]]
then

	echo ""
	echo "Running DRAMMS gray matter VBM $subject, $visit WITHOUT SLURM."

	VBM_COMMAND=(${current_dir}/process_gm_dramms.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_OUTPUT -A $VBM_GM_OUTPUT_NOMOD -B $VBM_OUTPUT_NOSMOOTH)
	"${VBM_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ DRAMMS SCRIPT WITH SLURM
elif [[ $VBM_OPT == 'dramms' && $slurm == 1 ]]
then

	echo ""
	echo "Running DRAMMS gray matter VBM $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/vbm/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	VBM_COMMAND=(sbatch -J ProcessGM_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1)
	if [[ ! -z $SEG_DEPEND ]]
	then
		VBM_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	VBM_COMMAND=("${VBM_COMMAND[@]}" ${current_dir}/process_gm_dramms.sh -i $VBM_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $VBM_GM_OUTPUT -A $VBM_GM_OUTPUT_NOMOD -B $VBM_GM_OUTPUT_NOSMOOTH)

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
	sleep 1
fi


if [[ $stopnumber == '5' ]]
then
	exit
fi

# STEP 6: CSF #
# ----------- #

echo ""
mkdir -p $CSF_OUTPUT_DIR

# ~~~ EXISTING OUTPUT
if [[ -f $CSF_WARPED ]]
then
	echo ""
	echo "Existing warped CSF output '$CSF_WARPED', not rerunning."
	echo ""
	
	CSF_COMMAND=""
	
# ~~~ ANTS SCRIPT WITHOUT SLURM
elif [[ $CSF_OPT == 'ants' && $slurm == 0 ]]
then

	echo ""
	echo "Running ANTS CSF warp for $subject, $visit WITHOUT SLURM."

	CSF_COMMAND=(${current_dir}/process_csf_ants.sh -i $CSF_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $CSF_WARPED -J $CSF_WARPED_MOD)
	"${CSF_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ ANTS SCRIPT WITH SLURM
elif [[ $CSF_OPT == 'ants' && $slurm == 1 ]]
then

	echo ""
	echo "Running ANTS CSF warp for $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/csf/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	CSF_COMMAND=(sbatch -J ProcessCSF_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1)
	if [[ ! -z $SEG_DEPEND ]]
	then
		CSF_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	CSF_COMMAND=("${CSF_COMMAND[@]}" ${current_dir}/process_csf_ants.sh -i $CSF_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $CSF_WARPED -J $CSF_WARPED_MOD)

	# submit, saving dependency
	CSF_DEPEND=`"${CSF_COMMAND[@]}"`
	echo $CSF_DEPEND
	
# ~~~ DRAMMS SCRIPT WITHOUT SLURM
elif [[ $VBM_OPT == 'dramms' && $slurm == 0 ]]
then

	echo ""
	echo "Running DRAMMS CSF warp for $subject, $visit WITHOUT SLURM."

	CSF_COMMAND=(${current_dir}/process_csf_dramms.sh -i $CSF_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $CSF_WARPED -J $CSF_WARPED_MOD)
	"${CSF_COMMAND[@]}"
	[[ $? -ne 0 ]] && exit 1

# ~~~ DRAMMS SCRIPT WITH SLURM
elif [[ $VBM_OPT == 'dramms' && $slurm == 1 ]]
then

	echo ""
	echo "Running DRAMMS CSF warp for $subject, $visit WITH SLURM."

	# create logging directory
	log=${outputdir}/csf/logs/$logname/${subject}_${visit}.slurm
	mkdir -p `dirname $log`
		
	# build command, adding dependency if needed
	CSF_COMMAND=(sbatch -J ProcessCSF_${subject}_${visit} --output=$log --time='01:00:00' --parsable -N 1 -n 1)
	if [[ ! -z $SEG_DEPEND ]]
	then
		CSF_COMMAND+=("--dependency=afterok:$SEG_DEPEND")
	fi
	CSF_COMMAND=("${CSF_COMMAND[@]}" ${current_dir}/process_csf_dramms.sh -i $CSF_INPUT -r $VBM_REFERENCE -w $VBM_WARP -o $CSF_WARPED -J $CSF_WARPED_MOD)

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
	sleep 1
fi

