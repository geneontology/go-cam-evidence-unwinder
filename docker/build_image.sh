#!/usr/bin/env bash
#
# build_image.sh -- build the Docker image that runs export_sae_gpads.sh
# (Python 3.10, Java, make/git/wget, and minerva-cli built from minerva's dev branch).
#
# Usage:
#   docker/build_image.sh [extra `docker build` arguments, e.g. --no-cache]
#
# Resolves the minerva branch to its current commit and passes it to the build, so
# Docker reuses the cached minerva build until the branch moves and rebuilds it when
# it does. Re-run this script to pick up new minerva commits.
#
# Settings (environment variables):
#   MINERVA_REF   minerva branch to build (default: dev)
#   SAE_IMAGE     image tag (default: gocam-unwinder-sae)
#   DOCKER        docker command (default: docker)
#   DOCKER_NETWORK  network for the build's RUN steps (default: Docker's own). Set it to
#                 host where containers can't reach the internet through Docker's
#                 default bridge network (the build clones minerva and downloads
#                 packages).

set -euo pipefail

MINERVA_URL=https://github.com/geneontology/minerva.git
MINERVA_REF=${MINERVA_REF:-dev}
SAE_IMAGE=${SAE_IMAGE:-gocam-unwinder-sae}
DOCKER=${DOCKER:-docker}

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)

refs=$(git ls-remote "$MINERVA_URL" "refs/heads/$MINERVA_REF") || {
  echo "ERROR: could not query $MINERVA_URL for '$MINERVA_REF' (network?)" >&2
  exit 1
}
commit=$(printf '%s\n' "$refs" | head -n 1 | cut -f 1)
if [ -z "$commit" ]; then
  echo "ERROR: minerva ref '$MINERVA_REF' not found at $MINERVA_URL" >&2
  exit 1
fi
echo "Building $SAE_IMAGE with minerva $MINERVA_REF @ $commit"

args=(build -f "$REPO_DIR/docker/Dockerfile" -t "$SAE_IMAGE"
      --build-arg "MINERVA_REF=$MINERVA_REF" --build-arg "MINERVA_COMMIT=$commit")
if [ -n "${DOCKER_NETWORK:-}" ]; then
  args+=(--network "$DOCKER_NETWORK")
fi

"$DOCKER" "${args[@]}" "$@" "$REPO_DIR"
