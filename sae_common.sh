# sae_common.sh -- shared by the issue #30 step scripts (gocamgen_sae_models.sh,
# commit_sae_models.sh, roundtrip_sae_models.sh, qc_sae_models.sh, collect_sae_reports.sh) and the Docker
# wrappers. Source it after setting REPO_DIR to this repo's absolute path.
# Needs only bash: no make, so it also works on a host that has just git and Docker.
#
# A run lives in $REPO_DIR/target_<DATE>/, as the Makefile's TARGET_DIR. Set
# SAE_TARGET_DIR (with DATE) to use another folder, e.g. in tests.

die()  { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
step() { echo; echo "=== $* ==="; }

# prov_value <file> <key>: the value of the last "key=value" line; nothing if absent.
prov_value() {
  [ -f "$1" ] || return 0
  sed -n "s/^$2=//p" "$1" | tail -n 1
}

# sae_latest_date <marker file name>: DATE of the newest run folder in $REPO_DIR whose
# marker file (a provenance file) has a "finished=" line. Fails if there is none.
sae_latest_date() {
  local marker=$1 f newest="" dir
  for f in "$REPO_DIR"/target_*/"$marker"; do
    [ -f "$f" ] || continue
    grep -q '^finished=' "$f" || continue
    if [ -z "$newest" ] || [ "$f" -nt "$newest" ]; then
      newest=$f
    fi
  done
  [ -n "$newest" ] || return 1
  dir=$(basename "$(dirname "$newest")")
  echo "${dir#target_}"
}

# sae_resolve_run <marker file name> <what must have run>: sets DATE (default: the
# newest run whose marker file says it finished) and TARGET_DIR.
sae_resolve_run() {
  local marker=$1 needed=$2
  if [ -z "${DATE:-}" ]; then
    [ -z "${SAE_TARGET_DIR:-}" ] || die "set DATE along with SAE_TARGET_DIR"
    DATE=$(sae_latest_date "$marker") \
      || die "no finished run in $REPO_DIR (no target_*/$marker with a finished= line). Run $needed first, or set DATE=YYYYMMDD."
    echo "Using the most recent finished run: DATE=$DATE (set DATE=... for another)"
  fi
  TARGET_DIR=${SAE_TARGET_DIR:-$REPO_DIR/target_$DATE}
}

# sae_require_current_gocamgen <export provenance> <gocamgen provenance>: die unless the
# GPAD -> TTL step finished, and for the export that is in the run folder now (the
# export can be re-run for the same DATE, e.g. with other selection settings; models_sae/
# is then from the earlier selection).
sae_require_current_gocamgen() {
  local export_prov=$1 gocamgen_prov=$2 exported converted_from
  [ -f "$gocamgen_prov" ] || die "no $gocamgen_prov: run gocamgen_sae_models.sh (docker/run_gocamgen.sh) for DATE=$DATE first"
  [ -n "$(prov_value "$gocamgen_prov" finished)" ] \
    || die "the GPAD -> TTL step for DATE=$DATE did not finish (no finished= line in $gocamgen_prov). Run gocamgen_sae_models.sh (docker/run_gocamgen.sh) first."
  exported=$(prov_value "$export_prov" finished)
  converted_from=$(prov_value "$gocamgen_prov" export_finished)
  [ -n "$exported" ] && [ "$exported" = "$converted_from" ] \
    || die "the GPAD export for DATE=$DATE was run again (finished ${exported:-never}) after the GPAD -> TTL step, which converted the export that finished ${converted_from:-at an unrecorded time}. Run gocamgen_sae_models.sh (docker/run_gocamgen.sh) again first."
}

# sae_default_jobs: sets JOBS when unset (the CPU count, at most 8) and checks it.
sae_default_jobs() {
  if [ -z "${JOBS:-}" ]; then
    JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
    if [ "$JOBS" -gt 8 ]; then
      JOBS=8
    fi
  fi
  case "$JOBS" in
    '' | *[!0-9]* | 0) die "JOBS must be a positive number, got '$JOBS'" ;;
  esac
}

# count_lines <file> [lines to skip]: 0 for a missing file.
count_lines() {
  [ -f "$1" ] || { echo 0; return 0; }
  awk -v skip="${2:-0}" 'NR > skip { n++ } END { print n + 0 }' "$1"
}

# count_status <results tsv> <status>: data rows whose 2nd column is that status.
count_status() {
  [ -f "$1" ] || { echo 0; return 0; }
  awk -F'\t' -v v="$2" 'NR > 1 && $2 == v { n++ } END { print n + 0 }' "$1"
}
