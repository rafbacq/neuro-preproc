#!/bin/bash
#
# Build the four pipeline images and (optionally) convert to Apptainer SIF for
# HPC / AWS Batch nodes without a Docker daemon.
#
# Docker COPY needs the build context at the repo root (the Dockerfiles COPY
# ../pipeline and ../vendor), so we build with the repo root as context and
# point -f at each Dockerfile.
#
# Usage:
#   ./build.sh [--registry <ecr-uri>] [--push] [--apptainer]
#
# Examples:
#   ./build.sh
#   ./build.sh --registry 120076866352.dkr.ecr.us-east-1.amazonaws.com/neuro --push
#   ./build.sh --apptainer        # also emit containers/sif/*.sif

set -euo pipefail
REPO_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." &>/dev/null && pwd)"
REGISTRY=""; PUSH=0; APPTAINER=0
TAG="${TAG:-0.1.0}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --registry)  REGISTRY="$2"; shift 2;;
    --push)      PUSH=1; shift;;
    --apptainer) APPTAINER=1; shift;;
    *) echo "unknown arg: $1" >&2; exit 1;;
  esac
done

images=( "dcm2bids:Dockerfile.dcm2bids"
         "ants:Dockerfile.ants"
         "qc:Dockerfile.qc"
         "harmonize:Dockerfile.harmonize" )

for entry in "${images[@]}"; do
  name="${entry%%:*}"; dockerfile="${entry##*:}"
  local_tag="neuro-preproc-${name}:${TAG}"
  full_tag="${REGISTRY:+$REGISTRY/}${local_tag}"
  echo "==> docker build $full_tag (-f containers/$dockerfile)"
  docker build -t "$full_tag" -f "$REPO_ROOT/containers/$dockerfile" "$REPO_ROOT"
  if [[ "$PUSH" == 1 ]]; then
    [[ -n "$REGISTRY" ]] || { echo "--push needs --registry" >&2; exit 1; }
    docker push "$full_tag"
  fi
  if [[ "$APPTAINER" == 1 ]]; then
    mkdir -p "$REPO_ROOT/containers/sif"
    apptainer build "$REPO_ROOT/containers/sif/${name}.sif" "docker-daemon://${full_tag}"
  fi
done
echo "all images built."
