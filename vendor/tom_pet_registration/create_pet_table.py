#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Created on Tue Mar 15 16:26:29 2022

@author: earnestt1234
"""

# ---- Imports

import argparse
import os
import re

import pandas as pd

# ---- Helpers

def find(directory, pattern):

    results = []
    for root, _, files in os.walk(directory):
        for file in files:
            if re.match(pattern, file):
                results.append(os.path.join(root, file))

    return results

def get_bids_entities(file, final_entity='TAIL', remove_ext_pattern='(.nii.gz)|(.nii)$'):
    stem = os.path.basename(file)
    stem = re.sub(remove_ext_pattern, '', stem)
    pairs = stem.split('_')
    entities = {}
    for p in pairs:
        if '-' in p:
            i = p.index('-')
            entities[p[:i]] = p[i+1:]
        else:
            entities[final_entity] = p

    return entities

def get_date_from_img(path):
    base = os.path.basename(path)
    match = re.search("ses-[a-z0-9A-Z]+", base)
    if match:
        session = match.group()
        datestr = session.lstrip('ses-')
        return pd.to_datetime(datestr)
    else:
        return None


def list_pet_images(directory, pattern='.*_pet.nii.gz', verbose=True):

    vprint = print if verbose else lambda *args, **kwargs : None

    vprint()
    vprint(f"Searching directory '{directory}' for images matching pattern '{pattern}'.")
    results = find(directory, pattern)
    vprint(f"Number of images found: {len(results)}")

    return find(directory, pattern)


def create_pet_registration_files_df(ttp2_path, dropna=True, verbose=True):

    vprint = print if verbose else lambda *args, **kwargs : None
    pjoin = os.path.join

    T1_PAT = '.*_desc-preskullstrip_T1w.nii.gz'
    BRAIN_MASK_PAT = '.*_desc-brain_mask.nii.gz'
    BRAIN_PAT = '.*_desc-brain_T1w.nii.gz'
    WARP_PAT = ".*_desc-combinedtransform_warpfield.nii.gz"

    TTP2_PRESKULLSTRIPPING = pjoin(ttp2_path, 'preskullstripping')
    TTP2_SKULLSTRIPPING = pjoin(ttp2_path, 'skullstripping')
    TTP2_REGISTRATION = pjoin(ttp2_path, 'registration')

    vprint()
    vprint("Beginning construction of table with file paths for PET registration.")

    vprint()
    vprint(f"Main search directory (Tom's T1 pipeline output): {ttp2_path}")
    vprint(f"Search pattern for T1: {T1_PAT}")
    vprint(f"Search pattern for skullstripped image: {BRAIN_PAT}")
    vprint(f"Search pattern for brain mask: {BRAIN_MASK_PAT}")
    vprint(f"Search pattern for deformation field: {WARP_PAT}")

    rows = []

    vprint()
    vprint("Running search for T1...")
    t1_files = find(TTP2_PRESKULLSTRIPPING, T1_PAT)
    vprint(f'Done. Found {len(t1_files)} images.')

    vprint("Running search for skullstripped images...")
    brain_files = find(TTP2_SKULLSTRIPPING, BRAIN_PAT)
    vprint(f'Done. Found {len(brain_files)} images.')

    vprint("Running search for brain mask images...")
    mask_files = find(TTP2_SKULLSTRIPPING, BRAIN_MASK_PAT)
    vprint(f'Done. Found {len(mask_files)} images.')

    vprint("Running search for warpfields...")
    warp_files = find(TTP2_REGISTRATION, WARP_PAT)
    vprint(f'Done. Found {len(warp_files)} images.')

    # Create a union set of the BIDS entities for the preskullstrip files
    # A few a explicitly omitted for linking files:
    #     - desc, as this is written by the preskullstripping script
    #       and should be 'decs-preskullstrip' for all files
    #     - space, as this changes after the warp
    #     - orient, this assumed to be the same for all files
    #     - TAIL is a product of get_entities_bids()
    omit_entities = ['desc', 'space', 'TAIL']

    vprint("Determining BIDS entities for identifying T1 scans...")
    t1_entities = set()
    for img in t1_files:
        entities = list(get_bids_entities(img).keys())
        filtered = [e for e in entities if e not in omit_entities]
        t1_entities.update(filtered)
    vprint(f"Done.  Using the following entities for T1 linking: {t1_entities}")

    if 'ses' not in t1_entities:
        print()
        print("WARNING: No 'ses' entity identified in the T1 input files. ")
        print("This script is built around the convention in the Sotiras ")
        print("lab, where the session tag includes the timestamp of the ")
        print("scan.  Continuing with script, but prepare for failures or ")
        print("unexpected results.")

    def _build_df_rowlist(imglist, imgtype, rowlist, entities=['sub', 'ses']):

        for img in imglist:

            row = {}

            baseimg = os.path.basename(img)
            entities_dict = {e: re.search(f"{e}-[a-z0-9A-Z]+", baseimg).group() for e in entities}

            if 'sub' in entities_dict:
                row['SubjectMRI'] = entities_dict['sub']
            if 'ses' in entities_dict:
                row['SessionMRI'] = entities_dict['ses']
            for k, v in entities_dict.items():
                if k not in ['sub', 'ses']:
                    row[k.capitalize() + 'MRI'] = v
            row['Path'] = img
            row['Type'] = imgtype

            rowlist.append(row)

        return rowlist


    vprint()
    vprint("Adding images to output table.")

    rows = []
    _build_df_rowlist(t1_files, 'T1', rows, entities=t1_entities)
    _build_df_rowlist(brain_files, 'Brain', rows, entities=t1_entities)
    _build_df_rowlist(mask_files, 'BrainMask', rows, entities=t1_entities)
    _build_df_rowlist(warp_files, 'Warp', rows, entities=t1_entities)

    tbl = pd.DataFrame(rows)
    indexer = list(tbl.columns[~tbl.columns.isin(['Path','Type'])])

    if tbl.empty:
        print("")
        print("WARNING: No images found for registration file table!")
        return tbl

    tbl = tbl.pivot_table(index=indexer, columns='Type', values='Path', aggfunc='first').reset_index()
    # tbl.to_csv("test.csv")

    # add session long and short
    tbl.insert(1, 'SessionMRILong', tbl["SessionMRI"])
    tbl.insert(1, 'SessionMRIShort', tbl['SessionMRI'].str[:12])
    tbl = tbl.drop("SessionMRI", axis=1)

    vprint(f"Found {len(tbl)} T1 derivative sets.")

    if dropna:
        vprint("Removing sets with incomplete regiistration files.")
        tbl = tbl.dropna(subset=['T1', 'Brain', 'BrainMask', 'Warp'])
        vprint(f"Table size after removal: {len(tbl)}")

    return tbl


def find_pet_registration_files(pet_path, reg_file_df, verbose=True):

    vprint = print if verbose else lambda *args, **kwargs : None

    basename = os.path.basename(pet_path)
    subject = re.search("sub-[a-z0-9A-Z]+", basename).group()
    session_long = re.search("ses-[a-z0-9A-Z]+", basename).group()
    session_short = re.search("ses-[a-z0-9A-Z]{8}", basename).group()
    pet_date = get_date_from_img(pet_path)

    vprint()
    vprint("Searching for PET registration requirements.")
    vprint(f"PET image: {pet_path}")

    df = reg_file_df.copy()
    df = df.dropna(subset=['T1', 'Brain', 'BrainMask', 'Warp'])
    df['DatePET'] = pet_date
    df['DateMRI'] = pd.to_datetime(df['SessionMRILong'].str.lstrip('ses-'))
    df['DateDiff'] = (df['DateMRI'] - pet_date).abs()

    d = {'Subject': subject, 'SessionPETShort': session_short,
         'SessionPETLong': session_long, 'PathPET': pet_path}

    subject_files = df.loc[df['SubjectMRI'] == subject].copy()

    vprint(f"Found {len(subject_files)} usable T1 derivate sets.")


    if not subject_files.empty:

        vprint("Selecting the one closest in date.")

        # NOTE: Also adding a step here to prefer accelerated scans
        # this could be refined in a future version; it's pretty hard coded
        if 'AcqMRI' in subject_files.columns:
            subject_files['NotAccel'] = subject_files['AcqMRI'].str.contains("noaccel").copy()
            subject_files = subject_files.sort_values(['DateDiff', "NotAccel"])
            subject_files = subject_files.drop("NotAccel", axis=1)
        else:
            subject_files = subject_files.sort_values(['DateDiff'])

        t1s = subject_files.iloc[0, :].to_dict()

        vprint(f"Selected image: session={t1s['SessionMRILong']}, date difference={t1s['DateDiff']}")

        d.update(t1s)

    return d


def construct_pet_df(pet_directory, ttp2_directory, pet_pattern='.*_pet.nii.gz', verbose=False):
    l = list_pet_images(pet_directory, pattern=pet_pattern, verbose=verbose)
    if len(l) == 0:
        return

    ttp2_df = create_pet_registration_files_df(ttp2_directory, verbose=verbose)
    if ttp2_df.empty:
        return

    rows = [find_pet_registration_files(path, ttp2_df, verbose=verbose) for path in l]
    return pd.DataFrame(rows)

# ---- Main

def parse():

    parser = argparse.ArgumentParser()

    parser.add_argument("-i", "--input", help="Input folder to search for PET images.", required=True)
    parser.add_argument("-t", "--t1proc", help="Folder with outputs of Tom's T1 pipeline (2).", required=True)
    parser.add_argument("-o", "--output", help="Output path to save CSV.", required=True)
    parser.add_argument("-p", "--pattern", help="Regex pattern to capture PET images.", default='.*_pet.nii.gz')
    parser.add_argument("-v", "--verbose", help="Add verbosity.", action="store_true")

    return parser.parse_args()

def main():

    args = parse()

    PETFOLDER = args.input
    T1PROCFOLDER = args.t1proc
    OUTPUT = args.output
    PETPATTERN = args.pattern
    VERBOSE = args.verbose

    vprint = print if VERBOSE else lambda *args, **kwargs: None

    vprint()
    vprint("Constructing table For PET Registration")
    vprint("---------------------------------------")

    vprint()
    vprint(f'Folder with PET: {PETFOLDER}')
    vprint(f"Hook for PET images: {PETPATTERN}")
    vprint(f"Folder with T1 derivatives: {T1PROCFOLDER}")
    vprint(f"Output CSV Path: {OUTPUT}")

    vprint()
    vprint("Running main script...")
    df = construct_pet_df(PETFOLDER, T1PROCFOLDER, PETPATTERN, verbose=VERBOSE)

    vprint()
    vprint(f"Saving output to {OUTPUT}...")
    df.to_csv(OUTPUT, index=False)
    vprint("Done.")

    vprint("")
    vprint(f"PET images found: {len(df)}")
    vprint(f"PET images with necessary registration files: {len(df.dropna())}")
    vprint()

if __name__ == '__main__':
    main()
