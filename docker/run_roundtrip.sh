#!/usr/bin/env bash
#
# run_roundtrip.sh -- run roundtrip_sae_models.sh (issue #30, optional check: export
# GPAD from the regenerated models and compare with the original GPADs) inside the
# Docker image built by docker/build_image.sh.
#
# Usage:
#   docker/run_roundtrip.sh                 (the most recent finished docker/run_gocamgen.sh run)
#   DATE=20261216 docker/run_roundtrip.sh
#
# Slow: a second minerva journal load and GPAD export, for the regenerated models.
# Outputs: target_<DATE>/gpad_roundtrip_diff_<DATE>.tsv and ..._details_<DATE>.txt;
# see roundtrip_sae_models.sh.
#
# Settings forwarded when set: MINERVA_CLI_MEMORY (default 12G; must fit in RAM).
# Also read: DATE, DOCKER_NETWORK, SAE_IMAGE, DOCKER (see run_sae.sh).

set -euo pipefail

# shellcheck source=common.sh
. "$(cd "$(dirname "$0")" && pwd -P)/common.sh"

[ $# -eq 0 ] || die "usage: [DATE=YYYYMMDD] $0   (no arguments)"

sae_resolve_run gocamgen_provenance.txt "docker/run_gocamgen.sh"
[ -f "$TARGET_DIR/gocamgen_provenance.txt" ] \
  || die "no $TARGET_DIR/gocamgen_provenance.txt: run docker/run_gocamgen.sh for DATE=$DATE first"

sae_docker_base_args
args+=(-e "DATE=$DATE")
sae_forward MINERVA_CLI_MEMORY
sae_ensure_image

exec "$DOCKER" "${args[@]}" "$SAE_IMAGE" ./roundtrip_sae_models.sh
