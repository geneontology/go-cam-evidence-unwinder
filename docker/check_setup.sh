#!/usr/bin/env bash
#
# check_setup.sh -- issue #30: check that this machine is ready for the SAE pipeline
# (docker/run_pipeline.sh, then ./commit_sae_models.sh) before starting a run that
# takes hours. Changes nothing; pulls and builds nothing.
#
# Usage:
#   docker/check_setup.sh [/path/to/noctua-models/models]
#     (default: ../noctua-models/models next to this repo)
#
# Prints one line per check: OK, WARN (the run can start, read the line) or FAIL (the
# run would not work). Exits 1 if anything FAILed.
#
# Settings: ONTOBIO_DIR (default ../ontobio), MINERVA_CLI_MEMORY (default 12G), JOBS,
# DOCKER, SAE_IMAGE, DOCKER_NETWORK -- as for the run scripts, so set the same ones.

set -uo pipefail

REPO_DIR=$(cd "$(dirname "$0")/.." && pwd -P)
DOCKER=${DOCKER:-docker}
SAE_IMAGE=${SAE_IMAGE:-gocam-unwinder-sae}
ONTOBIO_DIR=${ONTOBIO_DIR:-$REPO_DIR/../ontobio}
MODELS=${1:-$REPO_DIR/../noctua-models/models}
UNWINDER_BRANCH=issue-30-sae-gpad-export
ONTOBIO_BRANCH=${ONTOBIO_BRANCH:-gocamgen-annotation-editor-sae}
MIN_DISK_GB=30

fails=0
ok()   { echo "OK    $*"; }
warn() { echo "WARN  $*"; }
fail() { echo "FAIL  $*"; fails=$((fails + 1)); }

branch_of() { (cd "$1" && git rev-parse --abbrev-ref HEAD 2>/dev/null); }

echo "--- The three checkouts"
if command -v git >/dev/null 2>&1; then
  ok "git: $(git --version | sed 's/^git version //')"
else
  fail "git is not installed (sudo apt-get install git)"
fi

b=$(branch_of "$REPO_DIR")
if [ "$b" = "$UNWINDER_BRANCH" ]; then
  ok "go-cam-evidence-unwinder: $REPO_DIR on $b"
else
  warn "go-cam-evidence-unwinder is on '${b:-?}', expected $UNWINDER_BRANCH (git -C $REPO_DIR checkout $UNWINDER_BRANCH)"
fi

if [ ! -f "$ONTOBIO_DIR/bin/validate.py" ]; then
  fail "no ontobio checkout at $ONTOBIO_DIR. From $(dirname "$REPO_DIR"): git clone -b $ONTOBIO_BRANCH https://github.com/biolink/ontobio.git"
elif ! grep -q 'def gpads2gocams' "$ONTOBIO_DIR/bin/validate.py"; then
  fail "ontobio at $ONTOBIO_DIR has no gpads2gocams command: it must be on branch $ONTOBIO_BRANCH (now on '$(branch_of "$ONTOBIO_DIR")')"
elif ! grep -q -- '--model_comment' "$ONTOBIO_DIR/bin/validate.py"; then
  fail "ontobio at $ONTOBIO_DIR is out of date: its gpads2gocams has no --model_comment option (git -C $ONTOBIO_DIR pull)"
else
  b=$(branch_of "$ONTOBIO_DIR")
  if [ "$b" = "$ONTOBIO_BRANCH" ]; then
    ok "ontobio: $(cd "$ONTOBIO_DIR" && pwd -P) on $b"
  else
    warn "ontobio is on '${b:-?}', expected $ONTOBIO_BRANCH (it does have the gpads2gocams command)"
  fi
fi

if [ ! -d "$MODELS" ]; then
  fail "no models dir at $MODELS. From $(dirname "$REPO_DIR"): git clone https://github.com/geneontology/noctua-models.git   (or pass the path: $0 /path/to/noctua-models/models)"
else
  MODELS=$(cd "$MODELS" && pwd -P)
  n_ttl=$(find "$MODELS" -maxdepth 1 -name '*.ttl' | wc -l | tr -d ' ')
  if [ "$n_ttl" -eq 0 ]; then
    fail "no .ttl files in $MODELS"
  else
    ok "noctua-models: $n_ttl models in $MODELS"
  fi
  if top=$(cd "$MODELS" && git rev-parse --show-toplevel 2>/dev/null); then
    b=$(branch_of "$top")
    if [ "$b" = master ]; then
      ok "noctua-models is on master @ $(cd "$top" && git rev-parse --short HEAD) (git pull first if you want the latest)"
    else
      warn "noctua-models is on '$b', not master"
    fi
    if [ -n "$(cd "$top" && git status --porcelain -- "$MODELS" 2>/dev/null | head -n 1)" ]; then
      warn "noctua-models has uncommitted or untracked files under $MODELS: commit_sae_models.sh will refuse until they are gone"
    fi
    if (cd "$top" && git var GIT_AUTHOR_IDENT >/dev/null 2>&1); then
      ok "git identity for the commit step: $(cd "$top" && git config user.name) <$(cd "$top" && git config user.email)>"
    else
      warn "git has no user.name / user.email: set them before ./commit_sae_models.sh (git config --global user.name ...; git config --global user.email ...)"
    fi
  else
    warn "$MODELS is not in a git checkout: the pipeline runs, but commit_sae_models.sh needs one"
  fi
fi

echo "--- Docker"
docker_ok=""
if ! command -v "$DOCKER" >/dev/null 2>&1; then
  fail "docker is not installed (sudo apt-get install docker.io, then log in again)"
elif ! server=$("$DOCKER" version --format '{{.Server.Version}}' 2>/dev/null) || [ -z "$server" ]; then
  fail "docker is installed but the daemon cannot be reached: start it (sudo systemctl start docker), and if it says 'permission denied' add yourself to the docker group (sudo usermod -aG docker \$USER, then log in again) or run the scripts with sudo"
else
  docker_ok=1
  major=${server%%.*}
  if [ "$major" -ge 18 ] 2>/dev/null; then
    ok "docker $server"
  else
    warn "docker $server: needs 17.05 or newer"
  fi
fi

if [ -n "$docker_ok" ]; then
  if "$DOCKER" image inspect "$SAE_IMAGE" >/dev/null 2>&1; then
    ok "image $SAE_IMAGE is built (docker/build_image.sh rebuilds it for new minerva commits)"
    net=()
    if [ -n "${DOCKER_NETWORK:-}" ]; then
      net=(--network "$DOCKER_NETWORK")
    fi
    # ${net[@]+...}: an empty array is "unbound" for bash < 4.4 under set -u.
    if "$DOCKER" run --rm ${net[@]+"${net[@]}"} "$SAE_IMAGE" getent hosts raw.githubusercontent.com >/dev/null 2>&1; then
      ok "containers can resolve internet host names${DOCKER_NETWORK:+ (DOCKER_NETWORK=$DOCKER_NETWORK)}"
    else
      fail "containers cannot resolve raw.githubusercontent.com${DOCKER_NETWORK:+ with DOCKER_NETWORK=$DOCKER_NETWORK}: export DOCKER_NETWORK=host and check again"
    fi
  else
    warn "image $SAE_IMAGE is not built yet: the first run builds it (10-20 minutes, needs the network), or run docker/build_image.sh now"
  fi
fi

echo "--- Machine"
mem_kb=$(awk '/^MemTotal:/ { print $2 }' /proc/meminfo 2>/dev/null)
if [ -z "$mem_kb" ] && command -v sysctl >/dev/null 2>&1; then
  mem_kb=$(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1024 ))
fi
heap=${MINERVA_CLI_MEMORY:-12G}
heap_gb=${heap%[Gg]}
if [ -n "$mem_kb" ] && [ "$mem_kb" -gt 0 ] 2>/dev/null; then
  mem_gb=$((mem_kb / 1024 / 1024))
  case "$heap_gb" in
    '' | *[!0-9]*) ok "RAM: ${mem_gb} GB (MINERVA_CLI_MEMORY=$heap)" ;;
    *)
      if [ "$mem_gb" -ge $((heap_gb + 8)) ]; then
        ok "RAM: ${mem_gb} GB (minerva takes MINERVA_CLI_MEMORY=$heap; the report pass and the GPAD -> TTL workers a few GB more)"
      elif [ "$mem_gb" -ge $((heap_gb + 2)) ]; then
        warn "RAM: ${mem_gb} GB is tight for MINERVA_CLI_MEMORY=$heap plus the report pass: run with SAE_PARALLEL=0, and a low JOBS (e.g. JOBS=2)"
      else
        fail "RAM: ${mem_gb} GB is not enough for MINERVA_CLI_MEMORY=$heap: lower it (e.g. MINERVA_CLI_MEMORY=$((mem_gb > 4 ? mem_gb - 4 : 2))G)"
      fi ;;
  esac
else
  warn "could not read the amount of RAM"
fi

cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo "?")
ok "CPUs: $cpus (GPAD -> TTL uses JOBS=${JOBS:-min(CPUs, 8)} workers)"

free_kb=$(df -Pk "$REPO_DIR" 2>/dev/null | awk 'NR == 2 { print $4 }')
if [ -n "$free_kb" ]; then
  free_gb=$((free_kb / 1024 / 1024))
  if [ "$free_gb" -ge "$MIN_DISK_GB" ]; then
    ok "free disk under $REPO_DIR: ${free_gb} GB"
  else
    warn "free disk under $REPO_DIR: ${free_gb} GB; a run writes about 10 GB (journals, GPADs, TTLs) and the image is 2.5 GB. make clean-all removes old target_*/ folders"
  fi
fi

if [ -f "$REPO_DIR/target/blazegraph-lego.jnl" ]; then
  ok "ontology journal target/blazegraph-lego.jnl is there"
else
  warn "no target/blazegraph-lego.jnl: the first run builds it from go-lego.owl (slow, needs the network). Copying one from another machine into $REPO_DIR/target/ skips that"
fi

echo
if [ "$fails" -gt 0 ]; then
  echo "$fails check(s) FAILED: fix them, then run this again."
  exit 1
fi
echo "Ready. Start the run with:"
echo "  cd $REPO_DIR"
echo "  nohup docker/run_pipeline.sh ${MODELS} > pipeline.log 2>&1 &"
echo "  tail -f pipeline.log"
