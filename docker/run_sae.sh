#!/usr/bin/env bash
#
# run_sae.sh -- run export_sae_gpads.sh (issue #30) inside the Docker image built by
# docker/build_image.sh (built automatically if missing).
#
# Usage:
#   docker/run_sae.sh /path/to/noctua-models/models
#
# The container runs as you (your uid:gid; under sudo, the user who ran sudo), so
# outputs in target_<DATE>/ are yours.
# This repo is mounted read-write and the models' git checkout (or the models dir,
# if it is not in git) read-only, each at its own host path, so the provenance file
# records real paths and the noctua-models commit.
#
# Settings forwarded to export_sae_gpads.sh when set (see its header):
#   DATE SAE_GROUPS ALLOWED_EXTRA_GROUPS MF_CAUSAL_EXEMPT_GROUPS MINERVA_CLI_MEMORY
#   REFERENCE_ONLY_EVIDENCE SKIP_LIST ALLOW_STALE_MINERVA SAE_PARALLEL
# DATE defaults to today on this host (the container's clock is UTC).
# A relative SKIP_LIST is relative to this repo, as on the host; an absolute one
# outside it is mounted read-only.
# The image's own minerva is always used: MINERVA_CLI_DIR and MINERVA_BRANCH are not
# forwarded, and REBUILD_MINERVA is refused (re-run docker/build_image.sh instead).
# LEGO_JOURNAL is not forwarded: the Makefile ignores it from the environment, and the
# journal is always target/blazegraph-lego.jnl.
#
# Stopping and long runs:
#   * Ctrl-C (or `docker stop <container>`) stops the whole pipeline: make, python
#     and minerva.
#   * Under nohup (no terminal on stdin) the container keeps running if the session
#     drops. Stop it with `docker stop`; find it with
#     `docker ps --filter label=gocam-unwinder-sae`.
#   * Killing this script or the `docker` command on the host does not stop the
#     container. Stop the container.
#
# Notes:
#   * MINERVA_CLI_MEMORY (default 12G) is minerva's Java heap; it must fit in the
#     server's RAM (Docker sets no memory limit of its own on Linux).
#   * The first run builds target/blazegraph-lego.jnl from go-lego.owl, which is slow
#     and needs network. Copying an existing journal into target/ avoids that.
#   * Needs Docker 17.05 or newer (multi-stage builds) for docker/build_image.sh.
#   * DOCKER_NETWORK=host runs the container (and an automatic image build) on the
#     host's network. Use it where containers can't reach the internet through
#     Docker's default bridge network (check: `docker run --rm python:3.10-slim-bookworm
#     getent hosts github.com` prints nothing). The run downloads the ontologies and
#     groups.yaml into its target_YYYYMMDD/ when missing, and looks up some term
#     labels online.
#   * Other settings: SAE_IMAGE (image tag, default gocam-unwinder-sae),
#     DOCKER (docker command, default docker).

set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

DOCKER=${DOCKER:-docker}
SAE_IMAGE=${SAE_IMAGE:-gocam-unwinder-sae}
REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
FORWARDED=(DATE SAE_GROUPS ALLOWED_EXTRA_GROUPS MF_CAUSAL_EXEMPT_GROUPS MINERVA_CLI_MEMORY
           REFERENCE_ONLY_EVIDENCE SKIP_LIST ALLOW_STALE_MINERVA SAE_PARALLEL)

[ $# -eq 1 ] || die "usage: $0 /path/to/noctua-models/models"
[ -d "$1" ] || die "models dir not found: $1"
[ -z "${REBUILD_MINERVA:-}" ] \
  || die "REBUILD_MINERVA is not supported in Docker; run docker/build_image.sh to rebuild minerva"

MODELS=$(cd "$1" && pwd -P)
MOUNT=$MODELS
# cd rather than `git -C`, which git 1.8.3 (CentOS 7) lacks.
if command -v git >/dev/null 2>&1 && top=$(cd "$MODELS" && git rev-parse --show-toplevel 2>/dev/null); then
  MOUNT=$(cd "$top" && pwd -P)
fi

inside_repo() { case "$1" in "$REPO_DIR" | "$REPO_DIR"/*) return 0 ;; *) return 1 ;; esac; }
is_absolute() { case "$1" in /*) return 0 ;; *) return 1 ;; esac; }

# docker-init (tini) signals only its child; this makes it signal the whole process
# group, so Ctrl-C / docker stop also stop make, python and minerva.
# The label is how a running step is found and stopped (see the docs). Filtering
# `docker ps` by image misses a container whose image was rebuilt after it started.
args=(run --rm --init --label gocam-unwinder-sae -e TINI_KILL_PROCESS_GROUP=1)
if [ -t 0 ] && [ -t 1 ]; then
  args+=(-t)
fi
if [ ! -t 0 ]; then
  # No terminal (nohup, cron): docker's signal proxy would re-enable the SIGHUP that
  # nohup ignores and pass it on, killing a long run when the session drops.
  args+=(--sig-proxy=false)
fi
# Under sudo, run as the user who ran sudo, not root.
args+=(--user "${SUDO_UID:-$(id -u)}:${SUDO_GID:-$(id -g)}" -e HOME=/tmp -e "PYTHONPATH=$REPO_DIR/src")
if [ -n "${DOCKER_NETWORK:-}" ]; then
  args+=(--network "$DOCKER_NETWORK")
fi
# The container's clock is UTC; use this host's date for target_<DATE>/.
DATE=${DATE:-$(date +%Y%m%d)}
for v in "${FORWARDED[@]}"; do
  if [ -n "${!v+x}" ]; then
    args+=(-e "$v=${!v}")
  fi
done

args+=(-v "$REPO_DIR:$REPO_DIR" -w "$REPO_DIR")
# The repo mount already covers models kept inside it (mounting a path twice fails).
inside_repo "$MOUNT" || args+=(-v "$MOUNT:$MOUNT:ro")

# Check before mounting: `docker run -v` creates a missing source path as a directory.
if [ -n "${SKIP_LIST:-}" ] && is_absolute "$SKIP_LIST"; then
  [ -f "$SKIP_LIST" ] || die "SKIP_LIST not found: $SKIP_LIST"
  inside_repo "$SKIP_LIST" || args+=(-v "$SKIP_LIST:$SKIP_LIST:ro")
fi

if ! "$DOCKER" image inspect "$SAE_IMAGE" >/dev/null 2>&1; then
  echo "Image $SAE_IMAGE not found; building it with docker/build_image.sh" >&2
  "$REPO_DIR/docker/build_image.sh"
fi

exec "$DOCKER" "${args[@]}" "$SAE_IMAGE" ./export_sae_gpads.sh "$MODELS"
