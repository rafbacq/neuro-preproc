#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Filter out the PET table to only include images with a close enough MRI.

Created on Wed May 11 15:01:34 2022

@author: earnestt1234
"""

import argparse

import pandas as pd

def parse():

    parser = argparse.ArgumentParser()

    parser.add_argument('-i', '--input', help='Input PET table (CSV)', required=True)
    parser.add_argument('-o', '--output', help='Output PET table (CSV)', required=True)
    parser.add_argument('-t', '--thr', help="Allowable gap between PET image and T1, in days (default: 365)", default=365.0, type=float)
    parser.add_argument('-c', '--col', help="Column for filtering (default: 'DateDiff')", default='DateDiff')

    return parser.parse_args()

def main(inpath, outpath, deltacol='DateDiff', thr=365):

    print()
    print("Filtering PET registration table")
    print("--------------------------------")
    print()
    print(f"Table path: {inpath}")
    print(f"Threshold (days): {thr}")
    print(f"Filter column: {deltacol}")
    print(f"Output path: {outpath}")

    # load
    df = pd.read_csv(inpath)
    days = pd.to_timedelta(thr, unit='D')
    r, c = df.shape

    # main
    df[deltacol] = pd.to_timedelta(df[deltacol])
    df = df.loc[df[deltacol] <= days]
    new_r, new_c = df.shape

    print()
    print(f"N prior to filter: {r}")
    print(f"N post filter: {new_r}")

    # save
    df.to_csv(outpath, index=False)

    print()

if __name__ == "__main__":

    args = parse()
    main(inpath=args.input,
         outpath=args.output,
         deltacol=args.col,
         thr=args.thr)