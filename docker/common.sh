# common.sh -- sourced by the Docker wrappers of the later issue #30 steps
# (run_gocamgen.sh, run_roundtrip.sh). They run a step script inside the image built by
# docker/build_image.sh, the same way docker/run_sae.sh runs export_sae_gpads.sh:
# as the invoking user, with this repo mounted read-write at its own path.
# run_sae.sh does not use this file (it predates it and is kept as it is).
#
# Settings read here: DOCKER (docker command, default docker), SAE_IMAGE (image tag,
# default gocam-unwinder-sae), DOCKER_NETWORK (e.g. host; see run_sae.sh).

DOCKER=${DOCKER:-docker}
SAE_IMAGE=${SAE_IMAGE:-gocam-unwinder-sae}
REPO_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# shellcheck source=../sae_common.sh
. "$REPO_DIR/sae_common.sh"

[ -z "${SAE_TARGET_DIR:-}" ] || die "SAE_TARGET_DIR is not supported by the Docker wrappers (the run folder is target_<DATE>/ in $REPO_DIR)"

args=()
mounted=()

# sae_docker_base_args: start the `docker run` argument list in the array `args`.
sae_docker_base_args() {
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
  args+=(-v "$REPO_DIR:$REPO_DIR" -w "$REPO_DIR")
  mounted=("$REPO_DIR")
}

# sae_mount_ro <dir>: mount it read-only at its own path, unless a mount already covers it.
sae_mount_ro() {
  local path=$1 m
  for m in "${mounted[@]}"; do
    case "$path" in "$m" | "$m"/*) return 0 ;; esac
  done
  args+=(-v "$path:$path:ro")
  mounted+=("$path")
}

# sae_forward VAR...: pass each variable into the container if it is set.
sae_forward() {
  local v
  for v in "$@"; do
    if [ -n "${!v+x}" ]; then
      args+=(-e "$v=${!v}")
    fi
  done
}

# sae_git_toplevel <dir>: the top of its git checkout, or the dir itself outside git.
sae_git_toplevel() {
  local top
  # cd rather than `git -C`, which git 1.8.3 (CentOS 7) lacks.
  if command -v git >/dev/null 2>&1 && top=$(cd "$1" && git rev-parse --show-toplevel 2>/dev/null); then
    (cd "$top" && pwd -P)
  else
    (cd "$1" && pwd -P)
  fi
}

sae_ensure_image() {
  if ! "$DOCKER" image inspect "$SAE_IMAGE" >/dev/null 2>&1; then
    echo "Image $SAE_IMAGE not found; building it with docker/build_image.sh" >&2
    "$REPO_DIR/docker/build_image.sh"
  fi
}
