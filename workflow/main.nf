#!/usr/bin/env nextflow
/*
 * Multimodal AD preprocessing pipeline (ADNI / HABS-HD / OASIS / SCAN).
 *
 * Stage A (scan selection) runs BEFORE Nextflow and produces the worklist CSV.
 * This workflow consumes that worklist and runs B -> C -> D -> E:
 *
 *   B  dcm2bids   : per scan, raw DICOM -> BIDS NIfTI (rawdata-bids bucket)
 *   C  structural : per SUBJECT, ANTs longitudinal + VBM GM (derivatives)
 *   D  pet        : per PET scan, SUVR in template space + ROI table
 *                   (depends on its subject's Stage C finishing)
 *   E  qc         : MRIQC over the BIDS tree (per subject)
 *
 * longCombat harmonization (Stage E/harmonize) runs as a separate aggregation
 * job once feature matrices are assembled; kept out of the per-scan DAG.
 */

nextflow.enable.dsl = 2

// ---- parse the Stage A worklist into typed records ---------------------- //
Channel
    .fromPath(params.worklist)
    .splitCsv(header: true)
    .map { row -> [
        dataset  : row.dataset,
        modality : row.modality,
        tracer   : row.tracer,
        subject  : row.subject_id,
        bids_sub : row.bids_sub,
        bids_ses : row.bids_ses,
        image_id : row.image_id,
        modprefix: row.s3_modality_prefix,
        s3_prefix: row.s3_prefix,
        in_fmt   : row.input_format
    ] }
    .set { scans }

// ======================================================================== //
process stageB_dcm2bids {
    label 'dcm2bids'
    tag "${rec.bids_sub}/${rec.bids_ses}/${rec.modality}"

    input:
    val rec

    output:
    val rec

    script:
    def deface = (rec.modality == 'T1w' && params.deface) ? '--deface' : ''
    def tracer = (rec.modality in ['amyloid','tau']) ? "--tracer ${rec.tracer}" : ''
    // exact prefix for s3keys datasets (SCAN/OASIS); ADNI/HABSHD resolve by ImageID
    def s3p = (rec.s3_prefix?.trim()) ? "--s3-prefix ${rec.s3_prefix}" : ''
    def infmt = (rec.in_fmt?.trim()) ? rec.in_fmt : 'dicom'
    """
    dcm_to_bids.sh \
        --raw-bucket ${params.raw_bucket} --bids-bucket ${params.bids_bucket} \
        --input-format ${infmt} ${s3p} \
        --modality-prefix ${rec.modprefix} --subject ${rec.subject} \
        --image-id ${rec.image_id} --bids-sub ${rec.bids_sub} \
        --bids-ses ${rec.bids_ses} --modality ${rec.modality} ${tracer} ${deface}
    """
}

// ======================================================================== //
process stageC_structural {
    label 'ants'
    tag "${bids_sub}"

    input:
    tuple val(bids_sub), val(recs)

    output:
    val bids_sub

    script:
    // Option B: explicit modular longitudinal (preskull -> DeepMRSeg -> SyN SST->MNI
    // -> FAST -> VBM) with the QC gate. (run_t1_longitudinal.sh remains as the
    // antsCT/Option-A alternative.)
    def mnimask = (params.mni_mask?.trim()) ? "--mni-mask ${params.mni_mask}" : ''
    """
    run_t1_structural.sh \
        --bids-bucket ${params.bids_bucket} --deriv-bucket ${params.deriv_bucket} \
        --bids-sub ${bids_sub} --mni-brain ${params.mni_brain} ${mnimask} \
        --qc-mode ${params.qc_mode} --skullstrip ${params.skullstrip} \
        --threads ${task.cpus} --smoothing-sigma ${params.smoothing_sigma}
    """
}

// ======================================================================== //
process stageD_pet {
    label 'pet'
    tag "${rec.bids_sub}/${rec.bids_ses}/${rec.tracer}"

    input:
    tuple val(rec), val(subject_done)

    script:
    def ref   = rec.modality == 'tau' ? params.tau_ref_mask  : params.amyloid_ref_mask
    def atlas = rec.modality == 'tau' ? params.tau_roi_atlas : params.amyloid_roi_atlas
    """
    run_pet.sh \
        --bids-bucket ${params.bids_bucket} --deriv-bucket ${params.deriv_bucket} \
        --bids-sub ${rec.bids_sub} --bids-ses ${rec.bids_ses} \
        --modality ${rec.modality} --tracer ${rec.tracer} \
        --template ${params.template} --ref-mask ${ref} --roi-atlas ${atlas} \
        --pet-fwhm ${params.pet_fwhm}
    """
}

// ======================================================================== //
process stageE_mriqc {
    label 'qc'
    tag "${bids_sub}"

    input:
    val bids_sub

    script:
    """
    aws s3 sync s3://${params.bids_bucket}/${bids_sub}/ ./bids/${bids_sub}/ --only-show-errors
    printf '{"Name":"neuro","BIDSVersion":"1.8.0"}' > ./bids/dataset_description.json
    run_mriqc.sh --bids-dir ./bids --out-dir ./mriqc \
        --deriv-bucket ${params.deriv_bucket} \
        --participant-label ${bids_sub} --nproc ${task.cpus}
    """
}

// ======================================================================== //
workflow {
    converted = stageB_dcm2bids(scans)

    // Stage C: one job per subject, fed by all that subject's converted T1s.
    t1_by_subject = converted
        .filter { it.modality == 'T1w' }
        .map { [ it.bids_sub, it ] }
        .groupTuple()
    subjects_done = stageC_structural(t1_by_subject)

    // Stage D: each PET scan waits for its own subject's Stage C to finish.
    pet = converted.filter { it.modality in ['amyloid','tau'] }
                   .map { [ it.bids_sub, it ] }
    pet_ready = pet.combine(subjects_done.map { [it, 'done'] }, by: 0)
                   .map { sub, rec, flag -> [ rec, flag ] }
    stageD_pet(pet_ready)

    // Stage E: MRIQC per subject (independent of C/D).
    stageE_mriqc(subjects_done)
}
