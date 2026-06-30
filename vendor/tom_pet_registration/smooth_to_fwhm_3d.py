#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Created on Tue Jun 21 15:32:26 2022

@author: earnestt1234
"""

import argparse

import nibabel as nib
from nilearn import image

# ---- Helpers
def root_square_diff(a, b):
    return ((a ** 2) - (b ** 2)) ** .5

def get_kernel_sizes(target, current_x, current_y, current_z):

    x = 0 if current_x > target else root_square_diff(target, current_x)
    y = 0 if current_y > target else root_square_diff(target, current_y)
    z = 0 if current_z > target else root_square_diff(target, current_z)

    return [x, y, z]

# ---- Parsing
def parse():

    parser = argparse.ArgumentParser()

    parser.add_argument('-i', '--inpath', help='Input image to smooth.', required=True)
    parser.add_argument('-o', '--outpath', help='Output image.  Overwriting input is okay.', required=True)
    parser.add_argument('-t', '--target', help='Target isotropic resolution (mm FWHM).', required=True, type=float)
    parser.add_argument('-x', help='Current x-resolution (mm FWHM).', required=True, type=float)
    parser.add_argument('-y', help='Current y-resolution (mm FWHM).', required=True, type=float)
    parser.add_argument('-z', help='Current z-resolution (mm FWHM).', required=True, type=float)

    return parser.parse_args()

# ---- Main script
def smooth_to_fwhm_3d(inpath, outpath, target,
                      current_x, current_y, current_z):
    print()
    print("READ IMAGE")
    print("----------")
    print(f"Inpath: {inpath}")
    nii = nib.load(inpath)
    print(f"Data shape: {nii.shape}")

    print('')
    print("SMOOTHING")
    print("---------")
    print()
    print("*** All units should be in mm FWHM! ***")
    print("")
    print(f"Current resolutions [X, Y, Z]: {[current_x, current_y, current_z]}")
    print(f"Target resolution (isotropic): {target}")
    kernels = get_kernel_sizes(target, current_x, current_y, current_z)
    print(f"Computed kernel sizes: {kernels}")
    print()
    print("Beginning smoothing...")
    newimg = image.smooth_img(nii, fwhm=kernels)
    print("Done.")

    print('')
    print("SAVING")
    print("------")
    print(f"Outpath: {outpath}")
    print()
    print("Writing...")
    nib.save(newimg, outpath)
    print("Done.")

if __name__ == '__main__':

    args = parse()
    smooth_to_fwhm_3d(inpath=args.inpath,
                      outpath=args.outpath,
                      target=args.target,
                      current_x=args.x,
                      current_y=args.y,
                      current_z=args.z)
