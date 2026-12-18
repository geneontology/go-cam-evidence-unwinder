#!/usr/bin/env bash
#
# run_pipeline.sh -- issue #30, the main run in one command: docker/run_sae.sh
# (reports, GPAD export, selection of the SAE models), then docker/run_gocamgen.sh
# (GPAD -> TTL), then docker/run_qc.sh (noctua-models' QC queries over the new models,
# a few minutes), all for the same DATE.
#
# Usage:
#   docker/run_pipeline.sh /path/to/noctua-models/models
#   nohup docker/run_pipeline.sh ../noctua-models/models > pipeline.log 2>&1 &
#
# Stops at the first step that fails. Running it again with the same DATE skips what
# step 1 already finished (report pass, journal, GPAD export); step 2 converts all
# models again. When it finishes it prints
# the command for the last step, ./commit_sae_models.sh, which runs outside Docker.
# Everything is in target_<DATE>/; the reports are in target_<DATE>/reports/.
#
# Settings: those of run_sae.sh and run_gocamgen.sh (DATE, MINERVA_CLI_MEMORY, JOBS,
# DOCKER_NETWORK, ONTOBIO_DIR, ...). DATE defaults to today on this host and is fixed
# here, so a run that crosses midnight keeps one folder.

set -euo pipefail

DOCKER_DIR=$(cd "$(dirname "$0")" && pwd -P)

[ $# -eq 1 ] || { echo "ERROR: usage: $0 /path/to/noctua-models/models" >&2; exit 1; }

DATE=${DATE:-$(date +%Y%m%d)}
export DATE
start=$(date +%s)

echo "### SAE pipeline, DATE=$DATE: step 1 of 2, reports and GPAD export (docker/run_sae.sh)"
"$DOCKER_DIR/run_sae.sh" "$1"

echo
echo "### SAE pipeline, DATE=$DATE: step 2 of 2, GPAD -> TTL (docker/run_gocamgen.sh)"
"$DOCKER_DIR/run_gocamgen.sh"

echo
echo "### SAE pipeline, DATE=$DATE: noctua-models QC queries on the new models (docker/run_qc.sh)"
"$DOCKER_DIR/run_qc.sh"

elapsed=$(( $(date +%s) - start ))
echo
echo "### SAE pipeline, DATE=$DATE: finished in $((elapsed / 3600))h $((elapsed % 3600 / 60))m"
