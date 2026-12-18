#!/usr/bin/env bash
#
# export_sae_gpads.sh -- issue #30, points 2 and 3: find the models that will be
# re-ingested as standard-annotation (SAE) models and isolate their GPAD 2.0 exports.
#
# Usage:
#   ./export_sae_gpads.sh /path/to/noctua-models/models
#
# Steps (each one is an existing make target, so a re-run the same day picks up
# where an interrupted run stopped):
#   1. make non_std           stats report: MF-causal->MF Edges, Model State, Groups;
#                             title_changes.tsv: titles changed for the report
#   2. make gpad_export_full  load EVERY model into one Blazegraph journal, then
#                             export one <model-id>.gpad per model (minerva dev)
#   3. (this script)          select the SAE models from the stats report and copy
#                             their GPADs to $TARGET_DIR/gpad_sae/
#
# Filters before the selection: the report pass (step 1) skips model files whose
# name starts with one of the Makefile's SKIP_PREFIXES (SYNGO, R-HSA, YeastPathways),
# those in SKIP_LIST, and models with modelstate "delete". They are listed, with the
# reason, in report_pass_skipped_<DATE>.tsv and have no row in the stats report.
# reports/FILTERS.txt shows every filter of the run in order, with counts; it is
# printed at the end of this script.
#
# Selection (issue #30, point 2; models with modelstate "delete" are never in the
# stats report, so they are never selected):
#   * Every group on the model is in SAE_GROUPS or ALLOWED_EXTRA_GROUPS, and at least
#     one is in SAE_GROUPS. A model with no groups, or only GO Central, is excluded.
#   * "MF-causal->MF Edges" is 0. That column counts explicit causal MF->MF edges and
#     implicit has_output/has_input (and small-molecule regulator) chains. The next
#     column, "MF->MF Edges", also counts MF->MF edges of any other relation
#     (part_of, ...); it is informational and plays no part in the selection.
#   * Exception: a model whose SAE groups are all in MF_CAUSAL_EXEMPT_GROUPS (by
#     default ZFIN alone, or ZFIN + GO Central) is selected whatever its MF->MF
#     count. A model shared by ZFIN and another SAE group (e.g. ZFIN|MGI) still
#     needs 0 MF->MF edges.
#
# Preconditions, checked before anything runs:
#   * The models dir exists and holds .ttl files. If it is a git checkout, its
#     commit is recorded. Pulling noctua-models (issue point 1) is up to you.
#   * MINERVA_CLI_DIR is in a minerva checkout on MINERVA_BRANCH (default: dev), and
#     bin/minerva-cli.jar is newer than that branch's HEAD commit. Set
#     REBUILD_MINERVA=1 to rebuild it with build-cli.sh (needs mvn), or
#     ALLOW_STALE_MINERVA=1 to use the jar as it is.
#   * java is on PATH. The python3 on PATH has this package's requirements installed.
#   * If $TARGET_DIR was used by an earlier run of this script, that run used the
#     same models dir and commit. Otherwise use a different DATE.
#
# Postconditions, checked after each step:
#   * Every exported GPAD starts with "!gpad-version: 2.0" (the gocamgen GPAD->TTL
#     conversion needs 2.0). The script exits non-zero if not.
#   * Every selected model ends up in gpad_sae/ or in the missing list. Missing
#     GPADs (minerva logs export errors and goes on) and header-only GPADs are
#     listed in files, not treated as errors.
#
# Outputs in $TARGET_DIR (target_<DATE>/), on top of what the make targets write:
#   sae_model_ids_<DATE>.txt          selected model IDs, one per line (= <id>.gpad)
#   sae_models_<DATE>.tsv             selected models, with the reason for selection
#   sae_model_titles.tsv              Model ID -> Title lookup for the selected models
#                                     (IDs as in sae_model_ids; the stats report's title:
#                                     one per model, tabs and line breaks made spaces)
#   sae_model_title_changes.tsv       the selected models' rows of title_changes.tsv: the
#                                     original title(s) where the lookup's title was
#                                     flattened or other titles were dropped
#   sae_excluded_<DATE>.tsv           models in the stats report that were not selected, with the reason
#   report_pass_skipped_<DATE>.tsv    (written by step 1) model files not in the stats
#                                     report, with the reason
#   gpad_sae/                         copies of the selected models' GPADs
#   sae_gpad_missing_<DATE>.txt       selected models with no exported GPAD
#   sae_gpad_header_only_<DATE>.txt   selected models whose GPAD has no annotation lines
#   sae_gpad_export_provenance.txt    inputs and settings of the run
#   non_std_pass.log                  output of step 1 when it ran in the background
#   ro_current.json                   RO as JSON, for the GPAD -> TTL step
#   reports/                          copies of the reports + SUMMARY.txt and
#                                     FILTERS.txt (collect_sae_reports.sh)
# Next step: gocamgen_sae_models.sh (GPAD -> TTL). See docs/sae-pipeline.md.
#
# Settings (environment variables):
#   DATE                     output tag, target_<DATE>/ (default: today, YYYYMMDD).
#                            Fixed once at start, so a run that crosses midnight
#                            keeps writing to the same directory.
#   MINERVA_CLI_DIR          default: the Makefile's
#   MINERVA_BRANCH           default: dev
#   MINERVA_CLI_MEMORY       Java heap for minerva-cli (default: the Makefile's, 12G)
#   REBUILD_MINERVA=1        rebuild minerva-cli before running
#   ALLOW_STALE_MINERVA=1    accept a jar older than the branch's HEAD commit
#   SAE_GROUPS               default: MGI,SGD,WB,Xenbase,ZFIN (labels from groups.yaml)
#   ALLOWED_EXTRA_GROUPS     default: GO Central
#   MF_CAUSAL_EXEMPT_GROUPS  default: ZFIN (set empty to apply the MF->MF rule to all)
#   SAE_PARALLEL             default: 1. Steps 1 and 2 do not depend on each other, so
#                            step 1 runs in the background while step 2 runs (its
#                            output goes to non_std_pass.log). 0 = one after the other,
#                            e.g. on a machine without RAM for both (step 2 takes
#                            MINERVA_CLI_MEMORY, step 1 a few GB).
#   REFERENCE_ONLY_EVIDENCE  default: 1. The report pass compares the evidence of an
#                            annotation's edges by reference (e.g. PMID) only. 0 or
#                            empty: by all evidence metadata (ECO, contributor, ...).
#                            Changes the standard / non-standard counts in the reports,
#                            not which models are selected.
#   Also read by make: SKIP_LIST, LEGO_JOURNAL (see Makefile).

set -euo pipefail

die()  { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }
step() { echo; echo "=== $* ==="; }

[ $# -eq 1 ] || die "usage: $0 /path/to/noctua-models/models"
[ -d "$1" ] || die "models dir not found: $1"
MODELS_DIR=$(cd "$1" && pwd -P)

# make targets and recipes use paths relative to the repo root.
REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
cd "$REPO_DIR"

DATE=${DATE:-$(date +%Y%m%d)}
SAE_GROUPS=${SAE_GROUPS-MGI,SGD,WB,Xenbase,ZFIN}
ALLOWED_EXTRA_GROUPS=${ALLOWED_EXTRA_GROUPS-GO Central}
MF_CAUSAL_EXEMPT_GROUPS=${MF_CAUSAL_EXEMPT_GROUPS-ZFIN}
MINERVA_BRANCH=${MINERVA_BRANCH:-dev}
SAE_PARALLEL=${SAE_PARALLEL-1}

# Pass these to every make call so make and this script agree on paths.
MAKE_VARS=(DATE="$DATE" MODELS_DIR="$MODELS_DIR")
if [ -n "${MINERVA_CLI_DIR:-}" ]; then
  MAKE_VARS+=(MINERVA_CLI_DIR="$MINERVA_CLI_DIR")
fi
mkvar() { make -s --no-print-directory "${MAKE_VARS[@]}" "print-$1"; }

TARGET_DIR=$(mkvar TARGET_DIR)
REPORT_FILE=$(mkvar REPORT_FILE)
GPAD_EXPORT_FULL=$(mkvar GPAD_EXPORT_FULL)
LEGO_JOURNAL=$(mkvar LEGO_JOURNAL)
MINERVA_CLI_DIR=$(mkvar MINERVA_CLI_DIR)
TITLE_CHANGES=$(mkvar TITLE_CHANGES)
GO_ONTOLOGY=$(mkvar GO_ONTOLOGY)
RO_ONTOLOGY=$(mkvar RO_ONTOLOGY)
GROUPS_YAML=$(mkvar GROUPS_YAML)
RO_JSON=$(mkvar RO_JSON)
SKIP_PREFIXES=$(mkvar SKIP_PREFIXES)
REFERENCE_ONLY=$(mkvar REFERENCE_ONLY)    # 1 or 0, as the Makefile reads REFERENCE_ONLY_EVIDENCE
[ -n "$TARGET_DIR" ] && [ -n "$REPORT_FILE" ] && [ -n "$GPAD_EXPORT_FULL" ] && [ -n "$TITLE_CHANGES" ] \
  || die "could not read TARGET_DIR / REPORT_FILE / GPAD_EXPORT_FULL / TITLE_CHANGES from the Makefile"

SEL_TSV="$TARGET_DIR/sae_models_$DATE.tsv"
SEL_IDS="$TARGET_DIR/sae_model_ids_$DATE.txt"
EXC_TSV="$TARGET_DIR/sae_excluded_$DATE.tsv"
SEL_TITLES="$TARGET_DIR/sae_model_titles.tsv"
SEL_TITLE_CHANGES="$TARGET_DIR/sae_model_title_changes.tsv"
SEL_GPAD_DIR="$TARGET_DIR/gpad_sae"
MISSING_LIST="$TARGET_DIR/sae_gpad_missing_$DATE.txt"
HEADER_ONLY_LIST="$TARGET_DIR/sae_gpad_header_only_$DATE.txt"
PROVENANCE="$TARGET_DIR/sae_gpad_export_provenance.txt"
NON_STD_PASS_LOG="$TARGET_DIR/non_std_pass.log"

mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1"; }

# ---------------------------------------------------------------- preconditions
step "Checking preconditions"

n_ttl=$(find "$MODELS_DIR" -name '*.ttl' | wc -l | tr -d ' ')
[ "$n_ttl" -gt 0 ] || die "no .ttl files under $MODELS_DIR"
echo "Models dir: $MODELS_DIR ($n_ttl .ttl files)"

models_commit="not a git checkout"
models_branch=""
if git -C "$MODELS_DIR" rev-parse --git-dir >/dev/null 2>&1; then
  models_commit=$(git -C "$MODELS_DIR" rev-parse HEAD)
  models_branch=$(git -C "$MODELS_DIR" rev-parse --abbrev-ref HEAD)
  echo "noctua-models: $models_branch @ $models_commit"
  [ "$models_branch" = master ] || warn "noctua-models is on '$models_branch', not master"
  if [ -n "$(git -C "$MODELS_DIR" status --porcelain -- .)" ]; then
    warn "noctua-models has uncommitted changes under $MODELS_DIR"
  fi
else
  warn "$MODELS_DIR is not in a git checkout; no commit will be recorded"
fi

command -v java >/dev/null || die "java not found on PATH"
[ -x "$MINERVA_CLI_DIR/bin/minerva-cli.sh" ] || die "no bin/minerva-cli.sh in MINERVA_CLI_DIR=$MINERVA_CLI_DIR"
MINERVA_REPO=$(git -C "$MINERVA_CLI_DIR" rev-parse --show-toplevel 2>/dev/null) \
  || die "MINERVA_CLI_DIR=$MINERVA_CLI_DIR is not in a git checkout"
minerva_branch=$(git -C "$MINERVA_REPO" rev-parse --abbrev-ref HEAD)
[ "$minerva_branch" = "$MINERVA_BRANCH" ] \
  || die "minerva is on '$minerva_branch', expected '$MINERVA_BRANCH' (git -C $MINERVA_REPO checkout $MINERVA_BRANCH)"
minerva_commit=$(git -C "$MINERVA_REPO" rev-parse HEAD)
if [ -n "$(git -C "$MINERVA_REPO" status --porcelain --untracked-files=no)" ]; then
  warn "minerva has uncommitted changes to tracked files"
fi

MINERVA_JAR="$MINERVA_CLI_DIR/bin/minerva-cli.jar"
if [ -n "${REBUILD_MINERVA:-}" ]; then
  echo "Rebuilding minerva-cli in $MINERVA_REPO"
  (cd "$MINERVA_REPO" && ./build-cli.sh)
fi
[ -f "$MINERVA_JAR" ] || die "no minerva-cli.jar in $MINERVA_CLI_DIR/bin (run with REBUILD_MINERVA=1)"
if [ "$(mtime "$MINERVA_JAR")" -lt "$(git -C "$MINERVA_REPO" log -1 --format=%ct)" ]; then
  if [ -n "${ALLOW_STALE_MINERVA:-}" ]; then
    warn "minerva-cli.jar is older than $MINERVA_BRANCH HEAD ${minerva_commit:0:10}; using it anyway (ALLOW_STALE_MINERVA)"
  else
    die "minerva-cli.jar is older than $MINERVA_BRANCH HEAD ${minerva_commit:0:10}. Set REBUILD_MINERVA=1 to rebuild it or ALLOW_STALE_MINERVA=1 to use it anyway."
  fi
fi
echo "minerva: $minerva_branch @ $minerva_commit"

if [ ! -f "$LEGO_JOURNAL" ]; then
  echo "NOTE: no $LEGO_JOURNAL yet; minerva will build it from go-lego.owl (needs network, slow)."
fi

# Refuse to mix outputs from different inputs in one target dir.
if [ -f "$PROVENANCE" ]; then
  prev_dir=$(sed -n 's/^models_dir=//p' "$PROVENANCE")
  prev_commit=$(sed -n 's/^models_commit=//p' "$PROVENANCE")
  if [ "$prev_dir" != "$MODELS_DIR" ] || [ "$prev_commit" != "$models_commit" ]; then
    die "$TARGET_DIR holds outputs of an earlier run on $prev_dir @ $prev_commit. Use another DATE (e.g. DATE=${DATE}b) or remove $TARGET_DIR."
  fi
  echo "Resuming the earlier run in $TARGET_DIR (same inputs)"
elif [ -d "$TARGET_DIR" ]; then
  warn "$TARGET_DIR already exists; make will reuse any target in it that is up to date, whatever models it was built from"
fi

mkdir -p "$TARGET_DIR"
cat > "$PROVENANCE" <<EOF
date=$DATE
started=$(date '+%Y-%m-%dT%H:%M:%S%z')
models_dir=$MODELS_DIR
models_commit=$models_commit
models_branch=$models_branch
models_ttl_count=$n_ttl
minerva_repo=$MINERVA_REPO
minerva_branch=$minerva_branch
minerva_commit=$minerva_commit
minerva_jar_mtime_epoch=$(mtime "$MINERVA_JAR")
unwinder_commit=$(git -C "$REPO_DIR" rev-parse HEAD)
reference_only_evidence=$REFERENCE_ONLY
skip_list=${SKIP_LIST:-}
skip_prefixes=$SKIP_PREFIXES
sae_groups=$SAE_GROUPS
allowed_extra_groups=$ALLOWED_EXTRA_GROUPS
mf_causal_exempt_groups=$MF_CAUSAL_EXEMPT_GROUPS
EOF

# All downloads first, in the foreground: a network problem stops the run here, not
# in a background job, and every ontology of the run is fetched at the same time.
# RO_JSON is for the next step (gocamgen_sae_models.sh).
step "Downloading ontologies and groups.yaml (skipped when already in $TARGET_DIR)"
make "${MAKE_VARS[@]}" "$GO_ONTOLOGY" "$RO_ONTOLOGY" "$GROUPS_YAML" "$RO_JSON"

# ---------------------------------------------------------------- step 1: reports
report_pid=""
kill_tree() { # kill_tree <pid>: the process and everything it started
  local child
  for child in $(pgrep -P "$1" 2>/dev/null || true); do
    kill_tree "$child"
  done
  kill "$1" 2>/dev/null || true
}
if [ "$REFERENCE_ONLY" = 1 ]; then
  reference_only_note="Evidence compared by reference only: yes (REFERENCE_ONLY_EVIDENCE=0 compares all evidence metadata)"
else
  reference_only_note="Evidence compared by reference only: no (REFERENCE_ONLY_EVIDENCE is 0 or empty)"
fi
stop_report_pass() { # on exit: do not leave make and its Python running (about an hour)
  if [ -n "$report_pid" ]; then
    kill_tree "$report_pid"
  fi
}
if [ "$SAE_PARALLEL" != 0 ]; then
  step "Step 1/3: non-standard annotation reports (make non_std), in the background"
  echo "$reference_only_note"
  echo "Its output goes to $NON_STD_PASS_LOG; step 2 runs meanwhile (SAE_PARALLEL=0 to run them in turn)"
  # The subshell says so at once if the pass fails; the exit status is checked after step 2.
  (
    make "${MAKE_VARS[@]}" non_std > "$NON_STD_PASS_LOG" 2>&1 || {
      echo "ERROR: the report pass (step 1) failed; see $NON_STD_PASS_LOG" >&2
      exit 1
    }
  ) &
  report_pid=$!
  trap stop_report_pass EXIT
else
  step "Step 1/3: non-standard annotation reports (make non_std)"
  echo "$reference_only_note"
  make "${MAKE_VARS[@]}" non_std
fi

# ---------------------------------------------------------------- step 2: GPADs
step "Step 2/3: load all models into a journal and export GPAD (make gpad_export_full)"
make "${MAKE_VARS[@]}" gpad_export_full
[ -d "$GPAD_EXPORT_FULL" ] || die "GPAD export dir not written: $GPAD_EXPORT_FULL"

if [ -n "$report_pid" ]; then
  echo "Step 2 done; waiting for the report pass (step 1) if it is still running"
  if ! wait "$report_pid"; then
    tail -n 20 "$NON_STD_PASS_LOG" >&2 || true
    report_pid=""
    die "the report pass (step 1, make non_std) failed; its last lines are above, the rest in $NON_STD_PASS_LOG"
  fi
  report_pid=""
  trap - EXIT
fi
[ -s "$REPORT_FILE" ] || die "stats report not written: $REPORT_FILE"
[ -s "$TITLE_CHANGES" ] || die "title changes report not written: $TITLE_CHANGES"

n_gpad=$(find "$GPAD_EXPORT_FULL" -name '*.gpad' | wc -l | tr -d ' ')
[ "$n_gpad" -gt 0 ] || die "minerva exported no GPAD files to $GPAD_EXPORT_FULL"
echo "Exported $n_gpad GPAD files for $n_ttl models"

bad_version=$(find "$GPAD_EXPORT_FULL" -name '*.gpad' \
  \( -empty -print -o -exec awk 'FNR == 1 && $0 != "!gpad-version: 2.0" { print FILENAME ": " $0 }' {} + \))
if [ -n "$bad_version" ]; then
  # || true: head closing the pipe early must not trip set -e/pipefail before die.
  printf '%s\n' "$bad_version" | head -5 >&2 || true
  die "$(printf '%s\n' "$bad_version" | wc -l | tr -d ' ') GPAD files are empty or not GPAD 2.0 (examples above). Is minerva-cli.jar built from the dev branch?"
fi
echo "All exported GPADs are GPAD 2.0"

# ---------------------------------------------------------------- step 3: select
step "Step 3/3: select SAE models and isolate their GPADs"

awk -F'\t' -v OFS='\t' \
    -v sae_groups="$SAE_GROUPS" \
    -v extra_groups="$ALLOWED_EXTRA_GROUPS" \
    -v exempt_groups="$MF_CAUSAL_EXEMPT_GROUPS" \
    -v sel_tsv="$SEL_TSV" -v sel_ids="$SEL_IDS" -v exc_tsv="$EXC_TSV" -v sel_titles="$SEL_TITLES" '
  function trim(s) { gsub(/^[ \t]+|[ \t]+$/, "", s); return s }
  function load(list, set,    parts, n, i, g) {
    n = split(list, parts, ",")
    for (i = 1; i <= n; i++) { g = trim(parts[i]); if (g != "") set[g] = 1 }
  }
  BEGIN {
    load(sae_groups, sae); load(extra_groups, extra); load(exempt_groups, exempt)
    for (g in sae) allowed[g] = 1
    for (g in extra) allowed[g] = 1
    need = "Model ID|Title|Standard Annotations|Non-Standard Annotations|MF-causal->MF Edges|Model State|Groups"
  }
  NR == 1 {
    for (i = 1; i <= NF; i++) col[$i] = i
    n = split(need, req, "|")
    for (i = 1; i <= n; i++)
      if (!(req[i] in col)) { print "stats report has no \"" req[i] "\" column" > "/dev/stderr"; exit 2 }
    print "Model ID", "Title", "Groups", "Model State", "MF-causal->MF Edges",
          "Standard Annotations", "Non-Standard Annotations", "Selection" > sel_tsv
    print "Model ID", "Title", "Groups", "Model State", "MF-causal->MF Edges", "Reason" > exc_tsv
    print "Model ID", "Title" > sel_titles
    printf "" > sel_ids
    next
  }
  {
    id = $col["Model ID"]; sub(/^gomodel:/, "", id)
    groups = $col["Groups"]; state = $col["Model State"]; mf = $col["MF-causal->MF Edges"]
    if (mf !~ /^[0-9]+$/) { print "line " NR ": bad MF-causal->MF Edges value \"" mf "\"" > "/dev/stderr"; exit 2 }

    reason = ""; selection = ""; bad = ""; n_sae = 0; n_exempt = 0
    if (state == "delete") reason = "modelstate_delete"
    else if (groups == "") reason = "no_groups"
    else {
      ng = split(groups, gs, "|")
      for (i = 1; i <= ng; i++) {
        g = gs[i]
        if (!(g in allowed)) bad = bad (bad == "" ? "" : "|") g
        if (g in sae) { n_sae++; if (g in exempt) n_exempt++ }
      }
      if (bad != "") reason = "group_not_allowed:" bad
      else if (n_sae == 0) reason = "no_sae_group"
      else if (mf == 0) selection = "mf_causal_zero"
      else if (n_exempt == n_sae) selection = "mf_causal_exempt_group"
      else reason = "mf_causal_nonzero"
    }

    if (selection != "") {
      print id, $col["Title"], groups, state, mf, $col["Standard Annotations"],
            $col["Non-Standard Annotations"], selection > sel_tsv
      print id > sel_ids
      print id, $col["Title"] > sel_titles
    } else {
      print id, $col["Title"], groups, state, mf, reason > exc_tsv
    }
  }
' "$REPORT_FILE" || die "selection failed on $REPORT_FILE"

n_sel=$(wc -l < "$SEL_IDS" | tr -d ' ')
[ "$n_sel" -gt 0 ] || die "no models selected from $REPORT_FILE"

# The selected models' title changes, with IDs as in the lookup (no gomodel: prefix).
awk -F'\t' -v OFS='\t' '
  NR == FNR { sel[$1] = 1; next }
  FNR == 1 { print; next }
  { id = $1; sub(/^gomodel:/, "", id); if (id in sel) { $1 = id; print } }
' "$SEL_IDS" "$TITLE_CHANGES" > "$SEL_TITLE_CHANGES" || die "could not filter $TITLE_CHANGES"
n_title_changed=$(awk -F'\t' 'NR > 1 { m[$1] = 1 } END { n = 0; for (k in m) n++; print n }' "$SEL_TITLE_CHANGES")

# Copy the selected GPADs into a fresh dir so a re-run with other settings leaves no
# strays. One tar pipe instead of ~50k cp processes.
rm -rf "$SEL_GPAD_DIR"
mkdir -p "$SEL_GPAD_DIR"
selected_files="$TARGET_DIR/.sae_selected_files"
exported_files="$TARGET_DIR/.sae_exported_files"
to_copy="$TARGET_DIR/.sae_to_copy"
sed 's/$/.gpad/' "$SEL_IDS" | LC_ALL=C sort > "$selected_files"
(cd "$GPAD_EXPORT_FULL" && find . -name '*.gpad' | sed 's#^\./##') | LC_ALL=C sort > "$exported_files"
LC_ALL=C comm -12 "$selected_files" "$exported_files" > "$to_copy"
LC_ALL=C comm -23 "$selected_files" "$exported_files" | sed 's/\.gpad$//' > "$MISSING_LIST"
if [ -s "$to_copy" ]; then
  COPYFILE_DISABLE=1 tar -C "$GPAD_EXPORT_FULL" -cf - -T "$to_copy" | tar -C "$SEL_GPAD_DIR" -xpf -
fi
rm -f "$selected_files" "$exported_files" "$to_copy"

n_copied=$(find "$SEL_GPAD_DIR" -name '*.gpad' | wc -l | tr -d ' ')
n_missing=$(wc -l < "$MISSING_LIST" | tr -d ' ')
[ $((n_copied + n_missing)) -eq "$n_sel" ] \
  || die "selected $n_sel models but copied $n_copied and found $n_missing missing"

# GPADs with only "!" header lines carry no annotations.
find "$SEL_GPAD_DIR" -name '*.gpad' -exec grep -L -v '^!' {} + 2>/dev/null \
  | sed 's#.*/##; s#\.gpad$##' | sort > "$HEADER_ONLY_LIST" || true
n_header_only=$(wc -l < "$HEADER_ONLY_LIST" | tr -d ' ')

echo "finished=$(date '+%Y-%m-%dT%H:%M:%S%z')" >> "$PROVENANCE"

# ---------------------------------------------------------------- summary
step "Summary"
echo "Selected $n_sel models:"
awk -F'\t' 'NR > 1 { n[$8]++ } END { for (k in n) printf "  %7d  %s\n", n[k], k }' "$SEL_TSV" | sort -rn
echo "Excluded $(($(wc -l < "$EXC_TSV") - 1)) models in the stats report:"
awk -F'\t' 'NR > 1 { r = $6; sub(/:.*/, "", r); n[r]++ } END { for (k in n) printf "  %7d  %s\n", n[k], k }' "$EXC_TSV" | sort -rn
echo "Selected models by group:"
awk -F'\t' 'NR > 1 { n[$3]++ } END { for (k in n) printf "  %7d  %s\n", n[k], k }' "$SEL_TSV" | sort -rn | head -15
echo
echo "GPADs copied:       $n_copied -> $SEL_GPAD_DIR/"
echo "GPADs missing:      $n_missing (listed in $MISSING_LIST)"
echo "Header-only GPADs:  $n_header_only (listed in $HEADER_ONLY_LIST)"
echo "Model ID list:      $SEL_IDS"
echo "Selection details:  $SEL_TSV"
echo "Titles:             $SEL_TITLES ($n_title_changed changed, listed in $SEL_TITLE_CHANGES)"
echo "Exclusions:         $EXC_TSV"
echo "Provenance:         $PROVENANCE"
echo "Reports folder:     $TARGET_DIR/reports/ (start with SUMMARY.txt)"
if [ "$n_missing" -gt 0 ]; then
  warn "$n_missing selected models have no GPAD. Either minerva failed to export them (its log says 'Inconsistent ontology' or 'Couldn't export GPAD'), or the .ttl file name differs from the model IRI."
fi

DATE="$DATE" SAE_TARGET_DIR="$TARGET_DIR" "$REPO_DIR/collect_sae_reports.sh" > /dev/null \
  || warn "could not refresh $TARGET_DIR/reports/ (run ./collect_sae_reports.sh to see why)"
if [ -f "$TARGET_DIR/reports/FILTERS.txt" ]; then
  step "Every filter so far ($TARGET_DIR/reports/FILTERS.txt)"
  cat "$TARGET_DIR/reports/FILTERS.txt"
fi
echo
echo "Next: GPAD -> TTL with ontobio's gocamgen: ./gocamgen_sae_models.sh (in Docker: docker/run_gocamgen.sh)"
