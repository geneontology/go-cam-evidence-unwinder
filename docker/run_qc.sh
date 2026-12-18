#!/usr/bin/env bash
#
# run_qc.sh -- run qc_sae_models.sh (issue #30, QC step: noctua-models' own QC queries,
# sparql/*.rq, over the regenerated models) inside the Docker image built by
# docker/build_image.sh.
#
# Usage:
#   docker/run_qc.sh                 (the most recent finished docker/run_gocamgen.sh run)
#   DATE=20261216 docker/run_qc.sh
#
# docker/run_pipeline.sh runs this after the GPAD -> TTL step. A few minutes.
# Outputs: target_<DATE>/models_sae_qc_<DATE>.tsv and models_sae_qc_rows_<DATE>.tsv;
# see qc_sae_models.sh.
#
# The models' git checkout of the run is mounted read-only: its sparql/ folder holds
# the queries. QC_QUERIES_DIR (another folder of *.rq files) is mounted read-only and
# forwarded when set.
# Settings forwarded when set: JOBS, QC_QUERIES_DIR.
# Also read: DATE, DOCKER_NETWORK, SAE_IMAGE, DOCKER (see run_sae.sh).

set -euo pipefail

# shellcheck source=common.sh
. "$(cd "$(dirname "$0")" && pwd -P)/common.sh"

[ $# -eq 0 ] || die "usage: [DATE=YYYYMMDD] $0   (no arguments)"

sae_resolve_run gocamgen_provenance.txt "docker/run_gocamgen.sh"
[ -f "$TARGET_DIR/gocamgen_provenance.txt" ] \
  || die "no $TARGET_DIR/gocamgen_provenance.txt: run docker/run_gocamgen.sh for DATE=$DATE first"
MODELS=$(prov_value "$TARGET_DIR/sae_gpad_export_provenance.txt" models_dir)

sae_docker_base_args
args+=(-e "DATE=$DATE")
sae_forward JOBS
if [ -n "${QC_QUERIES_DIR:-}" ]; then
  [ -d "$QC_QUERIES_DIR" ] || die "QC_QUERIES_DIR is not a folder: $QC_QUERIES_DIR"
  QC_QUERIES_DIR=$(cd "$QC_QUERIES_DIR" && pwd -P)
  args+=(-e "QC_QUERIES_DIR=$QC_QUERIES_DIR")
  sae_mount_ro "$QC_QUERIES_DIR"
elif [ -n "$MODELS" ] && [ -d "$MODELS" ]; then
  sae_mount_ro "$(sae_git_toplevel "$MODELS")"
else
  die "the models dir of that run is gone: ${MODELS:-(not recorded)}. Its sparql/ folder holds the QC queries; set QC_QUERIES_DIR to a folder of *.rq files."
fi
sae_ensure_image

exec "$DOCKER" "${args[@]}" "$SAE_IMAGE" ./qc_sae_models.sh
