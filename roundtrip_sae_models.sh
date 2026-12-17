#!/usr/bin/env bash
#
# roundtrip_sae_models.sh -- issue #30, optional check: do the regenerated SAE models
# say the same thing as the originals? Loads target_<DATE>/models_sae/ into its own
# Blazegraph journal, exports one GPAD per model with minerva (as export_sae_gpads.sh
# did for the originals) and compares each with the GPAD the model was regenerated
# from (gpad_sae/<id>.gpad).
#
# Usage:
#   ./roundtrip_sae_models.sh                 (the most recent finished GPAD -> TTL run)
#   DATE=20261216 ./roundtrip_sae_models.sh
# In Docker: docker/run_roundtrip.sh
#
# It is not part of the main run because it is slow (a second journal load and GPAD
# export, for the selected models only). Differences are reported, not treated as
# errors: the script exits 0 when the comparison ran.
#
# Outputs in target_<DATE>/:
#   blazegraph-sae.jnl                         journal of the regenerated models
#   gpad_roundtrip/<id>.gpad                   GPADs exported from them
#   gpad_roundtrip_diff_<DATE>.tsv             per converted model: Status (identical |
#                                              different | missing_roundtrip), line counts
#   gpad_roundtrip_diff_details_<DATE>.txt     the differing lines (< original, > new)
#   reports/                                   refreshed
#
# Settings (environment variables):
#   DATE                 run to check (default: the newest finished GPAD -> TTL run)
#   MINERVA_CLI_DIR      default: the Makefile's (the Docker image sets it)
#   MINERVA_CLI_MEMORY   Java heap for minerva-cli (default: the Makefile's, 12G)
#   PYTHON               default: python3

set -euo pipefail

REPO_DIR=$(cd "$(dirname "$0")" && pwd -P)
cd "$REPO_DIR"
# shellcheck source=sae_common.sh
. "$REPO_DIR/sae_common.sh"

[ $# -eq 0 ] || die "usage: [DATE=YYYYMMDD] $0   (no arguments; see the header for settings)"

sae_resolve_run gocamgen_provenance.txt "gocamgen_sae_models.sh (docker/run_gocamgen.sh)"

GPROV="$TARGET_DIR/gocamgen_provenance.txt"
RESULTS="$TARGET_DIR/gocamgen_results_$DATE.tsv"
MODELS_SAE="$TARGET_DIR/models_sae"
GPAD_SAE="$TARGET_DIR/gpad_sae"
GPAD_ROUNDTRIP="$TARGET_DIR/gpad_roundtrip"
DIFF="$TARGET_DIR/gpad_roundtrip_diff_$DATE.tsv"
DETAILS="$TARGET_DIR/gpad_roundtrip_diff_details_$DATE.txt"
PYTHON=${PYTHON:-python3}

step "Checking preconditions"
sae_require_current_gocamgen "$TARGET_DIR/sae_gpad_export_provenance.txt" "$GPROV"
[ -d "$MODELS_SAE" ] || die "no $MODELS_SAE"
[ -d "$GPAD_SAE" ] || die "no $GPAD_SAE"
[ -s "$RESULTS" ] || die "no $RESULTS"
n_ttl=$(find "$MODELS_SAE" -maxdepth 1 -name '*.ttl' | wc -l | tr -d ' ')
[ "$n_ttl" -gt 0 ] || die "no .ttl files in $MODELS_SAE"
command -v java >/dev/null || die "java not found on PATH (in Docker: docker/run_roundtrip.sh)"
echo "Regenerated models to check: $n_ttl"

MAKE_VARS=(DATE="$DATE")
if [ -n "${SAE_TARGET_DIR:-}" ]; then
  MAKE_VARS+=(TARGET_DIR="$SAE_TARGET_DIR")
fi
if [ -n "${MINERVA_CLI_DIR:-}" ]; then
  MAKE_VARS+=(MINERVA_CLI_DIR="$MINERVA_CLI_DIR")
fi

step "Step 1/2: load the regenerated models into a journal and export GPAD (make gpad_roundtrip)"
make "${MAKE_VARS[@]}" gpad_roundtrip
[ -d "$GPAD_ROUNDTRIP" ] || die "GPAD export dir not written: $GPAD_ROUNDTRIP"

step "Step 2/2: compare with the original GPADs"
ids="$TARGET_DIR/.roundtrip_ids"
awk -F'\t' 'NR > 1 && $2 == "converted" { print $1 }' "$RESULTS" > "$ids"
"$PYTHON" "$REPO_DIR/src/gocam_unwinder/gpad_roundtrip.py" \
  --original "$GPAD_SAE" --roundtrip "$GPAD_ROUNDTRIP" --ids "$ids" \
  --report "$DIFF" --details "$DETAILS"
rm -f "$ids"

DATE="$DATE" SAE_TARGET_DIR="$TARGET_DIR" "$REPO_DIR/collect_sae_reports.sh" > /dev/null \
  || warn "could not refresh $TARGET_DIR/reports/ (run ./collect_sae_reports.sh to see why)"

step "Summary"
awk -F'\t' 'NR > 1 { n[$2]++ } END { for (k in n) printf "  %7d  %s\n", n[k], k }' "$DIFF" | sort -rn
echo "Per model:        $DIFF"
echo "Differing lines:  $DETAILS (< only in the original GPAD, > only in the GPAD of the new TTL)"
echo "Reports folder:   $TARGET_DIR/reports/"
