#!/usr/bin/env bash
#
# collect_sae_reports.sh -- issue #30: gather a run's reports into target_<DATE>/reports/
# and write reports/SUMMARY.txt (counts per step, and what each file is) and
# reports/FILTERS.txt (every filter of the run in order, from the model files in
# noctua-models to the committed models, with how many models each one stopped).
#
# Usage:
#   ./collect_sae_reports.sh              (the most recent finished export)
#   DATE=20261216 ./collect_sae_reports.sh
#
# Called at the end of export_sae_gpads.sh, gocamgen_sae_models.sh, qc_sae_models.sh,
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
report_pass_skipped_$DATE.tsv	Step 1. Model files the report pass did not analyse (so never selected), with the reason: file-name prefix, skip list, modelstate "delete"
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
models_sae_qc_$DATE.tsv	QC check. Per regenerated model: clean, rows or error, and the number of result rows of each noctua-models QC query (sparql/*.rq)
models_sae_qc_rows_$DATE.tsv	QC check. The result rows, per model and query; and why a model could not be checked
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
QC="$TARGET_DIR/models_sae_qc_$DATE.tsv"

if [ -f "$QC" ]; then
  qc="done"
else
  qc="not run (./qc_sae_models.sh, or docker/run_qc.sh)"
fi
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

# ---------------------------------------------------------------- FILTERS.txt
SKIPPED="$TARGET_DIR/report_pass_skipped_$DATE.tsv"
STATS="$TARGET_DIR/noctua_models_graph_counts_$DATE.tsv"
SEL_TSV="$TARGET_DIR/sae_models_$DATE.tsv"
EXC_TSV="$TARGET_DIR/sae_excluded_$DATE.tsv"

row() { # row <label, with its indent> <count>
  printf '%-76s %7s\n' "$1" "$2"
}
count_named() { # count_named <file> <column name> <value>: data rows whose column is
  # <value> or starts with "<value>:"; "-" when there is no such file
  if [ -f "$1" ]; then
    awk -F'\t' -v name="$2" -v v="$3" '
      NR == 1 { for (i = 1; i <= NF; i++) if ($i == name) c = i; next }
      c && ($c == v || index($c, v ":") == 1) { n++ }
      END { print n + 0 }' "$1"
  else
    echo "-"
  fi
}
tally() { # tally <file> <column name> [prefix]: "value<TAB>count" for each distinct
  # value of the column, most frequent first. With a prefix: only cells starting
  # with it, and each |-separated part of the rest is counted.
  [ -f "$1" ] || return 0
  awk -F'\t' -v name="$2" -v prefix="${3:-}" '
    NR == 1 { for (i = 1; i <= NF; i++) if ($i == name) c = i; next }
    !c { next }
    prefix == "" { n[$c]++; next }
    index($c, prefix) == 1 { m = split(substr($c, length(prefix) + 1), parts, "|")
                             for (i = 1; i <= m; i++) n[parts[i]]++ }
    END { for (k in n) printf "%s\t%d\n", k, n[k] }' "$1" | LC_ALL=C sort -t "$(printf '\t')" -k2,2nr -k1,1
}
tally_rows() { # tally_rows <indent>: format tally output read from stdin
  local value n
  while IFS=$'\t' read -r value n; do
    row "$1${value:-(none)}" "$n"
  done
}
is_number() { case "$1" in '' | *[!0-9]*) return 1 ;; esac; }
group_list() { # group_list <provenance key>: "MGI,SGD" -> "MGI, SGD"; "(none)" when empty
  value "$PROV" "$1" | awk -F',' '{
    out = ""
    for (i = 1; i <= NF; i++) { g = $i; gsub(/^[ \t]+|[ \t]+$/, "", g); if (g != "") out = out (out == "" ? "" : ", ") g }
  } END { print (out == "" ? "(none)" : out) }'
}

write_filters() {
  local total n_stats n_skipped prefixes prefix skip_list diff reason label n_sel n_converted n_committed

  echo "What happened to every model file of run $DATE, filter by filter (issue #30)"
  echo "Each filter shows how many models it stopped; \"=\" lines are what went on to the next one."
  echo "To see what happened to one model:  grep -r <model-id> $TARGET_ABS/reports/"
  echo
  total=$(value "$PROV" models_ttl_count)
  row "Model files (.ttl) in noctua-models" "${total:--}"
  echo

  echo "Filter 1. Report pass (make non_std, gocam_ttl.py): model files it does not analyse."
  echo "They get no row in the stats report, so they can never be selected."
  n_stats=$(lines "$STATS" 1)
  if [ -f "$SKIPPED" ]; then
    echo "Listed in report_pass_skipped_$DATE.tsv"
    prefixes=$(value "$PROV" skip_prefixes)
    if [ -z "$prefixes" ]; then   # an export that did not record them: those that stopped something
      prefixes=$(awk -F'\t' 'NR > 1 && $2 == "skip_prefix" && !seen[$3]++ { printf "%s ", $3 }' "$SKIPPED")
    fi
    for prefix in $prefixes; do
      row "    file name starts with $prefix" \
        "$(awk -F'\t' -v p="$prefix" 'NR > 1 && $2 == "skip_prefix" && $3 == p { n++ } END { print n + 0 }' "$SKIPPED")"
    done
    skip_list=$(value "$PROV" skip_list)
    row "    in SKIP_LIST (${skip_list:-not set})" "$(count_named "$SKIPPED" Reason skip_list)"
    row '    modelstate "delete"' "$(count_named "$SKIPPED" Reason modelstate_delete)"
    tally "$SKIPPED" Reason | while IFS=$'\t' read -r reason n; do
      case "$reason" in
        skip_prefix | skip_list | modelstate_delete) ;;
        *) row "    $reason" "$n" ;;
      esac
    done
    row "  = models in the stats report" "$n_stats"
    n_skipped=$(lines "$SKIPPED" 1)
    if is_number "$total" && is_number "$n_stats"; then
      diff=$((total - n_stats - n_skipped))
      if [ "$diff" -gt 0 ]; then
        echo "NOTE: $diff model files unaccounted for: in neither the stats report nor report_pass_skipped_$DATE.tsv."
      elif [ "$diff" -lt 0 ]; then
        echo "NOTE: the stats report and report_pass_skipped_$DATE.tsv list $((-diff)) more models than there are model files."
      fi
    fi
  else
    if is_number "$total" && is_number "$n_stats"; then
      echo "    $((total - n_stats)) model files are not in the stats report; this run did not record why"
      echo "    (its report pass ran before report_pass_skipped_$DATE.tsv existed; run step 1 again to get it)."
    else
      echo "    not recorded for this run (no report_pass_skipped_$DATE.tsv)."
    fi
    row "  = models in the stats report" "$n_stats"
  fi
  echo

  echo "Filter 2. SAE selection (export_sae_gpads.sh), from the stats report."
  echo "It goes by the groups on the model (the stats report's Groups column) and these lists:"
  echo "    SAE_GROUPS: $(group_list sae_groups)"
  echo "        the groups whose models are re-ingested; a model needs at least one of them"
  echo "    ALLOWED_EXTRA_GROUPS: $(group_list allowed_extra_groups)"
  echo "        may be on a model next to an SAE group; a model with only these is not selected"
  echo "    MF_CAUSAL_EXEMPT_GROUPS: $(group_list mf_causal_exempt_groups)"
  echo "        a model whose SAE groups are all in this list is selected whatever its MF-causal->MF count"
  echo "    Any other group on a model excludes it."
  echo "Not selected, listed in sae_excluded_$DATE.tsv:"
  row "    a group outside SAE_GROUPS and ALLOWED_EXTRA_GROUPS (group_not_allowed)" \
    "$(count_named "$EXC_TSV" Reason group_not_allowed)"
  if [ -n "$(tally "$EXC_TSV" Reason group_not_allowed:)" ]; then
    echo "        by the group that is not allowed (a model can have several):"
    tally "$EXC_TSV" Reason group_not_allowed: | tally_rows "            "
  fi
  row "    no group on the model (no_groups)" "$(count_named "$EXC_TSV" Reason no_groups)"
  row "    no SAE group, e.g. only GO Central (no_sae_group)" "$(count_named "$EXC_TSV" Reason no_sae_group)"
  row "    MF-causal->MF links and no exemption (mf_causal_nonzero)" "$(count_named "$EXC_TSV" Reason mf_causal_nonzero)"
  tally "$EXC_TSV" Reason | awk -F'\t' -v OFS='\t' '{ sub(/:.*/, "", $1); n[$1] += $2 } END { for (k in n) print k, n[k] }' \
    | LC_ALL=C sort | while IFS=$'\t' read -r reason n; do
      case "$reason" in
        group_not_allowed | no_groups | no_sae_group | mf_causal_nonzero) ;;
        *) row "    $reason" "$n" ;;
      esac
    done
  n_sel=$(lines "$TARGET_DIR/sae_model_ids_$DATE.txt")
  row "  = selected for re-ingest" "$n_sel"
  if [ -f "$SEL_TSV" ]; then
    row "        0 MF-causal->MF links (mf_causal_zero)" "$(count_named "$SEL_TSV" Selection mf_causal_zero)"
    row "        exempt group, any MF-causal->MF count (mf_causal_exempt_group)" \
      "$(count_named "$SEL_TSV" Selection mf_causal_exempt_group)"
    echo "        by the groups on the model:"
    tally "$SEL_TSV" Groups | tally_rows "            "
  fi
  echo

  echo "Filter 3. GPAD export (minerva), for the selected models."
  row "    no GPAD exported by minerva (sae_gpad_missing_$DATE.txt)" "$(lines "$TARGET_DIR/sae_gpad_missing_$DATE.txt")"
  row "  = GPADs handed to step 2 (gpad_sae/)" "$(count_files "$TARGET_DIR/gpad_sae" '*.gpad')"
  row "        of them without annotations (sae_gpad_header_only_$DATE.txt)" \
    "$(lines "$TARGET_DIR/sae_gpad_header_only_$DATE.txt")"
  echo

  if [ -f "$RESULTS" ]; then
    echo "Filter 4. GPAD -> TTL (ontobio gocamgen)."
    echo "Not regenerated, listed in gocamgen_failures_$DATE.tsv; these models keep their original TTL:"
    row "    GPAD without annotations (no_annotations)" "$(count_col "$RESULTS" 2 no_annotations)"
    row "    translated only in part (incomplete)" "$(count_col "$RESULTS" 2 incomplete)"
    row "    conversion failed (failed)" "$(count_col "$RESULTS" 2 failed)"
    n_converted=$(count_col "$RESULTS" 2 converted)
    row "  = regenerated models (models_sae/)" "$n_converted"
  else
    echo "Filter 4. GPAD -> TTL (ontobio gocamgen): not run yet"
  fi
  echo

  if [ -n "$(value "$GPROV" committed_branch)" ]; then
    echo "Commit to noctua-models: branch $(value "$GPROV" committed_branch) @ $(value "$GPROV" committed_commit)"
    n_committed=$(value "$GPROV" committed_files)
    if is_number "${n_converted:-}" && is_number "$n_committed"; then
      row "    regenerated models identical to the existing file" "$((n_converted - n_committed))"
    fi
    row "  = model files changed in the commit" "${n_committed:--}"
  else
    echo "Commit to noctua-models: not run yet"
  fi
}
write_filters > "$REPORTS/FILTERS.txt.tmp"
mv "$REPORTS/FILTERS.txt.tmp" "$REPORTS/FILTERS.txt"

{
  echo "SAE re-ingest run $DATE (issue #30)"
  echo "Run folder: $TARGET_ABS"
  echo "Summary written: $(date '+%Y-%m-%dT%H:%M:%S%z')"
  echo "Every filter of the run, with how many models each one stopped: FILTERS.txt"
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
  echo "QC queries of noctua-models (sparql/*.rq) on the regenerated models: $qc"
  if [ -f "$QC" ]; then
    printf '  %-46s %s\n' \
      "clean (no result rows):" "$(count_col "$QC" 2 clean)" \
      "rows (noctua-models would open an issue):" "$(count_col "$QC" 2 rows)" \
      "error (could not be checked):" "$(count_col "$QC" 2 error)"
    echo "  Models with result rows, per query (the rows are in models_sae_qc_rows_$DATE.tsv):"
    # One column per query, from the 3rd on; its name is the header.
    awk -F'\t' 'NR == 1 { for (i = 3; i <= NF; i++) name[i] = $i; cols = NF; next }
                { for (i = 3; i <= cols; i++) if ($i + 0 > 0) n[i]++ }
                END { for (i = 3; i <= cols; i++) printf "    %-44s %d\n", name[i], n[i] }' "$QC"
  fi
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
  printf '  %s\n      %s\n' "FILTERS.txt" "All steps. Every filter in order, from the model files to the committed models, with counts"
  if [ -f "$REPORTS/pr_body.md" ]; then
    printf '  %s\n      %s\n' "pr_body.md" "Step 3. Text for the noctua-models pull request"
  fi
} > "$REPORTS/SUMMARY.txt.tmp"
mv "$REPORTS/SUMMARY.txt.tmp" "$REPORTS/SUMMARY.txt"

echo "Reports: $TARGET_ABS/reports/ (start with SUMMARY.txt)"
