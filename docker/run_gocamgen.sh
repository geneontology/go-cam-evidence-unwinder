#!/usr/bin/env bash
#
# run_gocamgen.sh -- run gocamgen_sae_models.sh (issue #30, GPAD -> TTL with ontobio's
# gocamgen) inside the Docker image built by docker/build_image.sh.
#
# Usage:
#   docker/run_gocamgen.sh                  (the most recent finished docker/run_sae.sh run)
#   DATE=20261216 docker/run_gocamgen.sh
#
# Inputs it finds by itself:
#   * target_<DATE>/gpad_sae/ and the run's provenance file, written by run_sae.sh;
#   * the noctua-models checkout that run used (its path is in the provenance),
#     mounted read-only: the original TTLs supply each model's title, state, taxon...;
#   * the ontobio checkout next to this repo (../ontobio, or ONTOBIO_DIR), mounted
#     read-only. The image already has ontobio's dependencies; the checkout's code
#     is used, not the installed ontobio.
# Outputs: target_<DATE>/models_sae/ and the reports; see gocamgen_sae_models.sh.
#
# Settings forwarded when set: JOBS, ALLOW_MODELS_MOVED, ONTOBIO_BRANCH, MODEL_COMMENT.
# MODEL_COMMENT_DATE (the date in the comment added to every model) is always passed:
# it defaults to this host's date, because the container's clock is UTC.
# Also read: ONTOBIO_DIR, DATE, DOCKER_NETWORK, SAE_IMAGE, DOCKER (see run_sae.sh).
# The container needs the network once, for the GO-CAM ShEx shapes and groups.yaml
# (raw.githubusercontent.com); use DOCKER_NETWORK=host where run_sae.sh needs it.
# Stopping and long runs work as with run_sae.sh (Ctrl-C, nohup, docker stop).

set -euo pipefail

# shellcheck source=common.sh
. "$(cd "$(dirname "$0")" && pwd -P)/common.sh"

[ $# -eq 0 ] || die "usage: [DATE=YYYYMMDD] $0   (no arguments)"

sae_resolve_run sae_gpad_export_provenance.txt "docker/run_sae.sh"
PROVENANCE="$TARGET_DIR/sae_gpad_export_provenance.txt"
[ -f "$PROVENANCE" ] || die "no $PROVENANCE: run docker/run_sae.sh for DATE=$DATE first"
MODELS=$(prov_value "$PROVENANCE" models_dir)
[ -n "$MODELS" ] || die "no models_dir in $PROVENANCE"
[ -d "$MODELS" ] || die "the models dir of that run is gone: $MODELS"

ONTOBIO_DIR=${ONTOBIO_DIR:-$REPO_DIR/../ontobio}
[ -f "$ONTOBIO_DIR/bin/validate.py" ] \
  || die "no ontobio checkout at $ONTOBIO_DIR. Clone it next to this repo (git clone -b gocamgen-annotation-editor-sae https://github.com/biolink/ontobio.git) or set ONTOBIO_DIR."
ONTOBIO_DIR=$(cd "$ONTOBIO_DIR" && pwd -P)

sae_docker_base_args
args+=(-e "DATE=$DATE" -e "ONTOBIO_DIR=$ONTOBIO_DIR")
args+=(-e "MODEL_COMMENT_DATE=${MODEL_COMMENT_DATE:-$(date +%Y-%m-%d)}")
sae_forward JOBS ALLOW_MODELS_MOVED ONTOBIO_BRANCH MODEL_COMMENT
sae_mount_ro "$(sae_git_toplevel "$MODELS")"
sae_mount_ro "$ONTOBIO_DIR"
sae_ensure_image

exec "$DOCKER" "${args[@]}" "$SAE_IMAGE" ./gocamgen_sae_models.sh
