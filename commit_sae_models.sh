#!/usr/bin/env bash
#
# commit_sae_models.sh -- issue #30: put the regenerated SAE models
# (target_<DATE>/models_sae/, from gocamgen_sae_models.sh) on a new branch of the
# noctua-models checkout they came from, and commit them. It does NOT push and does
# NOT open a pull request: it prints the two commands for that.
#
# Usage:
#   ./commit_sae_models.sh --dry-run     show what would be done, change nothing
#   ./commit_sae_models.sh               (the most recent finished GPAD -> TTL run)
#   DATE=20261216 ./commit_sae_models.sh
#
# Run it on the host, as yourself (it needs your git identity), not in Docker.
# Needs only bash and git.
#
# What it does:
#   1. Checks (and changes nothing if any check fails):
#      * the GPAD -> TTL step finished for this DATE, for the GPAD export that is in
#        the run folder now, and models_sae/ has TTLs;
#      * the noctua-models checkout recorded by the export is at the commit the GPADs
#        were exported from (ALLOW_MODELS_MOVED=1 to skip), has no uncommitted or
#        untracked changes under its models dir, and has nothing staged anywhere;
#      * the branch does not exist yet;
#      * every TTL in models_sae/ replaces an existing model file of the same name.
#   2. Creates the branch, copies models_sae/*.ttl over the models, stages the models
#      dir and commits. If the commit fails, the branch and the copied files are
#      removed again.
#   3. Writes reports/pr_body.md and prints the push and pull-request commands.
#
# Only models with status "converted" are in models_sae/, so every other model keeps
# its original TTL.
#
# Settings (environment variables):
#   DATE                  run to commit (default: the newest finished GPAD -> TTL run)
#   BRANCH                branch to create (default: sae-reingest-<DATE>)
#   ALLOW_MODELS_MOVED=1  accept a noctua-models checkout at another commit

set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
cd "$REPO_DIR"
# shellcheck source=sae_common.sh
. "$REPO_DIR/sae_common.sh"

DRY_RUN=""
case "${1:-}" in
  "") ;;
  --dry-run) DRY_RUN=1 ;;
  *) die "usage: [DATE=YYYYMMDD] $0 [--dry-run]" ;;
esac
[ $# -le 1 ] || die "usage: [DATE=YYYYMMDD] $0 [--dry-run]"

sae_resolve_run gocamgen_provenance.txt "gocamgen_sae_models.sh (docker/run_gocamgen.sh)"

PROVENANCE="$TARGET_DIR/sae_gpad_export_provenance.txt"
GPROV="$TARGET_DIR/gocamgen_provenance.txt"
RESULTS="$TARGET_DIR/gocamgen_results_$DATE.tsv"
MODELS_SAE="$TARGET_DIR/models_sae"
BRANCH=${BRANCH:-sae-reingest-$DATE}

# ---------------------------------------------------------------- checks
step "Checking"

command -v git >/dev/null || die "git not found on PATH"
sae_require_current_gocamgen "$PROVENANCE" "$GPROV"
done_branch=$(prov_value "$GPROV" committed_branch)
[ -z "$done_branch" ] \
  || die "this run was already committed, on branch $done_branch ($(prov_value "$GPROV" committed_commit)). To do it again, delete that branch and the committed_* lines in $GPROV."
[ -d "$MODELS_SAE" ] || die "no $MODELS_SAE"

MODELS_DIR=$(prov_value "$PROVENANCE" models_dir)
models_commit=$(prov_value "$PROVENANCE" models_commit)
base_branch=$(prov_value "$PROVENANCE" models_branch)
case "$base_branch" in
  '' | HEAD) base_branch=master ;;      # exported from a detached HEAD: PRs go to master
esac
[ -n "$MODELS_DIR" ] || die "no models_dir in $PROVENANCE"
[ -d "$MODELS_DIR" ] || die "the models dir of the export is gone: $MODELS_DIR"
[ "$models_commit" != "not a git checkout" ] \
  || die "$MODELS_DIR was not a git checkout when the GPADs were exported, so there is nothing to commit to"
TOP=$(cd "$MODELS_DIR" && git rev-parse --show-toplevel 2>/dev/null) || die "$MODELS_DIR is not in a git checkout"
ng() { git -C "$TOP" "$@"; }          # git in the noctua-models checkout

current_commit=$(ng rev-parse HEAD)
if [ "$current_commit" != "$models_commit" ]; then
  if [ -n "${ALLOW_MODELS_MOVED:-}" ]; then
    warn "noctua-models is at ${current_commit:0:10}, the models were regenerated from ${models_commit:0:10}; going on (ALLOW_MODELS_MOVED)"
  else
    die "noctua-models ($TOP) is at ${current_commit:0:10}, but the models were regenerated from ${models_commit:0:10}. Committing would overwrite any model changed since. Check that commit out again (git -C $TOP checkout $models_commit), or re-run the pipeline on the new commit, or set ALLOW_MODELS_MOVED=1."
  fi
fi
dirty=$(ng status --porcelain -- "$MODELS_DIR")
if [ -n "$dirty" ]; then
  printf '%s\n' "$dirty" | awk 'NR <= 5' >&2
  die "$MODELS_DIR has uncommitted or untracked changes ($(printf '%s\n' "$dirty" | wc -l | tr -d ' ') files, first ones above). Commit, stash or remove them first."
fi
# `git commit` takes the whole index, so anything staged elsewhere would ride along.
staged=$(ng diff --cached --name-only)
if [ -n "$staged" ]; then
  printf '%s\n' "$staged" | awk 'NR <= 5' >&2
  die "$TOP has staged changes ($(printf '%s\n' "$staged" | wc -l | tr -d ' ') files, first ones above); they would end up in the models commit. Commit them or unstage them (git -C $TOP restore --staged .) first."
fi
! ng show-ref --verify --quiet "refs/heads/$BRANCH" \
  || die "branch $BRANCH already exists in $TOP. Delete it (git -C $TOP branch -D $BRANCH) or set BRANCH=another-name."
ng check-ref-format --branch "$BRANCH" >/dev/null 2>&1 || die "'$BRANCH' is not a valid branch name"
original_ref=$(ng symbolic-ref --short -q HEAD || echo "$current_commit")

ttl_list="$TARGET_DIR/.commit_ttls"
(cd "$MODELS_SAE" && find . -maxdepth 1 -name '*.ttl' | sed 's#^\./##') | LC_ALL=C sort > "$ttl_list"
n_ttl=$(count_lines "$ttl_list")
if [ "$n_ttl" -eq 0 ]; then
  rm -f "$ttl_list"
  die "no .ttl files in $MODELS_SAE: nothing to commit"
fi
new_files=$(while IFS= read -r f; do [ -f "$MODELS_DIR/$f" ] || echo "$f"; done < "$ttl_list")
if [ -n "$new_files" ]; then
  printf '%s\n' "$new_files" | awk 'NR <= 5' >&2
  rm -f "$ttl_list"
  die "$(printf '%s\n' "$new_files" | wc -l | tr -d ' ') TTLs in $MODELS_SAE have no model file of that name in $MODELS_DIR (first ones above). This step only replaces existing models."
fi

n_selected=$(count_lines "$TARGET_DIR/sae_model_ids_$DATE.txt")
n_incomplete=$(count_status "$RESULTS" incomplete)
n_failed=$(count_status "$RESULTS" failed)
n_no_annot=$(count_status "$RESULTS" no_annotations)
n_missing=$(count_lines "$TARGET_DIR/sae_gpad_missing_$DATE.txt")

TITLE="Regenerate $n_ttl standard-annotation (SAE) models from GPAD"
model_comment=$(prov_value "$GPROV" model_comment)
comment_note=""
if [ -n "$model_comment" ]; then
  comment_note=$'\n'"Each regenerated model also has this comment added:"$'\n'"\"$model_comment\""$'\n'
fi
describe() { # the body shared by the commit message and the PR text
  cat <<EOF
Each model changed here was exported to GPAD 2.0 with minerva and rebuilt from that GPAD
with ontobio's gocamgen, keeping the model ID and the model-level annotations
(title, state, taxon, contributors, dates, comments) and adding
annotation-editor-sae true. For geneontology/go-cam-evidence-unwinder#30.
$comment_note
Models selected for re-ingest:        $n_selected
Regenerated (replaced here):          $n_ttl
Left as they were:
  translated only in part:            $n_incomplete
  conversion failed:                  $n_failed
  GPAD without annotations:           $n_no_annot
  no GPAD exported by minerva:        $n_missing

Run $DATE
noctua-models:            $models_commit
minerva:                  $(prov_value "$PROVENANCE" minerva_branch) @ $(prov_value "$PROVENANCE" minerva_commit)
go-cam-evidence-unwinder: $(prov_value "$GPROV" unwinder_commit)
ontobio:                  $(prov_value "$GPROV" ontobio_branch) @ $(prov_value "$GPROV" ontobio_commit)
EOF
}

echo "noctua-models checkout: $TOP (on $original_ref @ ${current_commit:0:10})"
echo "Models to replace:      $n_ttl of $n_selected selected (from $MODELS_SAE)"
echo "Branch to create:       $BRANCH"

if [ -n "$DRY_RUN" ]; then
  rm -f "$ttl_list"
  step "Dry run: nothing was changed. The commit would be"
  echo "$TITLE"
  echo
  describe
  exit 0
fi

ng var GIT_AUTHOR_IDENT >/dev/null 2>&1 || {
  rm -f "$ttl_list"
  die "git does not know who you are. Set it, then run this again:  git config --global user.name \"Your Name\"; git config --global user.email you@example.org"
}

# ---------------------------------------------------------------- branch + commit
step "Creating branch $BRANCH and committing"

undo() { # put the checkout back as it was: models dir restored, branch removed
  warn "undoing: restoring $MODELS_DIR and removing branch $BRANCH"
  rm -f "$ttl_list" "$msg_file"
  # Each step only if the one before worked: leaving the new branch with the copied
  # files on it is better than carrying them back to $original_ref.
  if ng reset -q HEAD -- "$MODELS_DIR" && ng checkout -q -- "$MODELS_DIR" \
      && ng checkout -q "$original_ref" && ng branch -q -D "$BRANCH"; then
    return 0
  fi
  echo "ERROR: could not undo completely (see git's message above). $TOP may be on branch $BRANCH with regenerated models in $MODELS_DIR. To clean up by hand: git -C $TOP checkout -- $MODELS_DIR; git -C $TOP checkout $original_ref; git -C $TOP branch -D $BRANCH" >&2
}
msg_file="$TARGET_DIR/.commit_message"
{ echo "$TITLE"; echo; describe; } > "$msg_file"

ng checkout -q -b "$BRANCH"
trap undo EXIT
# One tar pipe, not one cp per model (tens of thousands of files).
COPYFILE_DISABLE=1 tar -C "$MODELS_SAE" -cf - -T "$ttl_list" | tar -C "$MODELS_DIR" -xf -
ng add -- "$MODELS_DIR"
n_changed=$(ng diff --cached --name-only | wc -l | tr -d ' ')
[ "$n_changed" -gt 0 ] || die "none of the $n_ttl regenerated models differs from the model in $MODELS_DIR: nothing to commit"
ng commit -q -F "$msg_file"
trap - EXIT
rm -f "$ttl_list" "$msg_file"
new_commit=$(ng rev-parse HEAD)

cat >> "$GPROV" <<EOF
committed_branch=$BRANCH
committed_commit=$new_commit
committed_files=$n_changed
committed=$(date '+%Y-%m-%dT%H:%M:%S%z')
EOF

mkdir -p "$TARGET_DIR/reports"
PR_BODY="$TARGET_DIR/reports/pr_body.md"
{
  describe
  echo
  echo "Models that were not regenerated, with the reason, are listed in"
  echo "\`gocamgen_failures_$DATE.tsv\`; the run's other reports are described in \`SUMMARY.txt\`."
} > "$PR_BODY"
DATE="$DATE" SAE_TARGET_DIR="$TARGET_DIR" "$REPO_DIR/collect_sae_reports.sh" > /dev/null \
  || warn "could not refresh $TARGET_DIR/reports/ (run ./collect_sae_reports.sh to see why)"
pr_body_abs="$(cd "$TARGET_DIR/reports" && pwd -P)/pr_body.md"

step "Done"
echo "Committed $n_changed model files on branch $BRANCH (${new_commit:0:10}) in $TOP"
if [ "$n_changed" -ne "$n_ttl" ]; then
  echo "($((n_ttl - n_changed)) regenerated models were identical to the existing file.)"
fi
echo "The checkout is now on $BRANCH; 'git -C $TOP checkout $original_ref' goes back."
echo
echo "Nothing was pushed. To publish the branch and open the pull request:"
echo
echo "  git -C $TOP push -u origin $BRANCH"
echo "  (cd $TOP && gh pr create --base ${base_branch:-master} --head $BRANCH \\"
echo "      --title \"$TITLE\" --body-file $pr_body_abs)"
echo
echo "Without gh: push, then open the URL git prints and paste $pr_body_abs as the description."
