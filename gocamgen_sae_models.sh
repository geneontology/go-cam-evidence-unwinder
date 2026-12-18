#!/usr/bin/env bash
#
# gocamgen_sae_models.sh -- issue #30: turn the selected models' GPAD 2.0 exports
# (target_<DATE>/gpad_sae/, from export_sae_gpads.sh) back into GO-CAM TTLs with
# ontobio's gocamgen, one TTL per model, tagged annotation-editor-sae true and keeping
# each original model's model-level annotations (title, state, taxon, contributors,
# dates, comments). Each new model also gets one more model-level comment saying it
# went through this process (see MODEL_COMMENT below).
#
# Usage:
#   ./gocamgen_sae_models.sh                 (the most recent finished export)
#   DATE=20261216 ./gocamgen_sae_models.sh
# In Docker (no Python needed on the host): docker/run_gocamgen.sh
#
# Preconditions, checked before anything runs:
#   * export_sae_gpads.sh finished for this DATE (its provenance has a finished= line)
#     and left GPADs in gpad_sae/.
#   * ONTOBIO_DIR is an ontobio checkout whose bin/validate.py has the gpads2gocams
#     command (branch gocamgen-annotation-editor-sae).
#   * The models dir of the export still exists and, if it is a git checkout, is
#     still at the commit the GPADs were exported from: the original TTLs supply the
#     model-level annotations. ALLOW_MODELS_MOVED=1 skips the commit check.
#   * The python on PATH has ontobio's requirements (the Docker image does).
#
# Postconditions, checked after the conversion:
#   * Every GPAD in gpad_sae/ has a row in the results file.
#   * models_sae/ holds exactly the models whose status is "converted".
#   A model that is not "converted" is NOT an error of this script: it is listed in
#   gocamgen_failures_<DATE>.tsv and keeps its original TTL in noctua-models.
#
# Outputs in target_<DATE>/:
#   models_sae/<id>.ttl              the regenerated models (replaced on every run)
#   models_sae_incomplete/<id>.ttl   models gocamgen could only translate in part;
#                                    for inspection, never committed
#   gocamgen_results_<DATE>.tsv      Model ID, Status, Annotations, Detail per GPAD.
#                                    Status: converted | incomplete | failed |
#                                    no_annotations
#   gocamgen_failures_<DATE>.tsv     the rows that are not "converted"
#   gocamgen.log                     output of the conversion
#   gocamgen_provenance.txt          inputs and settings of the run
#   reports/                         refreshed (collect_sae_reports.sh)
#
# Settings (environment variables):
#   DATE                 run to convert (default: the newest finished export)
#   ONTOBIO_DIR          ontobio checkout (default: ../ontobio next to this repo)
#   ONTOBIO_BRANCH       branch expected there (default: gocamgen-annotation-editor-sae;
#                        another branch is a warning, not an error)
#   JOBS                 worker processes (default: the CPU count, at most 8). Each
#                        takes about 300 MB (2.3 GB in all with 8, measured).
#   PYTHON               python to run ontobio with (default: python3)
#   ALLOW_MODELS_MOVED=1 accept a noctua-models checkout at another commit
#   GO_JSON, RO_JSON     ontologies (default: go_current.json and ro_current.json in
#                        target_<DATE>/, downloaded by export_sae_gpads.sh)
#   MODEL_COMMENT        comment (rdfs:comment on the model) added to every new model,
#                        next to the comments it already had. Default: "Model derived
#                        from GPAD output as part of standard annotation/GO-CAM
#                        splitting. <MODEL_COMMENT_DATE>." Set it empty to add none.
#   MODEL_COMMENT_DATE   the date in the default comment, YYYY-MM-DD (default: today)

set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
cd "$REPO_DIR"
# shellcheck source=sae_common.sh
. "$REPO_DIR/sae_common.sh"

[ $# -eq 0 ] || die "usage: [DATE=YYYYMMDD] $0   (no arguments; see the header for settings)"

sae_resolve_run sae_gpad_export_provenance.txt "export_sae_gpads.sh (docker/run_sae.sh)"

PROVENANCE="$TARGET_DIR/sae_gpad_export_provenance.txt"
GPAD_DIR="$TARGET_DIR/gpad_sae"
OUT_DIR="$TARGET_DIR/models_sae"
OUT_TMP="$TARGET_DIR/models_sae.tmp"
INCOMPLETE_DIR="$TARGET_DIR/models_sae_incomplete"
RESULTS="$TARGET_DIR/gocamgen_results_$DATE.tsv"
FAILURES="$TARGET_DIR/gocamgen_failures_$DATE.tsv"
LOG="$TARGET_DIR/gocamgen.log"
GPROV="$TARGET_DIR/gocamgen_provenance.txt"

ONTOBIO_DIR=${ONTOBIO_DIR:-$REPO_DIR/../ontobio}
ONTOBIO_BRANCH=${ONTOBIO_BRANCH:-gocamgen-annotation-editor-sae}
PYTHON=${PYTHON:-python3}
GO_JSON=${GO_JSON:-$TARGET_DIR/go_current.json}
RO_JSON=${RO_JSON:-$TARGET_DIR/ro_current.json}

if [ -z "${MODEL_COMMENT+x}" ]; then
  MODEL_COMMENT_DATE=${MODEL_COMMENT_DATE:-$(date +%Y-%m-%d)}
  [[ $MODEL_COMMENT_DATE =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] \
    || die "MODEL_COMMENT_DATE must look like 2026-12-21, got '$MODEL_COMMENT_DATE'"
  MODEL_COMMENT="Model derived from GPAD output as part of standard annotation/GO-CAM splitting. $MODEL_COMMENT_DATE."
fi
case "$MODEL_COMMENT" in
  *$'\n'* | *$'\r'* | *$'\t'*) die "MODEL_COMMENT must be one line without tabs" ;;
esac
comment_args=()
if [ -n "$MODEL_COMMENT" ]; then
  comment_args=(--model_comment "$MODEL_COMMENT")
fi

if [ -z "${JOBS:-}" ]; then
  JOBS=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)
  if [ "$JOBS" -gt 8 ]; then
    JOBS=8
  fi
fi
case "$JOBS" in
  '' | *[!0-9]* | 0) die "JOBS must be a positive number, got '$JOBS'" ;;
esac

# ---------------------------------------------------------------- preconditions
step "Checking preconditions"

[ -f "$PROVENANCE" ] || die "no $PROVENANCE: run export_sae_gpads.sh (docker/run_sae.sh) for DATE=$DATE first"
[ -n "$(prov_value "$PROVENANCE" finished)" ] \
  || die "the GPAD export for DATE=$DATE did not finish (no finished= line in $PROVENANCE). Run it again: it picks up where it stopped."
[ -d "$GPAD_DIR" ] || die "no $GPAD_DIR"
n_gpad=$(find "$GPAD_DIR" -maxdepth 1 -name '*.gpad' | wc -l | tr -d ' ')
[ "$n_gpad" -gt 0 ] || die "no .gpad files in $GPAD_DIR"
echo "GPADs to convert: $n_gpad in $GPAD_DIR"

[ -d "$ONTOBIO_DIR" ] || die "no ontobio checkout at $ONTOBIO_DIR. Clone it next to this repo (git clone -b $ONTOBIO_BRANCH https://github.com/biolink/ontobio.git) or set ONTOBIO_DIR."
ONTOBIO_DIR=$(cd "$ONTOBIO_DIR" && pwd -P)
[ -f "$ONTOBIO_DIR/bin/validate.py" ] || die "$ONTOBIO_DIR is not an ontobio checkout (no bin/validate.py)"
grep -q 'def gpads2gocams' "$ONTOBIO_DIR/bin/validate.py" \
  || die "ontobio at $ONTOBIO_DIR has no gpads2gocams command. Is it on branch $ONTOBIO_BRANCH? (git -C $ONTOBIO_DIR checkout $ONTOBIO_BRANCH)"
if [ -n "$MODEL_COMMENT" ]; then
  grep -q -- '--model_comment' "$ONTOBIO_DIR/bin/validate.py" \
    || die "ontobio at $ONTOBIO_DIR is out of date: its gpads2gocams has no --model_comment option. Update it (git -C $ONTOBIO_DIR pull), or set MODEL_COMMENT= (empty) to add no comment to the models."
  echo "Comment added to every model: $MODEL_COMMENT"
else
  echo "No comment is added to the models (MODEL_COMMENT is empty)"
fi
ontobio_branch="not a git checkout"
ontobio_commit="not a git checkout"
if git -C "$ONTOBIO_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  ontobio_branch=$(git -C "$ONTOBIO_DIR" rev-parse --abbrev-ref HEAD)
  ontobio_commit=$(git -C "$ONTOBIO_DIR" rev-parse HEAD)
  [ "$ontobio_branch" = "$ONTOBIO_BRANCH" ] || warn "ontobio is on '$ontobio_branch', not $ONTOBIO_BRANCH"
  if [ -n "$(git -C "$ONTOBIO_DIR" status --porcelain --untracked-files=no)" ]; then
    warn "ontobio has uncommitted changes to tracked files"
    ontobio_commit="$ontobio_commit (plus uncommitted changes)"
  fi
fi
echo "ontobio: $ontobio_branch @ $ontobio_commit ($ONTOBIO_DIR)"

MODELS_DIR=$(prov_value "$PROVENANCE" models_dir)
models_commit=$(prov_value "$PROVENANCE" models_commit)
[ -n "$MODELS_DIR" ] || die "no models_dir in $PROVENANCE"
[ -d "$MODELS_DIR" ] || die "the models dir of the export is gone: $MODELS_DIR"
if [ "$models_commit" != "not a git checkout" ]; then
  current_commit=$(git -C "$MODELS_DIR" rev-parse HEAD 2>/dev/null) \
    || die "$MODELS_DIR was a git checkout during the export but is not one now"
  if [ "$current_commit" != "$models_commit" ]; then
    if [ -n "${ALLOW_MODELS_MOVED:-}" ]; then
      warn "noctua-models is at ${current_commit:0:10}, the GPADs are from ${models_commit:0:10}; going on (ALLOW_MODELS_MOVED)"
    else
      die "noctua-models is at ${current_commit:0:10}, but the GPADs were exported from ${models_commit:0:10}. Check that commit out again (git -C $MODELS_DIR checkout $models_commit), re-run the export, or set ALLOW_MODELS_MOVED=1."
    fi
  fi
fi
echo "Original models: $MODELS_DIR @ $models_commit"

command -v "$PYTHON" >/dev/null || die "$PYTHON not found on PATH"

# Normally there already: export_sae_gpads.sh downloads both with the run's other inputs.
if [ ! -s "$GO_JSON" ] || [ ! -s "$RO_JSON" ]; then
  echo "Downloading the missing ontology file(s)"
  # The Makefile's rules are on $(TARGET_DIR)/<name>, which is relative
  # (target_<DATE>) unless TARGET_DIR is given: ask for the files by that name.
  make_vars=(DATE="$DATE")
  make_dir="target_$DATE"
  if [ -n "${SAE_TARGET_DIR:-}" ]; then
    make_vars+=(TARGET_DIR="$SAE_TARGET_DIR")
    make_dir=$SAE_TARGET_DIR
  fi
  make_targets=()
  if [ ! -s "$GO_JSON" ]; then
    [ "$GO_JSON" = "$TARGET_DIR/go_current.json" ] || die "GO_JSON not found: $GO_JSON"
    make_targets+=("$make_dir/go_current.json")
  fi
  if [ ! -s "$RO_JSON" ]; then
    [ "$RO_JSON" = "$TARGET_DIR/ro_current.json" ] || die "RO_JSON not found: $RO_JSON"
    make_targets+=("$make_dir/ro_current.json")
  fi
  make "${make_vars[@]}" "${make_targets[@]}"
  [ -s "$GO_JSON" ] && [ -s "$RO_JSON" ] || die "could not download $GO_JSON / $RO_JSON"
fi
echo "Ontologies: $GO_JSON, $RO_JSON"

# ---------------------------------------------------------------- convert
step "Converting $n_gpad GPADs to GO-CAM TTLs with ontobio gocamgen ($JOBS jobs)"
echo "Full output: $LOG"

rm -rf "$OUT_TMP" "$INCOMPLETE_DIR"
mkdir -p "$OUT_TMP" "$INCOMPLETE_DIR"
was_committed=$(prov_value "$GPROV" committed_branch)
[ -z "$was_committed" ] \
  || warn "this run was already committed to noctua-models (branch $was_committed). Converting again does not change that branch; the record of it in $GPROV is replaced."
rm -f "$RESULTS" "$FAILURES" "$GPROV"
started=$(date '+%Y-%m-%dT%H:%M:%S%z')

# The log gets everything; the terminal gets the progress lines and errors, not the
# per-annotation warnings gocamgen logs (tens of thousands on the full corpus).
set +e
PYTHONUNBUFFERED=1 PYTHONPATH="$ONTOBIO_DIR${PYTHONPATH:+:$PYTHONPATH}" \
  "$PYTHON" "$ONTOBIO_DIR/bin/validate.py" gpads2gocams \
    --gpad_dir "$GPAD_DIR" \
    --model_annotations_dir "$MODELS_DIR" \
    --target "$OUT_TMP" \
    --incomplete_dir "$INCOMPLETE_DIR" \
    --report "$RESULTS" \
    --jobs "$JOBS" \
    ${comment_args[@]+"${comment_args[@]}"} \
    -o "$GO_JSON" -o "$RO_JSON" 2>&1 \
  | tee "$LOG" \
  | grep --line-buffered -E '^(Loading ontologies|Converting [0-9]+ GPAD|[0-9]+/[0-9]+ models|Done:|Error|Usage:|Traceback)'
convert_status=${PIPESTATUS[0]}
set -e

if [ "$convert_status" -ne 0 ]; then
  tail -n 15 "$LOG" >&2 || true
  if [ -s "$RESULTS" ]; then
    die "the conversion failed (exit $convert_status): its last lines are above, the rest in $LOG. Per-model results: $RESULTS. $OUT_DIR was not updated."
  fi
  die "the conversion failed (exit $convert_status): its last lines are above, the rest in $LOG. $OUT_DIR was not updated."
fi

# ---------------------------------------------------------------- postconditions
[ -s "$RESULTS" ] || die "no results file written: $RESULTS"
n_rows=$(count_lines "$RESULTS" 1)
[ "$n_rows" -eq "$n_gpad" ] || die "$n_gpad GPADs but $n_rows rows in $RESULTS"

converted_ids="$TARGET_DIR/.gocamgen_converted_ids"
written_ids="$TARGET_DIR/.gocamgen_written_ids"
awk -F'\t' 'NR > 1 && $2 == "converted" { print $1 }' "$RESULTS" | LC_ALL=C sort > "$converted_ids"
(cd "$OUT_TMP" && find . -maxdepth 1 -name '*.ttl' | sed 's#^\./##; s#\.ttl$##') | LC_ALL=C sort > "$written_ids"
if ! cmp -s "$converted_ids" "$written_ids"; then
  # awk reads to the end: `head` would close the pipe early and fail it (pipefail).
  examples=$(LC_ALL=C comm -3 "$converted_ids" "$written_ids" | awk 'NR <= 5' | tr '\t\n' '  ')
  rm -f "$converted_ids" "$written_ids"
  die "the TTLs written do not match the models reported as converted (e.g. $examples). $OUT_DIR was not updated; $OUT_TMP has what was written."
fi
rm -f "$converted_ids" "$written_ids"

rm -rf "$OUT_DIR"
mv "$OUT_TMP" "$OUT_DIR"
# The QC-query reports (qc_sae_models.sh) were about the models just replaced.
rm -f "$TARGET_DIR/models_sae_qc_$DATE.tsv" "$TARGET_DIR/models_sae_qc_rows_$DATE.tsv"
rm -f "$OUT_DIR/gocamgen_results.tsv"

awk -F'\t' 'NR == 1 || $2 != "converted"' "$RESULTS" > "$FAILURES"

n_converted=$(count_status "$RESULTS" converted)
n_incomplete=$(count_status "$RESULTS" incomplete)
n_failed=$(count_status "$RESULTS" failed)
n_no_annot=$(count_status "$RESULTS" no_annotations)

cat > "$GPROV" <<EOF
date=$DATE
started=$started
ontobio_dir=$ONTOBIO_DIR
ontobio_branch=$ontobio_branch
ontobio_commit=$ontobio_commit
unwinder_commit=$(git -C "$REPO_DIR" rev-parse HEAD 2>/dev/null || echo unknown)
export_finished=$(prov_value "$PROVENANCE" finished)
models_dir=$MODELS_DIR
models_commit=$models_commit
go_json=$GO_JSON
ro_json=$RO_JSON
jobs=$JOBS
model_comment=$MODEL_COMMENT
gpads=$n_gpad
converted=$n_converted
incomplete=$n_incomplete
failed=$n_failed
no_annotations=$n_no_annot
finished=$(date '+%Y-%m-%dT%H:%M:%S%z')
EOF

DATE="$DATE" SAE_TARGET_DIR="$TARGET_DIR" "$REPO_DIR/collect_sae_reports.sh" > /dev/null \
  || warn "could not refresh $TARGET_DIR/reports/ (run ./collect_sae_reports.sh to see why)"

# ---------------------------------------------------------------- summary
step "Summary"
printf '  %7d  %s\n' \
  "$n_converted" "converted       -> $OUT_DIR/" \
  "$n_incomplete" "incomplete      -> $INCOMPLETE_DIR/ (translated in part; not used)" \
  "$n_failed" "failed" \
  "$n_no_annot" "no_annotations  (GPAD without annotation lines)"
echo "Results per model:  $RESULTS"
echo "Not converted:      $FAILURES (these models keep their original TTL)"
echo "Provenance:         $GPROV"
echo "Reports folder:     $TARGET_DIR/reports/ (start with SUMMARY.txt)"
if [ -f "$TARGET_DIR/reports/FILTERS.txt" ]; then
  step "Every filter so far ($TARGET_DIR/reports/FILTERS.txt)"
  cat "$TARGET_DIR/reports/FILTERS.txt"
  echo
fi
if [ "$n_failed" -gt 0 ] || [ "$n_incomplete" -gt 0 ]; then
  echo "Most common reasons a model was not converted:"
  awk -F'\t' 'NR > 1 && ($2 == "failed" || $2 == "incomplete") {
      d = $4; gsub(/[A-Za-z_]+:[A-Za-z0-9_:.-]+/, "<id>", d); n[$2 ": " substr(d, 1, 110)]++
    } END { for (k in n) printf "  %7d  %s\n", n[k], k }' "$RESULTS" | sort -rn | awk 'NR <= 5'
fi
echo
echo "Next, on the machine with your git identity (not in Docker), put the $n_converted"
echo "converted models on a new branch of noctua-models and commit them:"
echo
echo "  DATE=$DATE $REPO_DIR/commit_sae_models.sh --dry-run    # shows what it would do"
echo "  DATE=$DATE $REPO_DIR/commit_sae_models.sh"
echo
echo "Before that, noctua-models' own QC queries over the new models (a few minutes;"
echo "docker/run_pipeline.sh runs it next):"
echo "  DATE=$DATE $REPO_DIR/qc_sae_models.sh                  (in Docker: docker/run_qc.sh)"
echo
echo "Optional check first (re-exports GPAD from the new TTLs and compares; slow):"
echo "  DATE=$DATE $REPO_DIR/roundtrip_sae_models.sh           (in Docker: docker/run_roundtrip.sh)"
