# Stage E (QC): MRIQC image-quality metrics. Use the upstream pinned image and
# just add awscli so the wrapper can sync results to the derivatives bucket.
FROM nipreps/mriqc:24.0.2

USER root
RUN curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o /tmp/aws.zip \
    && unzip -q /tmp/aws.zip -d /tmp && /tmp/aws/install \
    && rm -rf /tmp/aws /tmp/aws.zip

COPY pipeline/stageE_qc_harmonize/run_mriqc.sh /opt/pipeline/run_mriqc.sh
RUN chmod +x /opt/pipeline/run_mriqc.sh
ENV PATH="/opt/pipeline:${PATH}"
WORKDIR /work
