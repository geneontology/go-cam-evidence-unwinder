#!/usr/bin/env bash
#
# collect_sae_reports.sh -- issue #30: gather a run's reports into target_<DATE>/reports/
# and write reports/SUMMARY.txt (counts per step, and what each file is).
#
# Usage:
#   ./collect_sae_reports.sh              (the most recent finished export)
#   DATE=20261216 ./collect_sae_reports.sh
#
# Called at the end of export_sae_gpads.sh, gocamgen_sae_models.sh,
# roundtrip_sae_models.sh and commit_sae_models.sh, so the folder is right after any
# of them. Safe to run by hand at any time: it copies the reports that exist, removes
# its copy of one that no longer does, and never touches the originals. A step that
# has not run yet is shown as "not run". Needs only bash (no make, no Python).

set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
cd "$REPO_DIR"
# shellcheck source=sae_common.sh
. "$REPO_DIR/sae_common.sh"

sae_resolve_run sae_gpad_export_provenance.txt "export_sae_gpads.sh (docker/run_sae.sh)" > /dev/null
[ -d "$TARGET_DIR" ] || die "no run folder $TARGET_DIR (is DATE=$DATE right?)"
TARGET_ABS=$(cd "$TARGET_DIR" && pwd -P)
REPORTS="$TARGET_DIR/reports"
mkdir -p "$REPORTS"

# name<TAB>description. Order = order in SUMMARY.txt.
# read -d '' returns non-zero at end of input, hence || true.
IFS= read -r -d '' FILES <<EOF || true
noctua_models_graph_counts_$DATE.tsv	Step 1. Stats per model: standard / non-standard annotation counts, MF-causal->MF links (col 7), all MF->MF links (col 8), state, groups
models_split_criteria_failures_$DATE.tsv	Step 1. Every edge that fails a standard-annotation check, with the check
remainders_report_$DATE.tsv	Step 1. Non-standard annotations sorted into triage buckets
title_changes.tsv	Step 1. Models whose title was changed for the reports (line breaks, several titles)
sae_models_$DATE.tsv	Step 1. The models selected for re-ingest, with the reason
sae_excluded_$DATE.tsv	Step 1. The models not selected, with the reason
sae_model_ids_$DATE.txt	Step 1. IDs of the selected models, one per line
sae_model_titles.tsv	Step 1. Model ID -> title for the selected models
sae_model_title_changes.tsv	Step 1. title_changes.tsv rows of the selected models
sae_gpad_missing_$DATE.txt	Step 1. Selected models minerva exported no GPAD for (left as they are)
sae_gpad_header_only_$DATE.txt	Step 1. Selected models whose GPAD has no annotations (left as they are)
sae_gpad_export_provenance.txt	Step 1. Inputs and settings: noctua-models / minerva / unwinder commits
non_std_pass.log	Step 1. Output of the report pass
gocamgen_results_$DATE.tsv	Step 2. GPAD -> TTL result per selected model: converted, incomplete, failed, no_annotations
gocamgen_failures_$DATE.tsv	Step 2. The rows of the results that are not "converted" (these models are left as they are)
gocamgen_provenance.txt	Step 2. Inputs and settings: ontobio commit, ontologies, jobs
gocamgen.log	Step 2. Output of the conversion
gpad_roundtrip_diff_$DATE.tsv	Optional check. Per converted model: is the GPAD exported from the new TTL the same as the original GPAD
gpad_roundtrip_diff_details_$DATE.txt	Optional check. The differing GPAD lines (< original, > new)
EOF

copied=""
while IFS=$'\t' read -r name description; do
  [ -n "$name" ] || continue
  if [ -f "$TARGET_DIR/$name" ]; then
    cp -p "$TARGET_DIR/$name" "$REPORTS/$name"
    copied="$copied$name"$'\t'"$description"$'\n'
  else
    rm -f "$REPORTS/$name"
  fi
done <<< "$FILES"

# ---------------------------------------------------------------- counts
value() { prov_value "$@"; }
lines() { # lines <file> [header lines to skip]
  if [ -f "$1" ]; then
    awk -v skip="${2:-0}" 'NR > skip { n++ } END { print n + 0 }' "$1"
  else
    echo "-"
  fi
}
count_col() { # count_col <file> <column> <value>: data rows with that value
  if [ -f "$1" ]; then
    awk -F'\t' -v c="$2" -v v="$3" 'NR > 1 && $c == v { n++ } END { print n + 0 }' "$1"
  else
    echo "-"
  fi
}
count_files() { # count_files <dir> <glob>
  if [ -d "$1" ]; then
    find "$1" -maxdepth 1 -name "$2" | wc -l | tr -d ' '
  else
    echo "-"
  fi
}

PROV="$TARGET_DIR/sae_gpad_export_provenance.txt"
GPROV="$TARGET_DIR/gocamgen_provenance.txt"
RESULTS="$TARGET_DIR/gocamgen_results_$DATE.tsv"
ROUNDTRIP="$TARGET_DIR/gpad_roundtrip_diff_$DATE.tsv"

if [ -n "$(value "$PROV" finished)" ]; then
  step1="finished $(value "$PROV" finished)"
elif [ -f "$PROV" ]; then
  step1="NOT FINISHED (started $(value "$PROV" started)): run it again, it picks up where it stopped"
else
  step1="not run"
fi
if [ -n "$(value "$GPROV" finished)" ]; then
  step2="finished $(value "$GPROV" finished)"
else
  step2="not run (./gocamgen_sae_models.sh, or docker/run_gocamgen.sh)"
fi
if [ -f "$ROUNDTRIP" ]; then
  roundtrip="done"
else
  roundtrip="not run (optional: ./roundtrip_sae_models.sh, or docker/run_roundtrip.sh)"
fi
if [ -n "$(value "$GPROV" committed_branch)" ]; then
  step3="branch $(value "$GPROV" committed_branch) @ $(value "$GPROV" committed_commit) in $(value "$PROV" models_dir)"
elif [ -n "$(value "$GPROV" finished)" ]; then
  step3="not run: ./commit_sae_models.sh"
else
  step3="not run (needs step 2)"
fi

{
  echo "SAE re-ingest run $DATE (issue #30)"
  echo "Run folder: $TARGET_ABS"
  echo "Summary written: $(date '+%Y-%m-%dT%H:%M:%S%z')"
  echo
  echo "Inputs"
  echo "  noctua-models:  $(value "$PROV" models_dir) @ $(value "$PROV" models_commit) ($(value "$PROV" models_branch))"
  echo "  minerva:        $(value "$PROV" minerva_branch) @ $(value "$PROV" minerva_commit)"
  echo "  unwinder:       $(value "$PROV" unwinder_commit)"
  if [ -f "$GPROV" ]; then
    echo "  ontobio:        $(value "$GPROV" ontobio_branch) @ $(value "$GPROV" ontobio_commit)"
  else
    echo "  ontobio:        (step 2 not run yet)"
  fi
  echo
  echo "Step 1, reports and GPAD export: $step1"
  printf '  %-46s %s\n' \
    "Model files (.ttl) in noctua-models:" "$(value "$PROV" models_ttl_count)" \
    "Models in the stats report:" "$(lines "$TARGET_DIR/noctua_models_graph_counts_$DATE.tsv" 1)" \
    "Selected for re-ingest:" "$(lines "$TARGET_DIR/sae_model_ids_$DATE.txt")" \
    "Not selected:" "$(lines "$TARGET_DIR/sae_excluded_$DATE.tsv" 1)" \
    "Selected, GPAD exported (gpad_sae/):" "$(count_files "$TARGET_DIR/gpad_sae" '*.gpad')" \
    "Selected, no GPAD exported:" "$(lines "$TARGET_DIR/sae_gpad_missing_$DATE.txt")" \
    "Selected, GPAD without annotations:" "$(lines "$TARGET_DIR/sae_gpad_header_only_$DATE.txt")"
  echo
  echo "Step 2, GPAD -> TTL (ontobio gocamgen): $step2"
  printf '  %-46s %s\n' \
    "converted (models_sae/, goes to noctua-models):" "$(count_col "$RESULTS" 2 converted)" \
    "incomplete (models_sae_incomplete/, not used):" "$(count_col "$RESULTS" 2 incomplete)" \
    "failed (not used):" "$(count_col "$RESULTS" 2 failed)" \
    "no_annotations (not used):" "$(count_col "$RESULTS" 2 no_annotations)"
  echo "  Models that are not \"converted\" keep their original TTL; gocamgen_failures_$DATE.tsv says why."
  echo
  echo "Step 3, branch + commit in noctua-models: $step3"
  echo
  echo "Round-trip check (new TTL -> GPAD, compared with the original GPAD): $roundtrip"
  if [ -f "$ROUNDTRIP" ]; then
    printf '  %-46s %s\n' \
      "identical:" "$(count_col "$ROUNDTRIP" 2 identical)" \
      "different:" "$(count_col "$ROUNDTRIP" 2 different)" \
      "missing_roundtrip (no GPAD from the new TTL):" "$(count_col "$ROUNDTRIP" 2 missing_roundtrip)"
  fi
  echo
  echo "Files in this folder"
  if [ -n "$copied" ]; then
    printf '%s' "$copied" | awk -F'\t' '{ printf "  %s\n      %s\n", $1, $2 }'
  else
    echo "  (no reports yet)"
  fi
  if [ -f "$REPORTS/pr_body.md" ]; then
    printf '  %s\n      %s\n' "pr_body.md" "Step 3. Text for the noctua-models pull request"
  fi
} > "$REPORTS/SUMMARY.txt.tmp"
mv "$REPORTS/SUMMARY.txt.tmp" "$REPORTS/SUMMARY.txt"

echo "Reports: $TARGET_ABS/reports/ (start with SUMMARY.txt)"
