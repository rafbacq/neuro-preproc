#!/usr/bin/env python3
"""
Offline unit tests for Stage A. No network, no third-party deps:

    python3 -m unittest discover -s pipeline/stageA/tests -v
"""

import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))

import common  # noqa: E402
import s3keys  # noqa: E402

CONFIG = os.path.join(HERE, "..", "..", "..", "config", "datasets.json")


class TestIdsAndDates(unittest.TestCase):
    def test_bids_subject_adni(self):
        self.assertEqual(common.bids_subject("941_S_7106"), "sub-941S7106")

    def test_bids_subject_habshd(self):
        self.assertEqual(common.bids_subject("9999"), "sub-9999")

    def test_parse_image_id(self):
        self.assertEqual(common.parse_image_id("I1619403"), "I1619403")
        self.assertEqual(
            common.parse_image_id("ADNI_002_S_0295_MR_..._S13400_I13710.dcm"),
            "I13710",
        )
        self.assertIsNone(common.parse_image_id("no-id-here"))

    def test_dates(self):
        self.assertEqual(common.bids_session("9/09/2022"), "ses-20220909")
        self.assertEqual(common.bids_session("2006-04-18_08_37_26.0"), "ses-20060418")
        self.assertIsNone(common.bids_session("garbage"))


class TestS3KeyParsing(unittest.TestCase):
    REAL_KEY = ("T1W/ADNI/002_S_0295/B1-Calibration_Body/2006-04-18_08_37_26.0/"
                "I13710/ADNI_002_S_0295_MR_B1-Calibration_Body__br_raw_"
                "20060418200412613_1_S13400_I13710.dcm")

    def test_parse_real_key(self):
        p = s3keys.parse_s3_key(self.REAL_KEY)
        self.assertIsNotNone(p)
        self.assertEqual(p.root, "T1W/ADNI")
        self.assertEqual(p.subject, "002_S_0295")
        self.assertEqual(p.series, "B1-Calibration_Body")
        self.assertEqual(p.datestamp, "2006-04-18_08_37_26.0")
        self.assertEqual(p.image_id, "I13710")
        self.assertTrue(p.prefix.endswith("/I13710/"))

    def test_habshd_key(self):
        key = ("HABSHD_T1W/HABS_HD/9999/SWI_Images/2019-04-08_10_00_00.0/"
               "I1152168/foo_I1152168.dcm")
        p = s3keys.parse_s3_key(key)
        self.assertEqual(p.subject, "9999")
        self.assertEqual(p.image_id, "I1152168")

    def test_inventory_counts_frames(self):
        base = ("T1W/ADNI/002_S_0295/MP-RAGE/2006-04-18_08_37_26.0/I13710/")
        lines = [base + f"slice_{i}_I13710.dcm" for i in range(5)]
        lines.append("T1W/ADNI/002_S_0295/MP-RAGE/2006-04-18_08_37_26.0/I13710/"
                     "README.txt")  # ignored (not .dcm)
        inv = s3keys.inventory_from_lines(lines)
        self.assertIn("I13710", inv)
        self.assertEqual(inv["I13710"]["n_dcm"], 5)
        self.assertEqual(inv["I13710"]["path_date"], "2006-04-18")


class TestSelectionRules(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cfg = common.load_config(CONFIG)

    def ev(self, desc, modality, fmt="DCM"):
        return common.evaluate_scan(desc, fmt, modality, self.cfg)

    def test_t1_includes_real_mprage(self):
        for d in ["MPRAGE", "MP-RAGE", "Accelerated Sagittal MPRAGE",
                  "MPRAGE GRAPPA2", "Sag IR-FSPGR", "Accelerated Sag IR-SPGR"]:
            self.assertTrue(self.ev(d, "T1w")["include"], d)

    def test_t1_excludes_nonanatomical(self):
        for d in ["B1-calibration Body", "Field Mapping", "Calibration Scan",
                  "AAHead_Scout", "SAG B1 CALIBRATION HEAD"]:
            self.assertFalse(self.ev(d, "T1w")["include"], d)

    def test_t1_excludes_habshd_swi(self):
        # HABS-HD "T1W" collection is actually SWI -> must be rejected
        for d in ["SWI_Images", "mIP_Images(SW)", "Mag_Images", "Pha_Images"]:
            self.assertFalse(self.ev(d, "T1w")["include"], d)

    def test_drop_ecat_hrrt(self):
        r = self.ev("ADNI Brain PET: Raw AV45", "amyloid", fmt="ECAT")
        self.assertFalse(r["include"])
        self.assertIn("dropped-format", r["reason"])

    def test_priority_prefers_accelerated(self):
        a = self.ev("Accelerated Sagittal MPRAGE", "T1w")["score"]
        b = self.ev("MPRAGE Repeat", "T1w")["score"]
        self.assertGreater(a, b)

    def test_tracer_classification(self):
        self.assertEqual(common.classify_tracer("ADNI Brain PET: Raw AV45",
                                                "amyloid", self.cfg)[0], "florbetapir")
        self.assertEqual(common.classify_tracer("PET AC FBB",
                                                "amyloid", self.cfg)[0], "florbetaben")
        self.assertEqual(common.classify_tracer("ADNI Brain PET: Raw Tau AV1451",
                                                "tau", self.cfg)[0], "flortaucipir")
        self.assertEqual(common.classify_tracer("PI-2620_PET Brain AC DYN 6x5min",
                                                "tau", self.cfg)[0], "PI2620")


class TestScanLayout(unittest.TestCase):
    def test_parse_mri_folder(self):
        s = s3keys.parse_scan_folder(
            "SCAN_NACC000176_I10386095_Sagittal_3D_Accelerated_MPRAGE/", "MRI")
        self.assertEqual(s.subject, "NACC000176")
        self.assertEqual(s.image_id, "I10386095")
        self.assertEqual(s.description, "Sagittal 3D Accelerated MPRAGE")
        self.assertEqual(s.s3_prefix,
                         "scan/MRI/SCAN_NACC000176_I10386095_Sagittal_3D_Accelerated_MPRAGE/")

    def test_parse_pet_folder(self):
        s = s3keys.parse_scan_folder(
            "SCAN_NACC000314_I10662816__TAU_PI2620_30-60MIN_DIXON_PRR_AC_Images/", "PET")
        self.assertEqual(s.subject, "NACC000314")
        self.assertEqual(s.image_id, "I10662816")
        self.assertIn("PI2620", s.description)

    def test_bad_folder_returns_none(self):
        self.assertIsNone(s3keys.parse_scan_folder("not_a_scan_folder/", "MRI"))


class TestOasisLayout(unittest.TestCase):
    def test_ses_variant(self):
        img = s3keys.parse_oasis_key(
            "oasis3/T1w/OAS30001_MR_d0129/anat2/sub-OAS30001_ses-d0129_run-01_T1w.nii.gz")
        self.assertEqual(img.subject, "OAS30001")
        self.assertEqual(img.session, "d0129")
        self.assertEqual(img.run, "01")
        self.assertEqual(img.suffix, "T1w")

    def test_sess_spelling_variant(self):
        img = s3keys.parse_oasis_key(
            "oasis3/T1w/OAS30001_MR_d3746/anat2/sub-OAS30001_sess-d3746_T1w.nii.gz")
        self.assertIsNotNone(img)
        self.assertEqual(img.session, "d3746")

    def test_acq_before_run_order(self):
        img = s3keys.parse_oasis_key(
            "oasis3/PET_AV45/OAS30008_AV45_d3336/pet4/"
            "sub-OAS30008_ses-d3336_acq-AV45_run-04_pet.nii.gz")
        self.assertEqual(img.acq, "AV45")
        self.assertEqual(img.run, "04")
        self.assertEqual(img.suffix, "pet")

    def test_hippocampus_acq_captured(self):
        img = s3keys.parse_oasis_key(
            "oasis3/T1w/OAS30042_MR_d1264/anat1/"
            "sub-OAS30042_sess-d1264_acq-hippocampus_T1w.nii.gz")
        self.assertEqual(img.acq, "hippocampus")

    def test_non_nifti_rejected(self):
        self.assertIsNone(s3keys.parse_oasis_key(
            "oasis3/T1w/OAS30001_MR_d0129/anat2/sub-OAS30001_ses-d0129_run-01_T1w.json"))


class TestPetModalityClassifier(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cfg = common.load_config(CONFIG)

    def c(self, desc):
        return common.classify_pet_modality(desc, self.cfg)

    def test_amyloid_florbetaben(self):
        mod, trc, iso, _ = self.c("AMYLOID FLORBETABEN 90-110 DIXON PRR AC Images")
        self.assertEqual((mod, trc), ("amyloid", "florbetaben"))

    def test_tau_pi2620(self):
        mod, trc, iso, _ = self.c("TAU PI2620 30-60MIN DIXON PRR AC Images")
        self.assertEqual((mod, trc), ("tau", "PI2620"))

    def test_rescue_trade_and_lab_names(self):
        self.assertEqual(self.c("AMYVID BRAIN AC")[:2], ("amyloid", "florbetapir"))
        self.assertEqual(self.c("TAUVID BRAIN AC")[:2], ("tau", "flortaucipir"))
        self.assertEqual(self.c("F18 T807 VPFX")[:2], ("tau", "flortaucipir"))
        self.assertEqual(self.c("Johnson MK 70-110 min")[:2], ("tau", "MK6240"))

    def test_fdg_and_generic_are_unclassified(self):
        for d in ["AX BRAIN FDG IR NF -Q", "Short no filter", "PET Brain",
                  "SCAN dynamic", "[BR-DY CTAC] UH CADRC BRAIN"]:
            self.assertIsNone(self.c(d)[0], d)

    def test_dicom_radiopharmaceutical_strings(self):
        # exactly the RadiopharmaceuticalInformationSequence values seen on SCAN
        cases = {
            "Florbetapir": ("amyloid", "florbetapir"),
            "Florbetaben": ("amyloid", "florbetaben"),
            "AV45": ("amyloid", "florbetapir"),
            "Pittsburgh compound B": ("amyloid", "PiB"),
            "AV1451": ("tau", "flortaucipir"),
            "T807": ("tau", "flortaucipir"),
            "PI2620": ("tau", "PI2620"),
        }
        for rp, exp in cases.items():
            self.assertEqual(self.c(rp)[:2], exp, rp)
        # FDG / acetate are read successfully but are NOT amyloid/tau
        for rp in ["FDG -- fluorodeoxyglucose", "Fluorodeoxyglucose F^18^", "Acetat"]:
            self.assertIsNone(self.c(rp)[0], rp)


if __name__ == "__main__":
    unittest.main(verbosity=2)
