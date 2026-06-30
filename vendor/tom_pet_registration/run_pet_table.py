#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Created on Tue Mar 15 16:26:29 2022

@author: earnestt1234
"""

# ---- Imports

import argparse
import datetime
import os
from pathlib import Path
import subprocess
import time

import pandas as pd

# ---- Main

PET_NORMALIZE_COL = "REFERENCE"
NORMALIZE_OPTS = [None, 'column_pre', 'column_post', 'suit_inferior']

def parse():

    parser = argparse.ArgumentParser(formatter_class=argparse.RawTextHelpFormatter)

    parser.add_argument("-i", "--input", help="Input table, created by create_pet_table.py.", required=True)
    parser.add_argument("-o", "--output", help="Output folder to place outputs.", required=True)
    parser.add_argument("-S", "--slurm", help="Use (WUSTL CHPC) SLURM", action='store_true')
    parser.add_argument("-w", "--wait", help="Time to sleep after sbatch calls (default: 0.2)",
                        type=float, default=0.2)
    parser.add_argument('-O', '--overwrite', help='Overwrite existing outputs; skips if existing', action='store_true')
    parser.add_argument('--test', help='Do all but run the actual commands (for debugging purposes)', action='store_true')
    parser.add_argument('--keep-intermediate', help='Keep file produced by pet_preprocessing.sh', action='store_true')

    # arguments for pet_preprocessing.sh
    parser.add_argument('-Z', '--zero-negatives', help='Remove negative values from input images', action='store_true')
    parser.add_argument('-C', '--coregister', help='Use MCFLIRT to coregister frames.', action='store_true')
    parser.add_argument('-A', '--average', help='Average across frames to create a single volume.', action='store_true')
    parser.add_argument('-s', '--smooth-to', help='Smooth image to a given resolution in mm FWHM.  See "smooth_to_fwhm_3d.py".')
    parser.add_argument('-E', '--environment', help='Name of a conda environment to activate when smoothing (with nibabel & nilearn).')

    # arguments for pet_registration.sh
    h = (
        "Normalize the PET images with a given method.  Allows various ways"
        "\nfor converting input images to SUVR.  Current options are:"
        "\n - 'column_pre':    Looks for a column called '{PET_NORMALIZE_COL}' and uses"
        "\n                    this value to normalize each image BEFORE registration."
        "\n                    See (-n) option for pet_registration.sh."
        "\n - 'column_post':   Looks for a column called '{PET_NORMALIZE_COL}' and uses"
        "\n                    this value to normalize each image AFTER registration."
        "\n                    See (-N) option for pet_registration.sh."
        "\n - 'suit_inferior': After registration, use the SUIT inferior cerebellum mask"
        "\n                    (see masks/suit_inferior.nii.gz) to compute an average value"
        "\n                    (AFTER registration) to normalize the image.  This is aiming"
        "\n                    to mimic the ADNI processing protocol for tau."
    )
    parser.add_argument('--normalize', help=h)

    return parser.parse_args()

def main():

    # set variables
    CURRENTDIR = os.path.abspath(os.path.dirname(__file__))
    PET_PRE_SCRIPT = os.path.join(CURRENTDIR, 'pet_preprocessing.sh')
    PET_REG_SCRIPT = os.path.join(CURRENTDIR, 'pet_registration.sh')

    # parse arguments
    args = parse()

    PET_TABLE = args.input
    OUTPUT_DIRECTORY = os.path.abspath(args.output)
    SLURM = args.slurm
    WAITTIME = args.wait
    OVERWRITE = args.overwrite
    ZERO_NEGATIVES = args.zero_negatives
    COREGISTER = args.coregister
    AVERAGE = args.average
    SMOOTH = args.smooth_to
    NORMALIZE = args.normalize
    ENVIRONMENT = args.environment
    TEST = args.test
    KEEP = args.keep_intermediate

    # check arguments
    if NORMALIZE not in NORMALIZE_OPTS:
        raise ValueError(f"Normalization method '{NORMALIZE}' not recongized, must be one of {NORMALIZE_OPTS}.")

    # print status
    print()
    print("Running PET Registration Pipeline")
    print("---------------------------------")

    print()
    print(f'Input table: {PET_TABLE}')
    print(f"Output Folder: {OUTPUT_DIRECTORY}")
    print(f"Use SLURM: {SLURM}")
    print(f"Overwrite existing: {OVERWRITE}")

    print("Processing options")
    print(f"Zero negatives: {ZERO_NEGATIVES}")
    print(f"Coregistration: {COREGISTER}")
    print(f"Averaging: {AVERAGE}")
    print(f"Smoothing (target resolution in mm FWHM): {SMOOTH}")
    print(f"Environment for smoothing: {ENVIRONMENT}")
    print(f"Normaliztion method: {NORMALIZE}")

    # read input
    df = pd.read_csv(PET_TABLE)
    T1_FIELD = 'T1'
    BRAIN_FIELD = "Brain"
    BRAINMASK_FIELD = "BrainMask"
    WARP_FIELD = "Warp"

    # create logging directories
    date = datetime.datetime.now().strftime('%Y%m%d-%H%M%S')
    LOGPATH = os.path.join(OUTPUT_DIRECTORY, 'logs', f'run_{date}')
    Path(LOGPATH).mkdir(parents=True, exist_ok=True)

    # main loop
    for i, row in df.iterrows():

        print()

        subject = row["Subject"]
        session_short = row["SessionPETShort"]
        session_long =  row["SessionPETLong"]
        pet = row['PathPET']
        this_output = os.path.join(OUTPUT_DIRECTORY, subject, session_short)
        if os.path.exists(this_output) and not OVERWRITE:
            print()
            print(f"Skipping {subject}, {session_long} (existing output folder found)")
            continue

        print()
        print('* * * * * * * * * *')
        print()
        print("- - -")
        print(f"Subject: {subject}")
        print(f"Session (Timestamp): {session_long}")
        print(f"Session (Date): {session_short}")
        print(f"Output: {this_output}")
        print("- - -")

        t1 = row[T1_FIELD]
        brain = row[BRAIN_FIELD]
        brainmask = row[BRAINMASK_FIELD]
        warp = row[WARP_FIELD]

        if any(pd.isna([t1, brain, brainmask, warp])):
            print("Skipping; missing at least one required file for PET preprocessing.")
            print()
            print('* * * * * * * * * *')
            continue

        # build preprocessing call
        PREFIX='PetReg'
        PREPROC_OUTPUT = os.path.join(this_output, f"{PREFIX}_Preprocessed.nii.gz")

        call_preproc = [
            PET_PRE_SCRIPT,
            '-i', pet,
            '-o', PREPROC_OUTPUT,
        ]

        if ZERO_NEGATIVES:
            call_preproc += ['-Z']

        if COREGISTER:
            call_preproc += ['-C']

        if AVERAGE:
            call_preproc += ['-A']

        if SMOOTH is not None:
            smooth_script = os.path.join(CURRENTDIR, 'smooth_to_fwhm_3d.py')
            call_preproc += ['-S', SMOOTH]
            call_preproc += ['-s', smooth_script]

        if ENVIRONMENT is not None:
            call_preproc += ['-E', ENVIRONMENT]

        if SLURM:
            call_preproc += ['-L']

        # build registration_call
        call_reg = [
            PET_REG_SCRIPT,
            '-i', PREPROC_OUTPUT,
            '-t', t1,
            '-m', brainmask,
            '-b', brain,
            '-w', warp,
            '-o', this_output,
            '-A', 'fsl',
            '-B',
            '-f', pet,
            '-P', PREFIX
            ]

        if SLURM:
            call_reg += ['-L']

        if NORMALIZE in ['column_pre', 'column_post']:
            flag = '-n' if NORMALIZE == 'column_pre' else '-N'
            try:
                normalizer = str(row[PET_NORMALIZE_COL])
                call_reg += [flag, normalizer]
            except KeyError:
                raise KeyError(f"Column normalization passed, but no column {PET_NORMALIZE_COL} found")
        elif NORMALIZE == 'suit_inferior':
            thisdir = os.path.abspath(os.path.dirname(__file__))
            path = os.path.join(thisdir, 'masks', 'suit_inferior.nii.gz')
            call_reg += ['-K', path]

        # save as batch scripts
        scriptfile = os.path.join(LOGPATH, f'{subject}_{session_long}_script.txt')
        logfile = os.path.join(LOGPATH, f'{subject}_{session_long}.log')
        command_preproc = ' '.join(call_preproc)
        command_reg = ' '.join(call_reg) 

        with open(scriptfile, 'w') as f:
            f.write('#!/bin/bash\n')
            f.write('\n')
            f.write('# create output directory\n')
            f.write(f'mkdir -p {this_output}\n')
            f.write('\n')
            f.write('# call to preprocessing\n')
            f.write(f"{command_preproc}\n")
            f.write('\n')
            f.write('# call to registration\n')
            f.write(f"{command_reg}\n")
            if not KEEP:
                f.write('\n')
                f.write('# remove intermediate file produced by pet_preprocessing.sh\n')
                f.write(f"rm {PREPROC_OUTPUT}\n")

        # report
        print()
        print(f"Running the following commands, saved at '{scriptfile}':")
        print()
        print("... BEGIN PRINT ...")
        with open(scriptfile, 'r') as f:
            s = f.read()
        print(s)
        print('...  END PRINT  ...')

        # run
        main_call = [scriptfile]
        if SLURM:
            hdr  = ['sbatch',
                    '-J', f'PetReg_{subject}_{session_long}',
                    '-o', logfile,
                    '-N', '1',
                    '-n', '1',
                    '--time=04:00:00']
            main_call = hdr + main_call

        print()
        print("Beginning run:")
        print('    ', ' '.join(main_call))


        if not TEST:
            print()
            print("--- BEGIN PET PIPELINE ---")
            subprocess.call(main_call)
            print("---  END PET PIPELINE  ---")
        else:
            print()
            print("(SKIPPING CALL - TEST MODE!)")

        if SLURM:
            time.sleep(WAITTIME)

        print()
        print('* * * * * * * * * *')


if __name__ == '__main__':
    main()
