#!/usr/bin/env bash
#
# qc_sae_models.sh -- issue #30, QC step: run noctua-models' own QC queries over the
# regenerated SAE models (target_<DATE>/models_sae/) before they are committed.
#
# noctua-models keeps SPARQL checks in sparql/*.rq (disconnected individuals, edges
# reified more than once). Its check-models workflow runs them over every model changed
# by a push to master and opens an issue for each model with result rows its previous
# version did not have. A regenerated model has new individual IRIs, so every result
# row it has is new to that workflow. This step says which models have any, in advance.
#
# Usage:
#   ./qc_sae_models.sh                 (the most recent finished GPAD -> TTL run)
#   DATE=20261216 ./qc_sae_models.sh
# In Docker: docker/run_qc.sh (docker/run_pipeline.sh runs it after the GPAD -> TTL step)
#
# Result rows are reported, not treated as errors: the script exits 0 when the check
# ran. It takes a few minutes for 45,000 models with 8 jobs.
#
# Outputs in target_<DATE>/:
#   models_sae_qc_<DATE>.tsv        per converted model: Status (clean | rows | error)
#                                   and the number of result rows of each query
#   models_sae_qc_rows_<DATE>.tsv   the result rows (Model ID, Query, Result), and the
#                                   reason for each model that could not be checked
#   reports/                        refreshed
#
# Settings (environment variables):
#   DATE             run to check (default: the newest finished GPAD -> TTL run)
#   QC_QUERIES_DIR   folder of *.rq queries (default: sparql/ next to the models dir
#                    of the run, i.e. the noctua-models checkout's own queries)
#   JOBS             worker processes (default: the CPU count, at most 8)
#   PYTHON           default: python3 (needs rdflib)

set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
cd "$REPO_DIR"
# shellcheck source=sae_common.sh
. "$REPO_DIR/sae_common.sh"

[ $# -eq 0 ] || die "usage: [DATE=YYYYMMDD] $0   (no arguments; see the header for settings)"

sae_resolve_run gocamgen_provenance.txt "gocamgen_sae_models.sh (docker/run_gocamgen.sh)"

PROVENANCE="$TARGET_DIR/sae_gpad_export_provenance.txt"
GPROV="$TARGET_DIR/gocamgen_provenance.txt"
RESULTS="$TARGET_DIR/gocamgen_results_$DATE.tsv"
MODELS_SAE="$TARGET_DIR/models_sae"
REPORT="$TARGET_DIR/models_sae_qc_$DATE.tsv"
DETAILS="$TARGET_DIR/models_sae_qc_rows_$DATE.tsv"
PYTHON=${PYTHON:-python3}

step "Checking preconditions"
sae_require_current_gocamgen "$PROVENANCE" "$GPROV"
[ -d "$MODELS_SAE" ] || die "no $MODELS_SAE"
[ -s "$RESULTS" ] || die "no $RESULTS"
sae_default_jobs
if [ -z "${QC_QUERIES_DIR:-}" ]; then
  MODELS_DIR=$(prov_value "$PROVENANCE" models_dir)
  [ -n "$MODELS_DIR" ] || die "no models_dir in $PROVENANCE (set QC_QUERIES_DIR to the folder of *.rq queries)"
  QC_QUERIES_DIR="$(dirname "$MODELS_DIR")/sparql"
fi
[ -d "$QC_QUERIES_DIR" ] \
  || die "no QC queries folder $QC_QUERIES_DIR (noctua-models keeps them in sparql/, next to models/). Set QC_QUERIES_DIR to a folder of *.rq files."
QC_QUERIES_DIR=$(cd "$QC_QUERIES_DIR" && pwd -P)
n_rq=$(find "$QC_QUERIES_DIR" -maxdepth 1 -name '*.rq' | wc -l | tr -d ' ')
[ "$n_rq" -gt 0 ] || die "no *.rq files in $QC_QUERIES_DIR (noctua-models keeps them in sparql/). Set QC_QUERIES_DIR."
n_converted=$(count_status "$RESULTS" converted)
[ "$n_converted" -gt 0 ] || die "no converted models in $RESULTS"
echo "Regenerated models to check: $n_converted"
echo "QC queries: $n_rq in $QC_QUERIES_DIR"

step "Running the QC queries over the regenerated models ($JOBS jobs)"
ids="$TARGET_DIR/.qc_ids"
awk -F'\t' 'NR > 1 && $2 == "converted" { print $1 }' "$RESULTS" > "$ids"
rm -f "$REPORT" "$DETAILS"
"$PYTHON" "$REPO_DIR/src/gocam_unwinder/model_qc.py" \
  --models "$MODELS_SAE" --queries "$QC_QUERIES_DIR" --ids "$ids" \
  --report "$REPORT.tmp" --details "$DETAILS.tmp" --jobs "$JOBS"
rm -f "$ids"
mv "$DETAILS.tmp" "$DETAILS"
mv "$REPORT.tmp" "$REPORT"

DATE="$DATE" SAE_TARGET_DIR="$TARGET_DIR" "$REPO_DIR/collect_sae_reports.sh" > /dev/null \
  || warn "could not refresh $TARGET_DIR/reports/ (run ./collect_sae_reports.sh to see why)"

step "Summary"
n_rows=$(count_status "$REPORT" rows)
n_error=$(count_status "$REPORT" error)
echo "Per model:      $REPORT"
echo "Result rows:    $DETAILS"
echo "Reports folder: $TARGET_DIR/reports/"
if [ "$n_rows" -gt 0 ]; then
  echo "$n_rows model(s) have result rows: noctua-models' check-models workflow would open an"
  echo "issue for each once they are on master. They are listed in $DETAILS"
fi
if [ "$n_error" -gt 0 ]; then
  warn "$n_error model(s) could not be checked; the reasons are the 'error' rows of $DETAILS"
fi
if [ "$n_rows" -eq 0 ] && [ "$n_error" -eq 0 ]; then
  echo "No regenerated model has result rows from any query."
fi
