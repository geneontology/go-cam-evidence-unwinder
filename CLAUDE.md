# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

GO-CAM Evidence Unwinder is a Python tool that processes Gene Ontology Causal Activity Models (GO-CAM) in RDF/TTL format. The tool identifies "standard annotations" (annotation units with edges connected to multiple evidence nodes) and can optionally "unwind" them by duplicating the annotation for each evidence, ensuring all edges have only one evidence node.

## Development Commands

### Setup
```bash
# Create and activate virtual environment (recommended)
python3 -m venv env
source env/bin/activate  # On macOS/Linux

# Install dependencies
pip install -r requirements.txt

# Install package in development mode
pip install -e .
```

### Testing
```bash
# Download required GO ontology for tests (only needed once)
make target/go_20250601.json

# Run all tests
make test
# OR
pytest

# Run specific test file
pytest tests/test_gocam_ttl.py

# Run specific test function
pytest tests/test_gocam_ttl.py::test_gocam_ttl -v
```

### Pipeline (Makefile)

The Makefile provides targets for running the full evidence-splitting pipeline:

```bash
# Run full pipeline (split models, create journals, export GPADs, diff)
make pipeline

# Download ontologies and metadata into today's run folder (any target that needs
# them downloads them on its first run of the day; same-day re-runs reuse them)
make target_$(date +%Y%m%d)/go_current.json
make target_$(date +%Y%m%d)/ro_current.owl
make target_$(date +%Y%m%d)/groups.yaml

# Run individual pipeline steps (outputs to target_YYYYMMDD/)
make target_$(date +%Y%m%d)/models_split           # Step 1: Run unwinder
make target_$(date +%Y%m%d)/models_split_orig      # Step 2: Copy originals
make target_$(date +%Y%m%d)/blazegraph-dev.jnl     # Step 3a: Dev journal (split)
make target_$(date +%Y%m%d)/blazegraph-prod.jnl    # Step 3b: Prod journal (orig)
make target_$(date +%Y%m%d)/gpad_export_dev.gpad   # Steps 4a+5a: Dev GPAD
make target_$(date +%Y%m%d)/gpad_export_prod.gpad  # Steps 4b+5b: Prod GPAD
make target_$(date +%Y%m%d)/gpad_diff.txt          # Step 6: GPAD diff

# Independent transformations of the source corpus (own output dirs, no conflict
# with the split pipeline; run on their own)
make non_std                                       # Report-only pass (stats, criteria failures, remainders, title changes; no splitting, never builds models_split); skipped when up to date. Passes --reference-only-evidence (REFERENCE_ONLY_EVIDENCE defaults to 1)
make non_std REFERENCE_ONLY_EVIDENCE=0             # Same pass without --reference-only-evidence (0 or empty; only changes how evidence is compared)
make fix_nested_anatomy                            # De-nest anatomy extensions -> target_YYYYMMDD/models_nested_fixed/
make gpad_export_full                              # Issue #30: ALL of $(MODELS_DIR), unsplit -> blazegraph-full.jnl -> gpad_export_full/<model-id>.gpad (minerva dev = GPAD 2.0)
make -s print-REPORT_FILE DATE=20261214            # Print any Makefile variable (used by scripts to reuse paths)

# Issue #30 points 2+3: reports, full-corpus GPAD export, then select the SAE models
# (groups MGI/SGD/WB/Xenbase/ZFIN [+GO Central], 0 MF-causal->MF links; ZFIN-only
# models exempt from the MF->MF rule) and copy their GPADs to target_YYYYMMDD/gpad_sae/.
# Checks pre/postconditions (minerva on dev with a fresh jar, GPAD 2.0 headers, ...);
# settings and outputs are documented in the script header.
./export_sae_gpads.sh /path/to/noctua-models/models

# The same in Docker (Python 3.10 + Java 17 + minerva-cli built from minerva dev), for
# hosts without them. build_image.sh resolves MINERVA_REF (default dev) to a commit;
# run_sae.sh builds the image if missing, runs as the invoking user, mounts this repo
# (rw) and the models' git checkout (ro) at their own paths, and forwards the script's
# settings (DATE defaulting to the host's date, SAE_GROUPS, MINERVA_CLI_MEMORY, SKIP_LIST, ...;
# not LEGO_JOURNAL, which the Makefile ignores from the environment). Ctrl-C stops the
# whole pipeline (TINI_KILL_PROCESS_GROUP=1); without a terminal on stdin (nohup) it
# passes --sig-proxy=false so a dropped session doesn't kill the run. DOCKER_NETWORK=host
# (both scripts; passed as --network, never forwarded) is for hosts whose containers
# can't reach the internet through Docker's default bridge network.
docker/build_image.sh
docker/run_sae.sh /path/to/noctua-models/models

# Issue #30, the whole re-ingest (operator runbook: docs/sae-pipeline.md). Expects this
# repo, ontobio (branch gocamgen-annotation-editor-sae) and noctua-models side by side.
docker/check_setup.sh [models-dir]                 # OK/WARN/FAIL per prerequisite; changes nothing
docker/run_pipeline.sh /path/to/noctua-models/models   # run_sae.sh, run_gocamgen.sh, then run_qc.sh, one DATE
docker/run_qc.sh                                   # qc_sae_models.sh: noctua-models' sparql/*.rq over models_sae/
docker/run_gocamgen.sh                             # GPAD -> TTL only (gocamgen_sae_models.sh in the image)
./commit_sae_models.sh [--dry-run]                 # host, no Docker: branch sae-reingest-<DATE> + commit in noctua-models; never pushes
docker/run_roundtrip.sh                            # optional: roundtrip_sae_models.sh (new TTL -> GPAD, compared with gpad_sae/)
./collect_sae_reports.sh                           # refresh target_<DATE>/reports/ + SUMMARY.txt (every step calls it)

# Clean up
make clean      # Remove today's target directory
make clean-all  # Remove all target_* directories
```

**Pipeline inputs** (in `target_YYYYMMDD/`, i.e. `$(TARGET_DIR)` — `GO_ONTOLOGY`, `RO_ONTOLOGY`, `GROUPS_YAML`): downloaded on the first run of that date, so a run's reports sit next to the exact ontologies they were built from; same-day re-runs reuse them (delete one to refresh it). Each downloads to `<name>.tmp` and is renamed only on success, so a failed download leaves nothing make would treat as up to date. The rules are on `$(TARGET_DIR)/<name>`, not on the variables, so overriding e.g. `GO_ONTOLOGY=...` on the command line never downloads into that path. Re-running an old `DATE=` whose folder predates this downloads *today's* versions into it.
- `go_current.json` - GO ontology (JSON format, ~82 MB), the current release from `current.geneontology.org`. Not the pinned `go_20250601.json` used by the tests: an older GO lacks newer MF terms (e.g. GO:7770043), so chains through them are not counted
- `ro_current.owl` - RO ontology (OWL format), latest from `purl.obolibrary.org/obo/ro.owl`
- `groups.yaml` - Groups metadata from go-site for resolving group URIs to labels

**Shared inputs** (in `target/`): `blazegraph-lego.jnl` (`LEGO_JOURNAL`; minerva's ontology journal for GPAD export, built once from go-lego.owl and never refreshed — it can lag the per-run GO) and the tests' `go_20250601.json`

**Pipeline outputs** (in `target_YYYYMMDD/`):
- `models_split/` - Split GO-CAM models (one evidence per edge)
- `models_split_orig/` - Original models (for comparison)
- `blazegraph-dev.jnl` - Blazegraph journal with split models
- `blazegraph-prod.jnl` - Blazegraph journal with original models
- `gpad_export_dev.gpad` - GPAD export from split models
- `gpad_export_prod.gpad` - GPAD export from original models
- `gpad_diff.txt` - Diff between prod and dev GPADs
- `blazegraph-full.jnl`, `gpad_export_full/` - Issue #30: every model in `MODELS_DIR` (unsplit) and one GPAD per model (`make gpad_export_full`)
- `gpad_sae/`, `sae_model_ids_YYYYMMDD.txt`, `sae_models_YYYYMMDD.tsv`, `sae_model_titles.tsv` (Model ID → Title lookup for the selected models, IDs without `gomodel:`), `sae_model_title_changes.tsv` (the selected models' rows of `title_changes.tsv`, same IDs), `sae_excluded_YYYYMMDD.tsv`, `sae_gpad_missing_YYYYMMDD.txt`, `sae_gpad_header_only_YYYYMMDD.txt`, `sae_gpad_export_provenance.txt` - Issue #30 selection outputs (`export_sae_gpads.sh`)
- `ro_current.json` (`RO_JSON`; RO as obographs JSON from `purl.obolibrary.org/obo/ro.json`, for gocamgen), `non_std_pass.log` (output of the report pass when it runs in the background) - Issue #30, written by `export_sae_gpads.sh`
- `models_sae/` (regenerated TTLs of the `converted` models only), `models_sae_incomplete/`, `gocamgen_results_YYYYMMDD.tsv` (`Model ID`, `Status` = `converted` | `incomplete` | `failed` | `no_annotations`, `Annotations`, `Detail`), `gocamgen_failures_YYYYMMDD.tsv` (the non-`converted` rows), `gocamgen.log`, `gocamgen_provenance.txt` (ontobio commit, counts; `committed_branch`/`committed_commit` once committed) - Issue #30 GPAD -> TTL step (`gocamgen_sae_models.sh`)
- `models_sae_qc_YYYYMMDD.tsv` (`Model ID`, `Status` = `clean` | `rows` | `error`, then one column per query with its number of result rows), `models_sae_qc_rows_YYYYMMDD.tsv` (`Model ID`, `Query`, `Result` = `variable=value; ...`; an `error` row per model that could not be checked) - Issue #30 QC step (`qc_sae_models.sh`); removed when `gocamgen_sae_models.sh` replaces `models_sae/`
- `blazegraph-sae.jnl`, `gpad_roundtrip/`, `gpad_roundtrip_diff_YYYYMMDD.tsv`, `gpad_roundtrip_diff_details_YYYYMMDD.txt` - Issue #30 optional round-trip check (`roundtrip_sae_models.sh`, `make gpad_roundtrip`)
- `reports/` - copies of every issue #30 report plus `SUMMARY.txt` (counts per step, one line per file), `FILTERS.txt` (every filter of the run in order with counts: report-pass skips → SAE selection, per reason and per group → GPAD export → GPAD -> TTL → commit) and, after the commit step, `pr_body.md` (`collect_sae_reports.sh`)
- `report_pass_skipped_YYYYMMDD.tsv` (`SKIPPED_MODELS_REPORT`; `--skipped-models-report`, written by `make non_std`) - the model files that are **not** in the statistics report, with why: columns `Model ID` (`gomodel:`), `Reason` (`skip_prefix` | `skip_list` | `not_in_model_id_list` | `modelstate_delete`), `Detail` (the prefix, or the list file)
- `noctua_models_graph_counts_YYYYMMDD.tsv` - Statistics report (`--report-file`; **extended by default** — see below; use `--basic-report` for the 12 base columns only)
- `models_split_criteria_failures_YYYYMMDD.tsv` - Criteria failure report
- `remainders_report_YYYYMMDD.tsv` - Bucketed remainders report (`--remainders-report`; nested-extension / multi-MF-BP / ECO-differs triage)
- `make non_std` writes `remainders_report_YYYYMMDD.tsv`, `noctua_models_graph_counts_YYYYMMDD.tsv`, and `models_split_criteria_failures_YYYYMMDD.tsv` (same names as above) plus `remainders_report_YYYYMMDD.log` and `title_changes.tsv` (`--title-changes-report`), from its own report-only `gocam_ttl.py` pass: no `--split-evidence`, no model output, and it never builds `models_split`. It passes `--reference-only-evidence` (`inconsistent_evidence` fires only when the evidence reference differs) by default: `REFERENCE_ONLY_EVIDENCE ?= 1`, and `0` or empty, on the command line or in the environment, leaves the flag out. The Makefile normalizes the setting to `REFERENCE_ONLY` (`1`/`0`; `make -s print-REFERENCE_ONLY`), which `export_sae_gpads.sh` records as `reference_only_evidence=` in its provenance and prints at step 1. It is a file target on the remainders report (written last by `gocam_ttl.py`, so a failed or interrupted pass reruns) and is **skipped when up to date**; `target_YYYYMMDD/.non_std_mode` records the reference-only mode, `MODELS_DIR`, `SKIP_LIST`, `SKIP_PREFIXES` and the title-changes and skipped-models paths, and changing any of them reruns it (so a folder from before the title-changes or skipped-models report gets one). The file-name prefixes every `gocam_ttl.py` target skips are the Makefile's `SKIP_PREFIXES := SYNGO R-HSA YeastPathways` (`make -s print-SKIP_PREFIXES`). Known limit: `models_split`/`fix_nested_anatomy` write the same report names, so after one of them runs, a same-day `non_std` in the same reference-only mode sees the reports as up to date. The Makefile runs Python as `$(PYTHON)` (`python3`; override on the command line only — an exported `PYTHON` is ignored)

**Statistics report columns** (`--report-file`):

`--report-file` is **extended by default** (base 12 columns + triage columns). Pass `--basic-report` to restrict output to the 12 base columns only.

**Base columns (always present):**
- Model ID, Title - Model identifier and title
- Standard Annotations - Count of annotations passing all checks
- Non-Standard Annotations - Count of annotations failing one or more checks
- Multi-Evidence Annotations - Count of **all** annotations (standard **and** non-standard) with >1 evidence on any edge
- Mixed Annotation Type - "Yes" if model has both standard and non-standard annotations
- MF-causal->MF Edges - Count of causal MF→MF **links** in non-standard annotations: explicit causal edges (RO:0002418 family, MF→MF) **plus** implicit MF→chemical→MF chains (`MF1 ─has_output→ M ←has_input─ MF2` on a shared molecule individual, either end possibly asserted molecule→MF with the inverse relation; gocam-py `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`). Counts links, not the edges composing them — a chain is ≥2 edges but 1 link (e.g. `6348a65d00001281` = 2) An MF→MF edge with a non-causal relation (`part_of`, `has_part`, ...) is **not** counted here. The SAE selection (`export_sae_gpads.sh`) reads this column
- MF->MF Edges - Count of **all** MF→MF links in the model, standard and non-standard annotations alike: every explicit MF→MF edge whatever its relation (the causal family **and** `part_of`, `has_part`, ...) plus the same implicit chains. This is what gocam-py connects activities by (it makes a causal association of every MF→MF fact), so it is ≥ `MF-causal->MF Edges`; e.g. `57c4867e00000002` = 0 causal, 5 here (five `MF ─part_of→ MF` edges). Informational only: these links fail no check and the SAE selection ignores the column
- Edges w/o Evidence - Count of edges (OWL axioms with GO-CAM relations) that have no `lego:evidence` triple
- Model State - Model state from `http://geneontology.org/lego/modelstate` (e.g., "production", "development")
- Groups - Pipe-separated list of contributing groups from `http://purl.org/pav/providedBy` (resolved to labels if `--groups-yaml` provided, e.g., "MGI", "ZFIN", "SGD"). Read from the model (Ontology) node when present; for models that record `providedBy` only on statements/evidence/axioms (no model-level triple, e.g. MGI_MGI_104518), `get_groups()` falls back to the distinct `providedBy` values found anywhere in the graph, so the column is populated rather than blank
- Multi-Evidence GO Terms - Pipe-separated list of resolved GO term labels from multi-evidence annotations. **Collected only from *standard* (splittable) multi-evidence annotations** — so this is blank for a model whose multi-evidence annotations are all non-standard, even when the "Multi-Evidence Annotations" count (which includes non-standard) is non-zero. Excludes URIs and CURIEs that couldn't be resolved to labels.

**Extended triage columns (default; omitted with `--basic-report`):**
- Nested MF Extensions - Count of annotations with nested MF extension edges
- Nested BP Extensions - Count of annotations with nested BP extension edges
- Nested CC Extensions - Count of annotations with nested CC extension edges
- Fixable (Standard) - Count of standard annotations with at least one nested anatomy edge the fixer would rewrite
- Fixable (Non-Standard) - Count of non-standard annotations whose only failed checks are nesting-attributable
- `fail:<check>` columns - One column per check name (see `CHECK_NAMES`), counting how many annotations in the model failed that check

**Note:** Models with `modelstate == "delete"` are automatically skipped during processing.

### Running the Tool

The main script is `src/gocam_unwinder/gocam_ttl.py` and can be run directly:

```bash
# Analyze a single model
python src/gocam_unwinder/gocam_ttl.py \
  -m path/to/model.ttl \
  -o target/go_20250601.json

# Analyze a folder of models
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o target/go_20250601.json

# Split evidence (unwind annotations) and save to output directory
python src/gocam_unwinder/gocam_ttl.py \
  -m path/to/model.ttl \
  -o target/go_20250601.json \
  --split-evidence \
  --output-dir output/

# Analyze with RO ontology and generate criteria failure report
python src/gocam_unwinder/gocam_ttl.py \
  -m path/to/model.ttl \
  -o target/go_20250601.json \
  -r target/ro_current.owl \
  --criteria-fail-report failures.tsv

# Skip files starting with specific prefixes (e.g., SYNGO and Reactome models)
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o target/go_20250601.json \
  --skip-prefix SYNGO \
  --skip-prefix R-HSA

# Full pipeline with groups.yaml for resolving group URIs to labels
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o target/go_current.json \
  -r target/ro_current.owl \
  --groups-yaml target/groups.yaml \
  --split-evidence \
  --output-dir output/ \
  --report-file report.tsv \
  --criteria-fail-report failures.tsv \
  --remainders-report remainders.tsv \
  --date-change-report date_changes.tsv

# Restrict --report-file to the 12 base columns (no extended triage)
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o target/go_current.json \
  --report-file report.tsv \
  --basic-report

# Reporting only: judge evidence consistency on the reference (dc:source, e.g. PMID)
# alone, ignoring ECO / contributor / other evidence metadata. Combining with
# --split-evidence is a hard error (the CLI exits with a message).
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o target/go_current.json \
  -r target/ro_current.owl \
  --reference-only-evidence \
  --report-file report.tsv \
  --remainders-report remainders.tsv

# Fix nested anatomy extensions (de-nest anatomy targets onto the extension-start node)
# Writes only the models that were changed to --output-dir; --nested-fix-report is optional.
# Independent of --split-evidence — combining the two in one invocation is a hard error
# (the CLI exits with a message). Run them as separate passes / Makefile targets.
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o target/go_current.json \
  -r target/ro_current.owl \
  --fix-nested-anatomy \
  --output-dir output/ \
  --nested-fix-report nested_fixes.tsv
```

**Report flag summary:**

| Flag | Report emitted | When available |
|---|---|---|
| `--report-file PATH` | Model stats (extended by default) | always |
| `--basic-report` | Restricts `--report-file` to base 12 columns | always |
| `--criteria-fail-report PATH` | Per-edge standard-annotation criteria failures | always |
| `--remainders-report PATH` | Bucketed non-standard/nested-extension triage | always |
| `--skipped-models-report PATH` | Model files not in the statistics report, with the reason (`skip_prefix`, `skip_list`, `not_in_model_id_list`, `modelstate_delete`); the same counts are printed at the end of the run (`Model files (.ttl) found`, one `Skipped, ...` line per rule, `Models reported`) — on stdout, or stderr when the statistics report itself goes to stdout | always |
| `--title-changes-report PATH` | Models whose reported title differs from their `dc:title`: columns Model ID (`gomodel:`), Title (as reported), Original Title (`\t` `\n` `\r` `\\` escaped), Change (`flattened` = tabs/line breaks made spaces; `kept` + `dropped` rows when a model has several titles) | always |
| `--date-change-report PATH` | Evidence date updates during splitting | only with `--split-evidence` |
| `--nested-fix-report PATH` | Anatomy-extension rewrite/delete log (has an `Action` column) | only with `--fix-nested-anatomy` |
| `--reference-only-evidence` | No new report — relaxes the `inconsistent_evidence` check (reference-only matching) for every classification-derived report | **not** with `--split-evidence` (hard error) |

**`--fix-nested-anatomy` mode:** For each annotation, finds extension edges where **both** endpoints are anatomical structures (anatomy ontologies or GO cellular components) and whose source is not the lead-aspect primary GO term (i.e. genuinely *nested*, such as `BP ─occurs_in→ CL ─part_of→ EMAPA`). Each qualifying edge is then handled one of two ways, per `action`:

- **rewrite** (re-point): when the extension chain is *re-pointable* — its chain-start relation (the direct extension edge leaving the backbone) is `occurs_in`, `part_of`, or `is_active_in` **and** every other relation in the chain (intermediate hops plus the nested edge itself) is `part_of` (`_nested_chain_is_repointable()`). The edge's source becomes the annotation's **extension-start individual** — the backbone individual where that extension chain departs, found by `_extension_chain_start()` — and its relation is inherited from the direct extension edge leaving that individual (typically `occurs_in` for MF/BP-led and `part_of` for CC-led). In the common case the extension-start individual *is* the lead-aspect primary; it differs when the chain departs from another backbone node (e.g. `5fb9cc0600000760`, where a `root-MF ─occurs_in→ CC ─part_of→ CC` chain de-nests onto the root MF, not the BP primary).
- **delete**: when the chain departs the backbone via any other relation (e.g. `results_in_specification_of`/RO:0002356, as in `5c4605cc00000891`). Re-pointing would inherit that non-containment relation and fabricate a wrong edge (`BP ─results_in_specification_of→ deep-anatomy`), so the nested edge is **deleted** instead — its assertion triple and reified `owl:Axiom` bnode (`GoCamGraph.delete_edge()`, which returns the axiom's evidence-individual URIs). Any individual left orphaned by the deletion — the anatomy target **and** the edge's evidence individuals (the ECO nodes) — is then removed (`prune_orphan_individuals()`), so no dangling anatomy or evidence individual remains. The direct extension leaving the backbone (e.g. `BP ─results_in_specification_of→ region`) and its own evidence are kept.

Each qualifying edge is handled independently; intermediate direct extensions (e.g. `BP ─occurs_in→ CL`) are kept. Annotations whose anatomy region has more than one attachment point (boundary edge) to the rest of the model — the hallmark of a complex developmental subgraph — are left entirely unchanged (and still appear in the remainders report as `Fixable=No`). Only models with at least one rewrite or deletion are written. The fix is idempotent (a second run is a no-op). `--nested-fix-report` columns: Model ID, Title, Lead Aspect, Primary Term, Old Source, Old Relation, Target, New Source, New Relation, **Action** (`rewrite`/`delete`; New Source / New Relation are blank for `delete` rows, and New Source is the extension-start individual's term for `rewrite` rows, which can differ from Primary Term). This mode is an **independent** transformation of the source models: it reads the source corpus directly (not the split output) and is mutually exclusive with `--split-evidence` in a single invocation (combining them is a hard error). The Makefile exposes it as the standalone `fix_nested_anatomy` target, which writes to its own `$(TARGET_DIR)/models_nested_fixed` directory — so running it alongside the split pipeline never conflicts.

### Issue #30 step scripts

The SAE re-ingest is four shell steps sharing one run folder; `docs/sae-pipeline.md` is the operator runbook.

- **`sae_common.sh`** (sourced, not run): `die`/`warn`/`step`, `prov_value <file> <key>`, `count_lines`, `count_status`, and `sae_resolve_run <marker> <step>`, which sets `DATE` (default: the newest `target_*/<marker>` with a `finished=` line) and `TARGET_DIR` (`$REPO_DIR/target_$DATE`, or `SAE_TARGET_DIR` when set — tests use that, and it then requires `DATE`). Host-side scripts get their paths from it, not from `make print-...`, so they need no `make`.
- **`export_sae_gpads.sh`**: downloads the ontologies first, then runs the report pass (`make non_std`) in the background while minerva loads the journal and exports GPAD (`SAE_PARALLEL=0` runs them in turn); a failed report pass fails the run after the export, with the tail of `non_std_pass.log`, and the EXIT trap kills the background pass's whole process tree (`kill_tree`, via `pgrep -P`). `docker/run_sae.sh` forwards `SAE_PARALLEL`.
- **`gocamgen_sae_models.sh`**: runs ontobio's `bin/validate.py gpads2gocams` (from the checkout at `ONTOBIO_DIR`, default `../ontobio`, put first on `PYTHONPATH`) over `gpad_sae/` with `--model_annotations_dir` = the models dir recorded in the export's provenance. Refuses an unfinished export and a noctua-models checkout that is no longer at the exported commit (`ALLOW_MODELS_MOVED=1`). Records the export it converted as `export_finished=` in `gocamgen_provenance.txt`; `sae_require_current_gocamgen` (in `sae_common.sh`, used by the commit and round-trip steps) refuses when the export was re-run since. Passes `--model_comment` so every new model gets one more model-level `rdfs:comment` (next to the original's comments) saying it went through this process: `MODEL_COMMENT`, default `Model derived from GPAD output as part of standard annotation/GO-CAM splitting. <MODEL_COMMENT_DATE>.` with `MODEL_COMMENT_DATE` defaulting to today (`YYYY-MM-DD`, checked); an empty `MODEL_COMMENT` adds none; a multi-line one, or an ontobio whose `validate.py` lacks `--model_comment`, is refused before anything runs. The comment is recorded as `model_comment=` in `gocamgen_provenance.txt`. Converts into `models_sae.tmp/` and renames it to `models_sae/` only after checking one result row per GPAD and that the TTLs written are exactly the `converted` IDs. `JOBS` = worker processes (default CPUs, max 8).
- **`commit_sae_models.sh [--dry-run]`**: needs only bash and git. Checks everything first (GPAD -> TTL finished, not already committed, checkout at the exported commit, no uncommitted/untracked files under the models dir, nothing staged anywhere in the checkout (`git commit` takes the whole index), branch absent, every TTL replaces an existing file), then `git checkout -b sae-reingest-<DATE>`, copies with one tar pipe, `git add`s the models dir and commits. A failed commit (e.g. a hook) restores the models dir and deletes the branch. The commit message and PR text quote the run's `model_comment` when there is one. Appends `committed_*` to `gocamgen_provenance.txt`, writes `reports/pr_body.md`, prints the `git push` / `gh pr create` commands. Never pushes.
- **`qc_sae_models.sh`**: runs every `*.rq` in `QC_QUERIES_DIR` (default `sparql/` next to the run's models dir, i.e. noctua-models' own QC queries: disconnected individuals, multiply reified edges) over each `converted` model with `src/gocam_unwinder/model_qc.py` (rdflib, one graph per model, `JOBS` processes via `multiprocessing.Pool`; `sae_default_jobs` in `sae_common.sh`). noctua-models' `check-models` workflow runs the same queries on push to master and opens an issue per model with rows its previous version lacked; a regenerated model's individuals are new, so every row is new. Rows and unreadable models are reported (`clean` | `rows` | `error`), never an error exit. Writes through `.tmp` files, then refreshes `reports/` (a "QC queries" block in `SUMMARY.txt` with per-status and per-query counts). `docker/run_qc.sh` mounts the models' git checkout (or `QC_QUERIES_DIR`) read-only; `docker/run_pipeline.sh` runs it after `run_gocamgen.sh`.
- **`roundtrip_sae_models.sh`**: `make gpad_roundtrip` (journal `blazegraph-sae.jnl` from `models_sae/`, GPAD per model into `gpad_roundtrip/`), then `src/gocam_unwinder/gpad_roundtrip.py` compares each converted model's GPAD with `gpad_sae/<id>.gpad` (header and blank lines dropped, order ignored, duplicates counted): `identical` | `different` | `missing_roundtrip` | `missing_original`. Differences do not fail the script.
- **`collect_sae_reports.sh`**: copies the reports that exist into `reports/`, removes its copy of one that is gone, writes `SUMMARY.txt` and `FILTERS.txt`; leaves `pr_body.md` alone. `FILTERS.txt` (`write_filters`) is the run's funnel, each line a rule and the number of models it stopped, `=` lines what went on: model files → report-pass skips (per prefix from the provenance's `skip_prefixes=`, `SKIP_LIST`, modelstate `delete`; from `report_pass_skipped_<DATE>.tsv`) → SAE selection (the members of `SAE_GROUPS`, `ALLOWED_EXTRA_GROUPS` and `MF_CAUSAL_EXEMPT_GROUPS` as the run used them, each with one line on what the list is for — `group_list`, `(none)` when empty; then per `Reason` of `sae_excluded`, `group_not_allowed` broken down per disallowed group; selected per `Selection` and per `Groups`) → GPAD export → GPAD -> TTL statuses → commit. Columns are found by header name. It notes model files it cannot account for, and says so when a run folder has no skipped-models report. `export_sae_gpads.sh` and `gocamgen_sae_models.sh` print it at their end.
- **`docker/common.sh`** (sourced by `run_gocamgen.sh`, `run_qc.sh` and `run_roundtrip.sh`; `run_sae.sh` does not use it): builds the same `docker run` arguments as `run_sae.sh`. `run_gocamgen.sh` mounts the models' git checkout and the ontobio checkout read-only; it forwards `MODEL_COMMENT` when set and always passes `MODEL_COMMENT_DATE` (default: the host's date — the container's clock is UTC); `run_pipeline.sh` fixes `DATE` once and runs `run_sae.sh`, `run_gocamgen.sh`, then `run_qc.sh`; `check_setup.sh` only looks (its one `docker run` is a `getent hosts` DNS probe) and fails for an ontobio without the `gpads2gocams` command or its `--model_comment` option.

Tests: `tests/sae_fakes.py` (a finished export in a temp run folder, a real temp git repo as noctua-models, a fake python playing `validate.py gpads2gocams`, a fake `bin/validate.py` text `FAKE_VALIDATE_PY` holding what the scripts grep for), `tests/test_gocamgen_sae_models.py`, `tests/test_commit_sae_models.py`, `tests/test_collect_sae_reports.py`, `tests/test_gpad_roundtrip.py`, `tests/test_model_qc.py` and `tests/test_qc_sae_models.py` (real rdflib over small TTLs from `tests/qc_fakes.py`, with copies of noctua-models' two queries in `tests/data/qc_queries/`), `tests/test_docker_pipeline_scripts.py` (the wrappers are copied into `tmp_path` because they look for `target_*/` next to themselves; fake `docker`).

## Planning

When writing implementation plans, use the template at `docs/plans/PLAN-TEMPLATE.md`. Save plans to `docs/plans/YYYY-MM-DD-<feature-name>.md`.

## Architecture

### Helper Functions

**`get_relation_descendants(ro_graph, root_relation_uri)`** (`src/gocam_unwinder/gocam_ttl.py:26-59`)
- Extracts all descendants of a given relation from an already-parsed RO ontology graph
- Uses BFS traversal of `rdfs:subPropertyOf` to find child relations
- Takes an `rdflib.Graph` (not a file path) to avoid redundant parsing
- Returns a set of URIs (as strings) including the root and all descendants

### Core Components

**GoCamGraph** (`src/gocam_unwinder/gocam_ttl.py:113-542`)
- Main data structure representing a GO-CAM model
- Wraps an rdflib.Graph and extracts structured annotation information
- Key properties:
  - `model_id`: Model URI (e.g., "http://model.geneontology.org/MGI_MGI_1100089")
  - `title`: Model title
  - `modelstate`: Model state from `http://geneontology.org/lego/modelstate` (e.g., "production", "development", "delete")
  - `groups`: List of contributing groups from `http://purl.org/pav/providedBy` (resolved to labels if lookup available). Sourced from the model node, with a fallback to statement/evidence/axiom-level `providedBy` when the model node has none (see `get_groups()`)
- Key methods:
  - `get_model_id()`, `get_title()`, `get_modelstate()`, `get_groups()`: Extract model-level metadata. `get_groups()` prefers the model (Ontology) node's `providedBy` but falls back to the distinct `providedBy` values found anywhere in the graph (statements/evidence/axioms) when the model node carries none — so group provenance is still reported for models that omit the model-level triple (de-duplicated and sorted in the fallback path)
  - `get_title_changes()`: `(title, original, change)` rows for how the reported title differs from the model's `dc:title` values — `flattened` (the kept title's tabs/line breaks were made spaces by `flatten_title()`), or `kept` + one `dropped` row per other title (same text counted once); `[]` when reported as is. Written by `--title-changes-report` (originals escaped with `escape_tsv_text()`)
  - `extract_standard_annotations()`: Identifies and groups connected edges into StandardAnnotation objects
  - `get_evidence_metadata()`: Extracts metadata signature from evidence individuals for grouping
  - `group_evidence_by_metadata()`: Groups evidence across edges by identical metadata
  - `split_evidence_and_write_ttl()`: Splits multi-evidence annotations by evidence groups
  - `rewrite_edge_source_and_relation(bnode_id, old_source, old_property, target, new_source, new_property)`: Low-level mutation that re-points an edge's source individual and relation, updating **both** the assertion triple and its reified `owl:Axiom` blank node (annotatedTarget, evidence, dates, contributors preserved; the axiom bnode is updated only if it exists). Used by the `--fix-nested-anatomy` mode's `rewrite` action to de-nest anatomy extensions onto the extension-start individual (chosen by `plan_nested_anatomy_fixes` via `_extension_chain_start`)
  - `delete_edge(bnode_id, source, property, target)`: Low-level mutation that removes an edge entirely — its assertion triple **and** its whole reified `owl:Axiom` bnode (`self.g.remove((bnode, None, None))`, so the `lego:evidence` links, dates, contributors go too). **Returns the axiom's evidence-individual URIs** (captured before the bnode is removed) so the caller can add them to the orphan-prune candidates. Used by the `--fix-nested-anatomy` mode's `delete` action for nested edges whose chain is not re-pointable. Orphaned endpoints and evidence nodes are cleaned up separately by `prune_orphan_individuals()`
  - `prune_orphan_individuals(candidate_uris)`: After edge deletions, removes each candidate individual that no longer participates in any edge (`_individual_has_edges()` — not the object of any remaining triple and not the subject of any outgoing OBO-namespace relation), deleting all triples with it as subject. `main()` passes the deleted edges' endpoints **and** the evidence individuals returned by `delete_edge()`. Called once after all `delete_edge()` calls so multi-hop chains resolve in a single pass. Returns the list of pruned URIs

**StandardAnnotation** (`src/gocam_unwinder/gocam_ttl.py:43-68`)
- Represents a connected component of edges forming a single annotation unit
- Contains a dictionary of edges (keyed by bnode ID) and a set of individuals
- Edges are connected via their source/target URIs to form annotation graphs
- `mf_causal_links`: list of `MfCausalLink` (default `[]`), set by the `mf_causal_mf` check from `find_mf_causal_links()`; the stats report's `MF-causal->MF Edges` sums its length over non-standard annotations
- `mf_mf_links`: list of `MfCausalLink` (default `[]`), set alongside it from `find_mf_mf_links()` — every MF→MF link, causal or not; the stats report's `MF->MF Edges` sums its length over **all** annotations

**MfCausalLink** (frozen dataclass, `src/gocam_unwinder/gocam_ttl.py`)
- One MF→MF connection (causal or, in `mf_mf_links`, of any relation): `kind` (`"explicit"` | `"implicit"`), `source_uri` / `target_uri` (upstream / downstream MF individuals), `via` (explicit: relation URI; implicit: shared molecule individual URI), `bnode_ids` (frozenset of composing edge bnode IDs — 1 for explicit, ≥2 for implicit)

**StandardAnnotationEdge** (`src/gocam_unwinder/gocam_ttl.py:22-41`)
- Represents a single RDF axiom (blank node) with:
  - Source and target URIs (individuals)
  - Property URI (relation)
  - List of evidence URIs
  - Source and target types (GO terms, etc.)

**GoCamGraphBuilder** (`src/gocam_unwinder/gocam_ttl.py:545-680`)
- Factory class that parses GO-CAM models with GO ontology context
- Constructor: `GoCamGraphBuilder(ontology_path, ro_ontology_path=None, groups_yaml_path=None, resolve_labels_api=True, reference_only_evidence=False)` — `reference_only_evidence` (stored as `self.reference_only_evidence`, set by `--reference-only-evidence`) makes the `inconsistent_evidence` check match evidence on `dc:source` only
- Stores parsed ontologies and lookups for reuse:
  - `self.ontology`: GO ontology (via ontobio) for term lookups and MF classification
  - `self.ro_ontology`: RO ontology as rdflib.Graph (if provided) for causal relation hierarchy and labels
  - `self.groups_lookup`: Dict mapping group URIs to labels (from groups.yaml, if provided)
- Class constants:
  - `GP_NAMESPACE_KEYS`: Allowlist of gene-product namespace keys (mgi, sgd, uniprot, etc.)
  - `CAUSALLY_UPSTREAM_OF_OR_WITHIN`: Root URI for the causal relation family (RO:0002418)
  - `IMPLICIT_CAUSAL_UPSTREAM_RELATIONS` / `IMPLICIT_CAUSAL_DOWNSTREAM_RELATIONS`: frozensets of full OBO PURLs for implicit MF→chemical→MF chains — upstream `has_output` RO:0002234, `has_primary_output` RO:0004008; downstream `has_input` RO:0002233, `has_primary_input` RO:0004009, `has_small_molecule_regulator/activator/inhibitor` RO:0012000/1/2. Their full cross product is exactly gocam-py's `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS` (`src/gocam/utils.py`). Fixed IRIs — not derived from RO
  - `IMPLICIT_CAUSAL_INVERSE_UPSTREAM_RELATIONS` / `IMPLICIT_CAUSAL_INVERSE_DOWNSTREAM_RELATIONS`: the same associations asserted molecule→MF (subject = molecule) — upstream `output_of` RO:0002353; downstream `input_of` RO:0002352, `is_small_molecule_regulator/activator/inhibitor_of` RO:0012004/5/6. Mirrors gocam-py's `MOLECULAR_ASSOCIATION_INVERSE_PROPERTIES` (`src/gocam/translation/minerva_wrapper.py`), which turns each into its MF-subject inverse before chains are built (e.g. `60ff660000000007`'s `CHEBI ─is_small_molecule_activator_of→ MF`). No inverse exists for `has_primary_input/output`
  - `ACTS_UPSTREAM_OF_OR_WITHIN`: Root URI for the acts-upstream family (RO:0002264), used for checks #4 and #5
  - `ROOT_GO_TERMS`: Set of the three GO aspect root PURLs (MF GO:0003674, BP GO:0008150, CC GO:0005575)
  - `ANATOMY_NAMESPACE_KEYS`: Set of anatomy-ontology namespace keys (cl, uberon, emapa, wbbt, fbbt, zfa, ma, po)
  - `COMPLEX_CC_ROOT` / `ANATOMICAL_CC_ROOTS`: CURIEs of the top CC is_a branches used by `_cc_branch` for the #3 GP→CC relation split (`GO:0032991`; `GO:0110165`, `GO:0044423`)
- Cached relation URIs (set in `__init__`): `rel_enabled_by`, `rel_contributes_to`, `rel_has_input`, `rel_has_output`, `rel_part_of`, `rel_located_in`, `rel_is_active_in`, `rel_occurs_in`; also `acts_upstream_relations` (set of RO:0002264 descendants, empty without RO) and `mf_bp_valid_relations` (combined set of valid MF→BP relations for the #11 cardinality check)
- Key methods:
  - `parse_ttl()`: Parses a TTL file, extracts model metadata (including modelstate and groups with label resolution), and applies filtering
  - `uri_is_molecular_function()`: Checks if a URI is a molecular function using GoAspector
  - `uri_is_biological_process()`: Checks if a URI is a biological process using GoAspector
  - `uri_is_cellular_component()`: Checks if a URI is a cellular component using GoAspector
  - `uri_is_causal_relation()`: Checks if a URI is a causal relation (descendant of RO:0002418)
  - `find_mf_causal_links(annot)`: Returns the annotation's causal MF→MF links as a sorted `List[MfCausalLink]` (by kind, source, via, target). **Explicit**: one link per edge whose relation is in the RO:0002418 family with MF source and target types (`uri_is_molecular_function`); only when RO is loaded (`self.causal_relations` non-empty). **Implicit**: an upstream edge and a downstream edge between an MF and the **same molecule individual** — MF→molecule with the `IMPLICIT_CAUSAL_*` sets, or molecule→MF with the `IMPLICIT_CAUSAL_INVERSE_*` sets (the MF end is the edge's target; the MF type is checked on whichever end is the MF) (never matched by CHEBI class), from different MF individuals (self-loops excluded); one link per distinct `(MF1, molecule, MF2)`, its `bnode_ids` the union of the composing edges. Not RO-gated. No `enabled_by` requirement (unlike gocam-py, matching the explicit check). Called by the `mf_causal_mf` check
  - `find_mf_mf_links(annot)`: The same list plus one explicit link per MF→MF edge of **any** relation (not RO-gated) — every MF→MF link, as gocam-py's `_process_causal_associations` (`src/gocam/translation/minerva_wrapper.py`) sees them. Stored on `StandardAnnotation.mf_mf_links` for the `MF->MF Edges` column; fails no check. Both methods delegate to `_find_mf_links(annot, any_relation)`
  - `_gene_product_namespace_key()`: Maps an entity type URI to a gene-product namespace key (e.g. `http://identifiers.org/mgi/...` → `mgi`, the compact form `http://identifiers.org/PomBase:...` → `pombase`, ComplexPortal host URLs → `complexportal`, `obo/PR_...` → `pr`), or `None`. Used with the `GP_NAMESPACE_KEYS` class constant (allowlist) to identify gene products in the `invalid_gp_mf_relation` check
  - `_go_aspect()`: Returns `"MF"` | `"BP"` | `"CC"` | `None` for an individual's type node; MF resolution is `owl:complementOf`-aware via `_resolve_mf_type()`
  - `_is_root_go_term()`: Returns `True` if the type node is one of the three GO aspect root terms
  - `_is_anatomical_structure()`: Returns `True` if the type is a GO CC or has a namespace key in `ANATOMY_NAMESPACE_KEYS`; used by the #12 cardinality check
  - `_anatomy_attachment_is_simple()`: Returns `True` iff every connected anatomy region in an annotation (anatomical individuals joined by anatomy↔anatomy edges) has at most one *boundary edge* (an edge with exactly one anatomical endpoint, counted as distinct `(source, relation, target)` triples). Used by `plan_nested_anatomy_fixes()` to skip complex multi-attachment-point subgraphs.
  - `_cc_branch()`: Returns `"complex"` | `"anatomical"` | `None` — buckets a GO cellular component into its top is_a branch (protein-containing complex `GO:0032991` vs cellular anatomical structure `GO:0110165` / virion component `GO:0044423`). Drives the #3 `invalid_gp_cc_relation` branch split via the rule table's `tgt_cc_branch` constraint
  - `_category()`: Returns the disjoint endpoint category (`"MF"` | `"BP"` | `"CC"` | `"GP"` | `"ANATOMY"` | `None`) for use in the relation-validity rule table
  - `_build_relation_rules()`: Builds the declarative relation-validity rule table (list of dicts) for checks #3/#4/#5/#6/#10; RO-dependent rules (#4, #5) are appended only when an RO ontology is loaded
  - `_matches_relation_rule()`: Tests whether an edge matches a rule's src/tgt categories and root/nonroot constraints
  - `term_label()`: Looks up human-readable labels for GO/RO/BFO terms from stored ontologies
  - `filter_out_non_std_annotations()`: Applies all filtering checks and tracks failures
  - `print_non_standard_annotation_failed_checks()`: Outputs TSV report of failed checks with term labels
  - `_backbone_role()`: Returns the gene-product → MF/BP/CC backbone role of an edge (`"MF"` | `"BP"` | `"CC"` | `None`). MF = `enabled_by` with an MF source; BP = a relation in `self.mf_bp_valid_relations` (`part_of` ∪ the `acts_upstream_of_or_within` RO:0002264 family ∪ the `causally_upstream_of_or_within` RO:0002418 family) from a **root** MF (GO:0003674) to a BP; CC = `located_in`/`is_active_in` to a CC. The root-MF gate on the BP rule means a *specific* (non-root) MF `─part_of→` BP is an extension, not a BP backbone — so such annotations stay MF-led (the BP is contextual). Only the canonical "BP-only" pattern (unknown/root MF `part_of` **or** causally upstream of a BP) counts as a BP backbone. The relation set is shared with the #5 `invalid_mf_bp_relation` check so they cannot diverge; without an RO ontology it falls back to `part_of` only (the upstream/causal families require RO). Shared by `get_extension_edges()` and `get_primary_go_terms()`
  - `get_extension_edges()`: Returns the edges of a `StandardAnnotation` that are annotation extensions (i.e., `_backbone_role()` is `None`)
  - `get_primary_go_terms()`: Returns a dict mapping aspect (`"MF"`/`"BP"`/`"CC"`) to the list of primary GO term URIs identified via `_backbone_role()` (MF→source_type, BP/CC→target_type). The remainders-report "lead aspect" is picked from these keys by priority BP > CC > MF (module-level `pick_lead_aspect`), so the root-MF BP gate keeps specific-MF annotations MF-led
  - `get_primary_individuals()`: Mirror of `get_primary_go_terms()` that returns the primary *individual* URIs per aspect (MF→source_uri, BP/CC→target_uri) via the same `_backbone_role()` dispatch. The two methods are byte-for-byte parallel traversals, so for a given aspect their lists are index-aligned. Used by `plan_nested_anatomy_fixes()` for the lead-primary-count gate (an annotation whose lead aspect has 0 or >1 primary individual is skipped); the *attach target* itself now comes from `_extension_chain_start()`, not this method
  - `_walk_extension_chain(annot, edge)`: Given a nested anatomy edge, walks *backwards* through the annotation's extension edges (`get_extension_edges()`), target→source, from the edge's source to the first **backbone individual** (any endpoint of a `_backbone_role()` edge) — the *extension starting individual*, where the chain departs from the backbone. Returns `(start_uri, start_type, relations)`, where `relations` is the ordered list of property URIs traversed (nearest-first, so `relations[-1]` is the chain-start relation leaving the backbone; the nested edge's own property is *not* included). Returns `None` when the chain start is ambiguous — a traversed node has ≠1 extension-edge predecessor, a cycle is hit, or no backbone individual is reached. This chain-walk is used deliberately **instead of** the anatomy-region boundary edge: in a CC-led annotation the primary CC is itself anatomical and is absorbed into the anatomy region, so a boundary-edge approach would wrongly attach to the GP — the walk correctly stops at the CC. Consumed by `plan_nested_anatomy_fixes()`
  - `_extension_chain_start(annot, edge)`: Thin wrapper over `_walk_extension_chain()` returning `(start_uri, start_type, relation_uri)`, where `relation_uri` is the chain-start relation `relations[-1]` (the property of the direct extension edge leaving the backbone). Returns `None` on the same ambiguity conditions
  - `_nested_chain_is_repointable(edge, relations)`: Decides whether a nested anatomy edge may be de-nested by **re-pointing** (vs. deleting). Returns `True` iff the chain-start relation (`relations[-1]`) is `occurs_in`, `part_of`, or `is_active_in` **and** every other relation in the chain — the intermediate hops (`relations[:-1]`) and the nested edge's own `property_uri` — is `part_of`. Chains that depart via any other relation (e.g. `results_in_specification_of`) return `False` → the caller deletes them
  - `plan_nested_anatomy_fixes(gocam)`: Builds the fix plan for the `--fix-nested-anatomy` mode. For every annotation (standard and non-standard), finds nested extension edges (`find_nested_extensions()`) whose source and target types are **both** anatomical structures (`_is_anatomical_structure()`), and emits one instruction dict per edge with an `action`: **`"rewrite"`** when `_nested_chain_is_repointable()` — re-pointing the edge onto the **extension-start individual** returned by `_extension_chain_start()` (the backbone individual where that edge's chain departs — *not* necessarily the lead-aspect primary), with the new relation inherited from the direct extension edge leaving that individual; **`"delete"`** otherwise (chain departs via a non-containment relation) — `new_source_uri`/`new_property_uri`/`new_source_type` are `None`, and the edge is dropped by `delete_edge()` + `prune_orphan_individuals()`. Annotations whose lead aspect has 0 or >1 primary individual are skipped with a warning (lead-primary-count gate, via `get_primary_individuals`); a nested edge whose chain start is ambiguous (`_walk_extension_chain` returns `None`) is skipped individually with a warning. An additional **attachment gate** (`_anatomy_attachment_is_simple`) skips the *entire* annotation when any connected anatomy region attaches to the rest of the model through more than one *boundary edge* (an edge with exactly one anatomical endpoint — e.g. a primary `occurs_in` placement plus a stray `results_in_development_of` from another BP). This leaves complex, richly-connected developmental subgraphs (e.g. `5745387b00001376`) unfixed while the simple single-attach chains stay fixable. Instruction-dict keys: `model_id, title, lead_aspect, primary_term, bnode_id, old_source_uri, old_property_uri, target_uri, new_source_uri, new_property_uri, new_source_type, old_source_type, target_type, action`. Consumed in `main()` by `GoCamGraph.rewrite_edge_source_and_relation()` (rewrite) or `delete_edge()` + `prune_orphan_individuals()` (delete)

**Module-level helpers** (`src/gocam_unwinder/gocam_ttl.py`) — `ASPECT_PRIORITY = ("BP", "CC", "MF")`, `pick_lead_aspect(primary_terms)` (first aspect in `ASPECT_PRIORITY` present in the dict, or `None`), and `find_nested_extensions(annot, builder)` (returns `(lead_aspect, nested_edges)`, where `nested_edges` are extension edges whose `source_type` is not in the lead aspect's primary URI set). These live in `gocam_ttl.py` and are imported by the new `remainders_report.py` module so both the `--fix-nested-anatomy` fixer and the remainders-report bucketing share one definition.

**Remainders report** (`gocam_ttl.py --remainders-report`; bucketing logic in `src/gocam_unwinder/remainders_report.py`) — a triage TSV produced by `gocam_ttl.main()` in the same single-parse run as the stats and criteria reports. Columns: `Model ID, Title, Bucket, Source, Predicate, Target, Fixable, ECO Codes, Groups`. `Bucket` is the edge's triage class (`nested_mf_extensions` / `nested_bp_extensions` / `nested_cc_extensions`, `multi_mf_same_bp`, `multi_bp_same_mf`, `extension_eco_differs`). `Fixable` is `Yes`/`No` indicating whether `--fix-nested-anatomy` would act on that edge at all — either **rewrite** (re-point) or **delete** it (a both-anatomical nested edge whose chain is not re-pointable, e.g. it departs the backbone via `results_in_specification_of`, is still `Fixable=Yes` because the fixer deletes it). It is sourced from `builder.plan_nested_anatomy_fixes(gocam, warn=False)` bnode-id membership (the set is computed **once per model**, then every `rows.append` site sets `"Yes" if <edge bnode> in fixable_bnodes else "No"`), so it cannot diverge from the fixer and captures the planner's full qualification — both endpoints anatomical **and** the annotation's lead aspect having exactly one primary individual. Consequently a both-anatomical nested edge can still read `No` when its annotation has an ambiguous (0 or >1) attach point (e.g. `57c82fad00000252`'s `nucleus ─part_of→ WBbt`). A both-anatomical nested edge can also read `No` when its annotation's anatomy region has more than one attachment point (e.g. `5745387b00001376`, where the camera-type-eye / lens / epithelial-cell anatomy nodes each carry a `results_in_development_of`/`results_in_morphogenesis_of` edge from a developmental BP) — `plan_nested_anatomy_fixes` skips such complex subgraphs via `_anatomy_attachment_is_simple`. `warn=False` suppresses the planner's per-annotation skip warnings during report generation (matching `compute_model_stats`). Tested by `test_remainders_report_fixable_column`, which invokes `gocam_ttl.main()` with `--remainders-report` end-to-end against `resources/test/` (monkeypatching `gocam_unwinder.gocam_ttl.GoCamGraphBuilder` to the session `builder` to avoid re-parsing the GO ontology) and asserts the column on five ground-truth rows.

**`load_groups_lookup(groups_yaml_path)`** (`src/gocam_unwinder/gocam_ttl.py:65-88`)
- Loads groups.yaml from go-site and creates a URI → label lookup dictionary
- The groups.yaml file contains entries like: `{id: "http://informatics.jax.org", label: "MGI"}`
- Returns dict mapping group URIs to their labels (e.g., `{"http://informatics.jax.org": "MGI"}`)

**`remainders_report` module** (`src/gocam_unwinder/remainders_report.py`)
- Houses the bucketing/classification logic for the `--remainders-report` TSV; lives inside the package so it is importable regardless of working directory
- Public functions:
  - `collect_model_remainders(builder, gocam) -> (rows, bucket_hits)`: per-model entry point called from `gocam_ttl.main()`. Runs full bucketing (nested `<aspect>` extensions, `multi_mf_same_bp`, `multi_bp_same_mf`, `extension_eco_differs`, `unclassified`) for one already-parsed model and returns its TSV rows plus annotation-level `bucket_hits` for the end-of-run summary
  - `classify_multiple_mf_bp(annot)`: sub-classifies a `multiple_mf_bp` failure as `"same_bp"`, `"same_mf"`, or `None`
  - `has_differing_eco_types(annot, gocam)`: returns `True` if edges in the annotation carry evidence with different ECO types
  - `get_eco_types_for_annot(annot, gocam)`: returns the set of ECO type URIs across all evidence in an annotation
  - `write_remainders_tsv(path, rows)`: writes the header + row list to the given file path
  - `print_bucket_summary(bucket_hits, total_non_std)`: prints the end-of-run bucket summary to stdout
- `REMAINDERS_HEADER` constant: `["Model ID", "Title", "Bucket", "Source", "Predicate", "Target", "Fixable", "ECO Codes", "Groups"]`
- Imported **locally inside `gocam_ttl.main()`** (not at module top) to avoid an import cycle — this module imports `find_nested_extensions` from `gocam_ttl`, which is only fully defined once `gocam_ttl` finishes loading

### Key Algorithm: Standard Annotation Extraction

The `extract_standard_annotations()` method (lines 334-393) implements a union-find-like algorithm:

1. Calls `extract_edges()` which discovers all OWL axiom edges — both those with evidence and those without (Issue #14). Edges without evidence are filtered to only include OBO namespace relations (`http://purl.obolibrary.org/obo/`), excluding non-GO-CAM axioms like `rdf:type`, `rdfs:label`, and `oboInOwl#id`. Included edges get empty `evidence_uris` lists but still participate in subgraph assembly.
2. Tracks which StandardAnnotation each individual URI belongs to via `individual_to_annotation` dict
3. When an edge connects two individuals:
   - If neither is in an annotation: create new annotation
   - If one is in an annotation: add to that annotation
   - If both are in different annotations: merge annotations
4. Uses `find_related_edges()` to recursively discover connected edges via GO-CAM relations

The `find_related_edges()` method (lines 396-425) looks up already-extracted edges by bnode ID rather than creating new ones, which preserves the `evidence_uris` that were populated during `extract_edges()`.

This ensures that all edges sharing individuals or transitively connected through the graph are grouped into the same StandardAnnotation with their evidence data intact.

### Standard Annotation Filtering

The `filter_out_non_std_annotations()` method applies filtering checks to every annotation. All checks are run on each annotation (no short-circuiting), and results are tracked per-edge in the `StandardAnnotation.failed_checks` dict.

#### Failed Checks Tracking

Each `StandardAnnotation` has a `failed_checks` attribute:
- Dict mapping check name to set of edge bnode IDs that triggered the failure
- Example: `{"mf_causal_mf": {"bnode123", "bnode456"}, "inconsistent_evidence": {"bnode123", "bnode789"}}`
- Empty dict means the annotation passed all checks (is a standard annotation)

#### Filter Checks

1. **Evidence Consistency Check** (`inconsistent_evidence`):
   - For multi-edge annotations, verifies that all edges have evidence with matching metadata
   - Uses `group_evidence_by_metadata()` to group evidence across edges
   - Ensures each evidence group has exactly one evidence from each edge
   - Single-edge annotations always pass this check
   - When failed, all edges in the annotation are recorded
   - **Passing example**: 2 edges with evidence [A, B] and [C, D], where metadata(A) == metadata(C) and metadata(B) == metadata(D) → 2 evidence groups, each with evidence from both edges
   - **Failing example**: 2 edges with evidence [A, B] and [C] → evidence group for A has no match from edge 2, inconsistent
   - **`--reference-only-evidence` (reporting only):** the builder's `reference_only_evidence` setting is passed by `filter_out_non_std_annotations` as `reference_only=True` through `has_consistent_evidence_across_edges()` → `group_evidence_by_metadata()` → `get_evidence_metadata()`, whose signature is then just the sorted `dc:source` values (evidence with no `dc:source` → `()`, so it matches other source-less evidence). Edges are inconsistent only when their references differ; ECO type, contributor, `providedBy`, comment and `evidence-with` differences are ignored. The split path (`split_evidence_and_write_ttl`) never passes the setting, so splitting always groups on the full signature — a reference-only group can hold two evidence from one edge (same PMID, different ECO), which would defeat one-evidence-per-edge. The CLI additionally rejects `--reference-only-evidence` with `--split-evidence` (`parser.error`, checked before the ontology load)

2. **Multiple MF→BP edges** (`multiple_mf_bp`):
   - Filters out annotations containing more than one MF→BP edge where the relation is in `part_of` (BFO:0000050) ∪ the `acts_upstream_of_or_within` (RO:0002264) family ∪ the `causally_upstream_of_or_within` (RO:0002418) family
   - When failed, only the qualifying MF→BP edges are recorded (not all edges)
   - This prevents complex pathway models from being classified as standard annotations
   - Previously named `multiple_mf_part_of`; broadened to cover all standard MF→BP relation types

3. **Causal connections between two molecular function nodes** (`mf_causal_mf`; explicit part requires RO ontology):
   - Computed by `find_mf_causal_links()`; the links are stored on `StandardAnnotation.mf_causal_links`
   - **Explicit** (only when an RO ontology is provided): causal relation edges (descendants of RO:0002418 "causally upstream of or within") where both source and target are molecular functions. Causal relations include: directly positively regulates (RO:0002629), directly negatively regulates (RO:0002630), etc.
   - **Implicit** (always, no RO needed): molecule-mediated chains `MF1 ─P1→ M ←P2─ MF2` on the **same molecule individual** `M`, `MF1 ≠ MF2`, with `P1` ∈ {`has_output`, `has_primary_output`} and `P2` ∈ {`has_input`, `has_primary_input`, `has_small_molecule_regulator/activator/inhibitor`} — gocam-py's `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`. Either end may be asserted molecule→MF with the inverse relation (`M ─output_of→ MF1`; `M ─input_of / is_small_molecule_regulator/activator/inhibitor_of→ MF2`), as gocam-py normalizes those. Same CHEBI class on different individuals does not form a chain
   - When failed, the edges composing every link are recorded (one edge per explicit link; the output and input edge(s) per implicit chain)
   - This prevents MF-to-MF causal chains from being classified as standard annotations
   - MF→MF edges with a non-causal relation (`part_of`, `has_part`, ...) do **not** fail this check. They are only counted, with the links above, in `StandardAnnotation.mf_mf_links` (`find_mf_mf_links()`) for the `MF->MF Edges` report column

4. **Edges without evidence** (`edge_without_evidence`):
   - Flags any edge in the annotation that has no `lego:evidence` triple
   - When failed, only the no-evidence edges are recorded (not all edges)
   - This prevents annotations with incomplete provenance from being classified as standard

5. **Invalid gene-product ↔ MF relation** (`invalid_gp_mf_relation`):
   - Validates the relation on edges connecting a molecular function (MF) to a gene product (GP). A GP is identified by a namespace **allowlist** (`GP_NAMESPACE_KEYS`) via `_gene_product_namespace_key()`, sourced from the `mod_id_space` values in go-site `metadata/goex.yaml` plus ComplexPortal and PR (HGNC intentionally excluded). Anatomy/ontology targets (EMAPA, WBbt, CL, UBERON, ...) are **not** gene products and are ignored by this check (Issue #22 — the prior `{GO, RO, BFO}` blocklist misclassified them as GPs).
   - Valid backbone relations: `enabled_by` (MF as source) or `contributes_to` / RO:0002326 (MF as target). NOT-qualified MFs are recognized via `owl:complementOf` class expressions (`_resolve_mf_type()`).
   - `has_input` (RO:0002233) and `has_output` (RO:0002234) are allowed MF→GP extension relations, but **only in the MF-as-source direction** — they are accepted (neither flagged nor counted as a backbone). In the GP→MF direction only `contributes_to` is valid.
   - An annotation passes if it has at least one valid backbone edge. If it has no valid backbone, every invalid gene-product↔MF edge is recorded.
   - MF↔MF edges are out of scope here (handled by `mf_causal_mf`).

6. **Invalid GP→CC relation** (`invalid_gp_cc_relation`):
   - A gene product (GP) connected to a non-root GO cellular component (CC) must use a relation that depends on the CC's subhierarchy (`_cc_branch`):
     - **protein-containing complex** (`GO:0032991` is_a subtree) → must be `part_of` (BFO:0000050)
     - **cellular anatomical structure** (`GO:0110165`) / **virion component** (`GO:0044423`) is_a subtree → must be `located_in` (RO:0001025) OR `is_active_in` (RO:0002432)
   - The branch is determined by `_cc_branch()` via the GO is_a closure (the same closure `GoAspector` uses for aspect classification), exposed to the rule table as the `tgt_cc_branch` constraint (`"complex"` / `"anatomical"`). Implemented as two rows in `_build_relation_rules` that share the `invalid_gp_cc_relation` key.
   - When failed, only the offending edge is recorded

7. **Invalid GP→BP relation** (`invalid_gp_bp_relation`, requires RO ontology):
   - A gene product connected to any BP must use a relation in the `acts_upstream_of_or_within` (RO:0002264) family (the 11-member descendant set)
   - When failed, only the offending edge is recorded
   - Omitted when no RO ontology is loaded

8. **Invalid root-MF→BP relation** (`invalid_mf_bp_relation`, requires RO ontology):
   - A root MF individual connected to a non-root BP must use `part_of` OR a relation in the `acts_upstream_of_or_within` (RO:0002264) family OR the `causally_upstream_of_or_within` (RO:0002418) family
   - The RO:0002418 family is included because the canonical MOD "BP-only annotation" (unknown/root MF causally upstream of a BP) uses it and must stay standard/splittable
   - When failed, only the offending edge is recorded
   - Omitted when no RO ontology is loaded

9. **Invalid root-MF→CC relation** (`invalid_mf_cc_relation`):
   - A root MF individual connected to a non-root GO CC must use `is_active_in` (RO:0002432)
   - When failed, only the offending edge is recorded

10. **Invalid BP→CC/anatomy relation** (`invalid_bp_cc_relation`):
    - A BP individual connected to a GO CC or anatomy-ontology term (CL, UBERON, EMAPA, etc.) must use `occurs_in` (BFO:0000066)
    - When failed, only the offending edge is recorded

11. **Multiple MF→anatomy edges** (`multiple_mf_anatomy`):
    - Flags annotations where a single MF individual has more than one outgoing edge to an anatomical structure (GO CC or anatomy-ontology term such as CL, UBERON, EMAPA, WBbt, etc.)
    - When failed, all the qualifying MF→anatomy edges are recorded

12. **Enabler is not a gene product** (`enabler_not_gp`):
    - The target of an `enabled_by` edge (MF→enabler) must be a gene product (in `GP_NAMESPACE_KEYS`). Flags annotations where the enabler is a non-GP entity such as a GO term or ChEBI chemical.
    - When failed, the offending `enabled_by` edge is recorded

13. **No gene product in subgraph** (`no_gp_at_all`):
    - Flags annotations whose subgraph contains no gene product — no individual whose type resolves to a `GP_NAMESPACE_KEYS` namespace via `_gene_product_namespace_key()` (scanning every edge's `source_type`/`target_type`). A standard annotation links a gene product to GO; a subgraph that is, e.g., a bare anatomy or chemical placement has no GP and is non-standard. Complements `enabler_not_gp`/`invalid_gp_mf_relation`, which only fire on edges that already touch a GP-shaped or `enabled_by` endpoint.
    - When failed, **all** edges of the annotation are recorded (annotation-level failure, like `inconsistent_evidence`).

**Backbone-only gate:** The relation-validity checks 6–10 above (`invalid_gp_cc_relation`, `invalid_gp_bp_relation`, `invalid_mf_bp_relation`, `invalid_mf_cc_relation`, `invalid_bp_cc_relation`) validate the annotation **backbone** only. An edge is validated only if its relation is in `GoCamGraphBuilder.backbone_relations` — the recognized backbone/placement relations (`located_in`, `is_active_in`, `occurs_in`, `part_of`, plus the `acts_upstream_of_or_within` RO:0002264 and `causally_upstream_of_or_within` RO:0002418 families). Edges using any other relation are annotation **extensions** (e.g. `BP ─results_in_development_of→ anatomy`) and are left informational, not flagged. A *misused* placement relation (e.g. `located_in` on a `BP→CC` edge) is in `backbone_relations` and is still flagged. `occurs_in` is a recognized placement relation, so a `root-MF ─occurs_in→ CC` edge is validated by `invalid_mf_cc_relation` (the MF→CC placement must be `is_active_in`).

**Note:** TSV rules #7, #8, #9 from `std_annot_rules.tsv` are informational only — they produce no `failed_checks` entry and do not affect standard/non-standard classification.

#### Reporting

The `print_non_standard_annotation_failed_checks()` method outputs details about which edges failed which checks for non-standard annotations.

### Evidence Splitting Logic

The evidence splitting process now groups evidence by metadata to handle multi-edge annotations correctly (Issue #6):

#### Evidence Metadata Grouping

The `get_evidence_metadata()` method (lines 102-127) extracts a metadata signature from each evidence individual:
- Collects values for predicates in `PREDICATES_TO_COPY`, **excluding date predicates** (`dc:date`, `dcterms:created`, `dcterms:dateAccepted`) so that evidence differing only in dates can be grouped together (Issue #15)
- Also includes `evidence-with` and `source` predicates
- Returns a hashable tuple that uniquely identifies evidence with identical metadata

The `group_evidence_by_metadata()` method (lines 129-178) groups evidence across edges in a standard annotation:
1. Collects metadata signatures for all evidence individuals in the annotation
2. Groups evidence URIs by their metadata signature
3. For each metadata group, identifies which evidence from each edge belongs to that group
4. Returns a mapping: `group_index -> {edge_bnode_id -> [evidence_uris]}`

This ensures that evidence representing the same "evidence event" across different edges stay together.

#### Splitting Algorithm

The `split_evidence_and_write_ttl()` method (lines 180-255) implements the actual splitting:

1. For each standard annotation, get evidence groups via `group_evidence_by_metadata()`
2. Update `dc:date` to the most recent value across all evidence in each group, but only when dates actually differ (Issue #15). Updates both evidence individuals and BNode axioms. Prints a report line for each update: `Date updated to {date} for {model_id} ({title})`. Uses `get_most_recent_date()` and `update_evidence_date()` helper methods. Collects per-edge date change records (with source_type, property_uri, target_type URIs) for reporting
3. For each evidence group:
   - Group 0 (first): keeps original blank nodes and individuals, removes extra evidence
   - Groups 1+ (subsequent): creates new blank nodes with suffix "-2", "-3", etc.
   - Creates new individual URIs with same suffix for all edges in the group
   - Reuses individual URIs across edges in the same group (via `individual_mapping`)
   - Clones metadata (types, contributors, dates) to new nodes using `PREDICATES_TO_COPY`
   - Adds only the evidence belonging to this group

**Example:** If an annotation has 2 edges with evidence [A, B] and [C, D] respectively, where metadata(A) == metadata(C) and metadata(B) == metadata(D):
- Group 0: Edge 1 with evidence A + Edge 2 with evidence C (original nodes)
- Group 1: Edge 1 with evidence B + Edge 2 with evidence D (new nodes with "-2" suffix)

The method returns a list of date change record dicts (with keys: model_id, title, original_date, new_date, source_type, property_uri, target_type) for edges where `dc:date` was updated. In `main()`, these records are resolved to human-readable labels via `term_label()` and written to a TSV file if `--date-change-report` is specified. Report columns: Model ID, Title, Original Date, New Date, Source, Predicate, Target.

This maintains provenance while ensuring one-to-one edge-to-evidence relationships and correct evidence grouping across edges.

### Testing

Tests use real GO-CAM model examples in `resources/test/`:
- **MGI_MGI_1100089.ttl**: Mouse Tnfsf11 model with multi-edge multi-evidence annotations
  - **Positive test case**: Has annotations with consistent evidence across edges (passes new filter)
  - Contains at least one 2-edge annotation where evidence metadata matches across edges
- **61452e3d00000323.ttl**: Saccharomyces MAL loci model
  - **Negative test case**: Has annotations with inconsistent evidence across edges (filtered out)
  - Multi-edge annotations do not have matching evidence metadata
- **R-HSA-9937080.ttl**: Reactome pathway (0 standard, 1 non-standard)
- **SYNGO_5371.ttl**: SynGO model. Its annotations pass the evidence-consistency check, but it has a `root-MF ─occurs_in→ CC` (presynapse) edge, which the `invalid_mf_cc_relation` check (#6) flags as non-standard — the MF→CC placement relation must be `is_active_in`, not `occurs_in` (so the model is now classified non-standard)
- **5b318d0900000481.ttl**: Human kinase activation template model with MF-to-MF causal edges
  - Contains GO:0004672 (protein kinase activity) → RO:0002629 (directly positively regulates) → GO:0003700 (DNA-binding transcription factor activity)
  - Used to test MF-causal->MF filtering when RO ontology is provided
- **66c7d41500000016.ttl**: Human NRXN1B-CBLN1-GRID2 trans-synaptic model with 1 evidence-less causal edge
  - Contains RO:0002407 (indirectly positively regulates) edge between two MF nodes with no evidence
  - Used to test that edges without evidence are included in annotation subgraph assembly (Issue #14)
- **57c82fad00000252.ttl**: C. elegans SAB neuron synaptogenesis model with 3 evidence-less OBO relation edges
  - Regression test for OBO namespace filter in no-evidence edge extraction (Issue #14)
  - Without the filter, non-GO-CAM axiom edges (oboInOwl#id, rdfs:label) cause incorrect subgraph splitting
- **67369e7600005491.ttl**: Mouse Hnf4aos model with a subgraph (causally_upstream_of_or_within -> GO:0006954 inflammatory response) where all 3 edges have no evidence
  - Used to test `edge_without_evidence` filter on an annotation with zero total evidence
- **MGI_MGI_1101770.ttl**: Mouse Ring1 model with date-differing evidence across edges (Issue #15)
  - enabled_by edge has evidence dated 2006-08-09, causally_upstream_of edge has evidence dated 2023-02-13
  - Evidence is otherwise identical (same ECO, PMID, contributor) — only dates and dcterms:created presence differ
  - Used to test date-tolerant evidence grouping and date update during splitting
- **5966411600000001.ttl**: Mouse stereocilium maintenance model with the `GO:0120045` BP annotation as a 5-edge subgraph
  - 2 backbone edges (`MF─enabled_by→GP`, `root-MF─part_of→BP` — the MF is the root term GO:0003674, so this is a true BP backbone) plus 3 extension edges including the chain `BP─occurs_in→CL─part_of→EMAPA`
  - Used to test `get_extension_edges()` (backbone vs. extension classification across all three GO aspects), `get_primary_individuals()`, `rewrite_edge_source_and_relation()`, and the BP-led case of `plan_nested_anatomy_fixes()` — the nested `CL:0000202─part_of→EMAPA:17597` edge de-nests onto the primary BP individual (`...0004`) with `occurs_in`
- **mf_occurs_in_anatomy_example.ttl**: Synthetic single-edge annotation `MF ─occurs_in→ WBbt:0006796` (anatomy) (Issue #22)
  - Regression fixture for `invalid_gp_mf_relation`: under the old `{GO, RO, BFO}` blocklist the anatomy target was misclassified as a GP and falsely flagged; the `GP_NAMESPACE_KEYS` allowlist now correctly ignores it
- **mf_to_gp_has_input_output_example.ttl**: Synthetic model with two single-edge annotations, `MF ─has_input→ GP` and `MF ─has_output→ GP` (MGI gene products) (Issue #22)
  - Used to test that `has_input`/`has_output` are allowed MF→GP extension relations (not flagged by `invalid_gp_mf_relation`)
- **bp_cc_relation_example.ttl**: Synthetic model with a passing `BP─occurs_in→CC` and a failing `BP─located_in→CL` edge
  - Used to test `invalid_bp_cc_relation` check (#10): only the wrong-relation edge is flagged
- **gp_cc_relation_example.ttl**: Synthetic model with five single-edge GP→CC annotations covering both #3 branches: `GP─located_in→anatomical-CC` (pass), `GP─part_of→anatomical-CC` (fail), `GP─part_of→complex` (pass), `GP─located_in→complex` (fail), `GP─is_active_in→anatomical-CC` (pass)
  - Used to test `invalid_gp_cc_relation` check (#3): a GP must be `part_of` a protein-containing complex (`GO:0032991`) but `located_in`/`is_active_in` a cellular anatomical structure (`GO:0110165`)/virion component (`GO:0044423`)
- **gp_bp_relation_example.ttl**: Synthetic model with a passing `GP─acts_upstream_of_or_within→BP` and a failing `GP─part_of→BP` edge
  - Used to test `invalid_gp_bp_relation` check (#4, RO-dependent): only the wrong-relation edge is flagged
- **mf_bp_relation_example.ttl**: Synthetic model with a passing `root-MF─causally_upstream_of_or_within→BP` and a failing `root-MF─located_in→BP` edge
  - Used to test `invalid_mf_bp_relation` check (#5, RO-dependent): only the wrong-relation edge is flagged
  - Also used by `test_causal_root_mf_to_bp_is_backbone` to confirm the causal edge is recognized as a BP backbone by `_backbone_role()`
- **mf_cc_relation_example.ttl**: Synthetic model with a passing `root-MF─is_active_in→CC` and a failing `root-MF─located_in→CC` edge
  - Used to test `invalid_mf_cc_relation` check (#6): only the wrong-relation edge is flagged
- **multi_mf_bp_example.ttl**: Synthetic annotation where one MF connects to two BPs via `part_of` and `acts_upstream_of_or_within`
  - Used to test `multiple_mf_bp` cardinality check (#11): both MF→BP edges are flagged
- **multi_mf_anatomy_example.ttl**: Synthetic annotation where one MF connects to a GO CC and a CL anatomy term
  - Used to test `multiple_mf_anatomy` cardinality check (#12): both MF→anatomy edges are flagged
- **enabler_not_gp_example.ttl**: Synthetic model with a passing `MF─enabled_by→MGI-GP` and a failing `MF─enabled_by→CHEBI` edge
  - Used to test `enabler_not_gp` check (#13): only the ChEBI-enabled edge is flagged
- **MGI_MGI_2182965.ttl**: Mouse Tifa model with a single annotation whose backbone is a *specific* MF (`GO:0005515` protein binding) `─enabled_by→` the Tifa gene product, plus a `specific-MF ─part_of→ BP` (`GO:0043123`) edge
  - Used to test the root-MF gate on the BP backbone (`_backbone_role`): the specific MF keeps the annotation MF-led (lead aspect MF, not BP), so it buckets as `nested_mf_extensions` rather than `nested_bp_extensions` in the remainders report
- **mf_nested_anatomy_example.ttl**: Synthetic MF-led model — `MF(GO:0004672)─enabled_by→GP`, `MF─occurs_in→CL:0000202` (direct extension), and the nested `CL:0000202─part_of→EMAPA:17597`
  - Used to test the MF-led branch of `plan_nested_anatomy_fixes()`: the nested edge re-points onto the primary MF individual with `occurs_in`
- **cc_nested_anatomy_example.ttl**: Synthetic CC-led model — `GP─located_in→CC(GO:0005634)`, `CC─part_of→CL:0000202` (direct extension), and the nested `CL:0000202─part_of→EMAPA:17597`
  - Used to test the CC-led branch of `plan_nested_anatomy_fixes()`: the nested edge re-points onto the primary CC individual but **keeps** `part_of` (CC-led does not switch to `occurs_in`)
- **5fb9cc0600000760.ttl**: Real Xenbase axis-elongation model (XB-ART-57586). Single subgraph: `root-MF ─enabled_by→ GP`, `root-MF ─part_of→ BP` (`GO:0003401` axis elongation — the primary/lead aspect), `root-MF ─occurs_in→ GO:0005771` (multivesicular body, direct extension), and the nested `GO:0005771 ─part_of→ GO:0005770` (late endosome). The extension chain departs from the **root MF**, not the BP primary, so `plan_nested_anatomy_fixes` de-nests the nested edge onto the root MF with `occurs_in` (`root-MF ─occurs_in→ late endosome`) — the reference case where the extension-start individual differs from the lead-aspect primary. Used by `test_extension_chain_start`, `test_plan_nested_anatomy_fixes_chain_start_differs_from_primary`, `test_nested_fix_report_has_new_source_column`, and `test_remainders_report_fixable_column`
- **nested_anatomy_multi_boundary_example.ttl**: Synthetic BP-led model — `root-MF ─enabled_by→ GP`, `root-MF ─part_of→ BP1` (GO:0001654, primary), `BP1 ─occurs_in→ CL:0000202` (boundary #1), `CL:0000202 ─part_of→ UBERON:0000019` (nested both-anatomical candidate), and `BP2 (GO:0043010) ─results_in_development_of→ UBERON:0000019` (boundary #2). Its single anatomy region has 2 boundary edges, so `_anatomy_attachment_is_simple` returns `False` and `plan_nested_anatomy_fixes` plans no rewrite. Used by `test_anatomy_attachment_is_simple` and `test_plan_nested_anatomy_fixes_skips_multi_boundary`
- **5745387b00001376.ttl**: Real mouse-Fat1-eye-development model (MGI). One BP-led subgraph (primary BP `GO:0003412`) whose anatomy `part_of` chain (plasma membrane → CL → UBERON → lens → eye) is woven into a multi-BP developmental web — each terminal anatomy node also receives a `results_in_development_of`/`results_in_morphogenesis_of` edge from its own BP. The anatomy region has multiple boundary edges, so the attachment gate marks all its nested edges `Fixable=No`. Regression for `test_anatomy_attachment_is_simple`, `test_plan_nested_anatomy_fixes_skips_multi_boundary`, and `test_remainders_report_fixable_column`
- **5c4605cc00000891.ttl**: Real Zebrafish (ZFIN) model with four structurally identical subgraphs. Each: `root-MF ─enabled_by→ GP`, `root-MF ─causally_upstream_of_or_within (RO:0002418)→ cell fate specification (GO:0001708, BP; the primary/lead aspect)`, `cell fate specification ─part_of→ adenohypophysis development (GO:0021984, BP)`, `cell fate specification ─results_in_specification_of (RO:0002356)→ ZFA anatomy` (the direct extension), and a nested `ZFA ─part_of→ ZFA` edge. Both endpoints of the nested edge are anatomical and the annotation is otherwise fixer-qualified, **but** the chain departs the backbone via `results_in_specification_of`, so `_nested_chain_is_repointable` is `False` and `plan_nested_anatomy_fixes` marks the edge for **deletion** (not re-pointing). Used by `test_plan_nested_anatomy_fixes_deletes_disallowed_start_relation`, `test_delete_edge_removes_assertion_axiom_and_prunes_orphan`, and `test_nested_fix_report_records_deletions`
- **providedby_statement_only_example.ttl**: Synthetic model whose Ontology (model) node carries **no** `providedBy`; the group (`http://informatics.jax.org`) is recorded only on an evidence individual — mirrors MGI_MGI_104518 and ~100 other corpus models
  - Used to test the statement-level fallback in `get_groups()`: with no model-level `providedBy`, the group is still recovered from the graph and resolves to `MGI`
- **MGI_MGI_102539.ttl**: Mouse Tbx6 model with root-MF `causally_upstream_of_or_within` (RO:0002418) BP annotations (`enabled_by` MGI:102539) and a nested `GO:0005634─part_of→CL:0000222─part_of→EMAPA:16752` anatomy chain
  - Real corpus example scanned by `test_remainders_report_fixable_column` (no dedicated assertions); its nested CC→CL→EMAPA chain shows up as a `nested_cc_extensions` row
- **MGI_MGI_1335098.ttl**: Mouse Lig4 model with many root-MF `causally_upstream_of_or_within` BP annotations (DNA repair / immune development BPs) plus CL cell-type and EMAPA anatomy extensions
  - Real corpus example scanned by `test_remainders_report_fixable_column` (no dedicated assertions)
- **MGI_MGI_1927246.ttl**: Mouse Zfp326 model with multiple standard annotations (MF `enabled_by` MGI:1927246, CC extensions, a BP-led annotation) and date-/evidence-differing edges that trigger an evidence split
  - Used by `test_multi_edge_evidence_grouping`: after `split_evidence_and_write_ttl()`, the `-2`-suffixed individual (`a2f2216c-…-2`) appears in the output, confirming the split was applied
- **SGD_S000004491.ttl**: Yeast USA1 (SGD:S000004491) model with 6 standard + 1 multi-evidence annotation, using `enabled_by`/`part_of`/`has_input` with SGD gene products
  - Real corpus example scanned by `test_remainders_report_fixable_column` (no dedicated assertions)
- **contributes_to_example.ttl**: Synthetic model with a single `GP─contributes_to (RO:0002326)→MF` edge (MGI gene product, GO:0042802)
  - Used by `test_gp_mf_relation_allows_contributes_to`: confirms `contributes_to` is a valid GP→MF relation (not flagged `invalid_gp_mf_relation`), leaving the annotation standard
- **invalid_gp_mf_relation_example.ttl**: Synthetic model with a single `has_input` (RO:0002233) edge between an MGI gene product and an MF (GO:0042802) — the disallowed GP→MF direction (`has_input` is only valid MF→GP)
  - Used by `test_gp_mf_relation_rejects_other_predicate` and `test_print_non_standard_annotation_failed_checks_includes_gp_mf_relation`: the edge is flagged `invalid_gp_mf_relation`, reported in the TSV, and the annotation is non-standard
- **mf_nested_anatomy_noev_example.ttl**: Synthetic MF-led model — `MF(GO:0004672)─enabled_by→GP`, `MF─occurs_in→CL:0000202` (direct extension, evidenced), and a nested `CL:0000202─part_of→EMAPA:17597` edge **with no evidence triple** — so it fails `edge_without_evidence` and `inconsistent_evidence`, both in `NESTING_ATTRIBUTABLE_CHECKS`
  - Used by `test_compute_model_stats_fixable_nonstandard`: `fixable_nonstandard_count == 1` because every failure is nesting-attributable
- **mf_nested_anatomy_unfixable_example.ttl**: Synthetic MF-led model — the nested `CL:0000202─part_of→EMAPA:17597` fixer target, **plus** `GP─part_of→GO:0005634` (nucleus CC, which must use `located_in`) — so its only failed check is `invalid_gp_cc_relation`, which is NOT in `NESTING_ATTRIBUTABLE_CHECKS`
  - Used by `test_compute_model_stats_unfixable_nonstandard`: although the model is a fixer target (has a nested anatomy edge), neither fixable count increments because the `invalid_gp_cc_relation` failure is not nesting-attributable
- **multi_modelstate_delete_example.ttl**: Synthetic model carrying two `lego:modelstate` values — `"production"` and `"delete"` — on the same model node
  - Used by `test_modelstate_prefers_delete_when_multivalued`: `get_modelstate()` returns `"delete"` regardless of rdflib's object iteration order, so the model is caught by the `modelstate == "delete"` skip
- **no_gp_at_all_example.ttl**: Synthetic model with two annotations: one (`root-MF─is_active_in→GO:0005634`) with no gene product anywhere in its subgraph, and one (`MF(GO:0004672)─enabled_by→MGI-GP`) that has a gene product
  - Used by `test_no_gp_at_all_flags_gp_less_annotation`, `test_no_gp_at_all_in_check_names`, and `test_no_gp_at_all_in_criteria_report`: the GP-less annotation is flagged `no_gp_at_all` (all edges recorded) and non-standard, the GP-bearing one passes; `no_gp_at_all` is in `CHECK_NAMES` but not `NESTING_ATTRIBUTABLE_CHECKS` and appears in the criteria TSV
- **6348a65d00001281.ttl**: Real mouse "pyruvate metabolic process 1" model (copied from noctua-models rev `aa4ba62d352a`). No explicit RO causal edges; its activities are connected only by implicit chains: fumarate hydratase (`…1368`, GO:0004333) `─has_primary_output→` two malate individuals (`67b1629100004299`, `67b1629100004321`, both CHEBI:15589), consumed via `has_primary_input` by malic enzyme NAD+ (`…1372`) and NADP+ (`…1373`) respectively. Pyruvate (`…4343`) is output by three MFs but consumed by none, and oxaloacetate is input only — neither forms a chain
  - Used by `test_mf_causal_mf_flags_implicit_chains_real_model`, `test_compute_model_stats_counts_implicit_causal_links`, and `test_criteria_report_includes_implicit_chain_edges`: 4 edges flagged `mf_causal_mf`, 2 implicit links, `MF-causal->MF Edges == 2`
- **implicit_causal_chain_example.ttl**: Synthetic model of six independent subgraphs (MFs GO:0004333 / GO:0004471, chemical CHEBI:15589, edges without evidence) exercising implicit-chain edge cases: **A** `has_output`→`has_small_molecule_activator` (1 link); **B** same CHEBI class on *different* individuals (0 links); **C** self-loop — one MF with input and output on the same molecule (0 links); **D** explicit `directly_positively_regulates` + implicit `has_primary_output`/`has_primary_input` chain between the same MF pair (2 links); **E** one consumer using the molecule via `has_input` and `has_small_molecule_inhibitor` (1 link, 3 edges); **F** fan-out, one producer and two consumers (2 links, 3 edges)
  - Used by `test_find_mf_causal_links_synthetic`, `test_find_mf_causal_links_no_link`, `test_implicit_chains_detected_without_ro`, and `test_compute_model_stats_counts_implicit_causal_links` (model total 6 links)
- **implicit_causal_inverse_example.ttl**: Synthetic model (same MFs/chemical, plus BP GO:0006954; edges without evidence) of six independent subgraphs whose chains use the **inverse** molecule→MF relations: **A** `has_output` + `CHEBI ─is_small_molecule_activator_of (RO:0012005)→ MF2` (1 link); **B** `CHEBI ─output_of→ MF1` + `CHEBI ─input_of→ MF2`, both ends inverse (1 link); **C** fan-out via `is_small_molecule_regulator_of` / `is_small_molecule_inhibitor_of` (2 links, 3 edges); **D** the producer asserts the association both ways (`has_output` and `output_of`) + one `has_input` consumer (1 link, 3 edges); **E** self-loop through `input_of` (0 links); **F** `CHEBI ─input_of→ BP` — object not an MF (0 links)
  - Used by `test_find_mf_causal_links_inverse_relations`, `test_find_mf_causal_links_inverse_no_link`, and `test_compute_model_stats_counts_inverse_chain_links` (model total 5 links)
- **60ff660000000007.ttl**: Real human IL4I1 model (copied from noctua-models rev `323d67b3f2ca`). L-amino-acid oxidase (`…008`, GO:0001716) `─has_output→` CHEBI:17640 (`…044`) `─is_small_molecule_activator_of (RO:0012005)→` nuclear receptor activity (`…032`, GO:0004879) — a chain whose consumer end is asserted molecule→MF. gocam-py counts it; before the inverse relations were handled the report showed `MF-causal->MF Edges` = 0
  - Used by `test_mf_causal_mf_flags_inverse_relation_chain_real_model`: 1 implicit link, the 2 composing edges flagged `mf_causal_mf`, `MF-causal->MF Edges == 1`
- **57c4867e00000002.ttl**: Real rat "Neuroligin synapse induction" model (copied from noctua-models rev `44833dd0310b`). Its activities are joined only by five `MF ─part_of (BFO:0000050)→ MF` edges — no causal-family relation and no molecule-mediated chain. gocam-py counts those edges as causal associations (true GO-CAM); here they are MF→MF links but not causal ones
  - Used by `test_mf_part_of_mf_edges_tracked_but_not_causal_real_model` and `test_report_file_mf_mf_edges_column`: no `mf_causal_mf` failure, `MF-causal->MF Edges == 0`, 5 explicit `mf_mf_links`, `MF->MF Edges == 5`
- **mf_part_of_mf_example.ttl**: Synthetic model with one annotation, `MF(GO:0004672) ─enabled_by→ MGI-GP` and `MF ─part_of→ MF(GO:0004333)`, the two edges carrying matching evidence — a **standard** annotation holding a non-causal MF→MF edge
  - Used by `test_mf_mf_edge_count_includes_standard_annotations`: 1 standard / 0 non-standard, `MF-causal->MF Edges == 0`, `MF->MF Edges == 1`
- **reference_only_evidence_example.ttl**: Synthetic model of five independent 2-edge annotations (`root-MF ─enabled_by→ MGI-GP`, `root-MF ─part_of→ GO:0006954`), differing only in their evidence: **A** ECO differs, same PMID; **B** contributor differs, same PMID; **C** PMID differs, same ECO; **D** the `enabled_by` edge carries two same-PMID evidence with different ECOs, the other edge one; **E** no `dc:source` on either edge, ECO differs. All five are `inconsistent_evidence` by default; with `--reference-only-evidence` only **C** stays non-standard
  - Used by `test_get_evidence_metadata_reference_only`, `test_reference_only_evidence_classification`, `test_reference_only_evidence_does_not_change_split`, `test_reference_only_evidence_rejects_split_evidence`, and `test_reference_only_evidence_cli_report`

The test requires the GO ontology file at `target/go_20250601.json` (downloaded via Makefile). The MF-causal->MF test also requires `resources/test/ro_20250723.owl`.

**Test Functions:**
- `test_gocam_ttl()`: Tests filtering logic with positive (MGI_MGI_1100089) and negative (61452e3d00000323) test cases for evidence consistency check
- `test_multi_edge_evidence_grouping()`: Tests evidence grouping logic for Issue #6, verifies that:
  - Evidence with identical metadata across edges is grouped correctly
  - Splitting creates one annotation per evidence group
  - Each split annotation maintains 2-edge structure with 1 evidence per edge
  - All split annotations pass the evidence consistency check
- `test_mf_causal_mf_filtering()`: Tests MF-to-MF causal relation filtering, verifies that:
  - RO causal relations are loaded from the RO ontology
  - RO:0002629 (directly positively regulates) is recognized as a causal relation
  - Annotations with MF-causal->MF edges are filtered out as non-standard
  - Explicit-edge filtering only applies when RO ontology is provided
- `test_mf_causal_mf_flags_implicit_chains_real_model()`: On 6348a65d00001281.ttl, verifies `failed_checks["mf_causal_mf"]` is exactly the 4 chain edges (2 fumarate-hydratase `has_primary_output` + 2 malic-enzyme `has_primary_input`) — pyruvate outputs and the oxaloacetate input are not flagged — and that `mf_causal_links` holds the 2 implicit `(MF1, malate individual, MF2)` links
- `test_find_mf_causal_links_synthetic()`: Parametrized over implicit_causal_chain_example.ttl subgraphs A/D/E/F — asserts the link count, link kinds (D: `["explicit", "implicit"]`), flagged-bnode count, and that the annotation is non-standard
- `test_find_mf_causal_links_no_link()`: Parametrized over subgraphs B (same CHEBI class, different individuals) and C (self-loop) — no links and no `mf_causal_mf` failure
- `test_implicit_chains_detected_without_ro()`: With `causal_relations` monkeypatched empty (no RO), subgraph D yields only its implicit link and flags only the two chain edges — explicit detection is RO-gated, implicit is not; `mf_mf_links` still holds both the explicit and the implicit link (any-relation links never consult RO)
- `test_mf_part_of_mf_edges_tracked_but_not_causal_real_model()`: On 57c4867e00000002.ttl, the five `MF ─part_of→ MF` edges give no causal link and no `mf_causal_mf` failure (`mf_causal_edge_count == 0`) but five explicit `mf_mf_links` (`via` = BFO:0000050; `mf_mf_edge_count == 5`)
- `test_mf_mf_links_include_the_causal_links()`: Subgraph D's `mf_mf_links` equal its `mf_causal_links` (explicit causal edge + implicit chain) — every causal link is also an MF→MF link
- `test_compute_model_stats_mf_mf_edge_count()`: Where every link is causal the two counts agree — 6348a65d00001281 = 2, implicit_causal_chain_example = 6, 60ff660000000007 = 1, implicit_causal_inverse_example = 5
- `test_mf_mf_edge_count_includes_standard_annotations()`: mf_part_of_mf_example.ttl's annotation stays standard, and its `MF ─part_of→ MF` edge is still counted (`mf_mf_edge_count == 1`, `mf_causal_edge_count == 0`)
- `test_report_file_mf_mf_edges_column()`: End-to-end `main()` on 57c4867e00000002.ttl — header columns 7–8 are `MF-causal->MF Edges`, `MF->MF Edges` and the row reads `0`, `5`
- `test_standard_annotation_default_mf_causal_links()`: A fresh `StandardAnnotation()` exposes `mf_causal_links == []` and `mf_mf_links == []`
- `test_compute_model_stats_counts_implicit_causal_links()`: `mf_causal_edge_count` counts links — 2 for 6348a65d00001281 (not its 4 flagged edges) and 6 for implicit_causal_chain_example.ttl (A1 + D2 + E1 + F2)
- `test_compute_model_stats_explicit_only_count_unchanged()`: Regression on 5b318d0900000481.ttl (explicit causal edges, no chains) — `mf_causal_edge_count` equals the old flagged-bnode count
- `test_criteria_report_includes_implicit_chain_edges()`: The criteria TSV for 6348a65d00001281 has `mf_causal_mf` rows for `has primary output` / `has primary input` — 3 rows, because the TSV dedups on resolved labels and fumarate hydratase's two output edges (both → CHEBI:15589) collapse into one
- `test_mf_causal_mf_flags_inverse_relation_chain_real_model()`: On 60ff660000000007.ttl, the `has_output` + `is_small_molecule_activator_of` chain is 1 implicit link (`…008` → via `…044` → `…032`), both edges are flagged `mf_causal_mf`, and `mf_causal_edge_count == 1`
- `test_find_mf_causal_links_inverse_relations()`: Parametrized over implicit_causal_inverse_example.ttl subgraphs A–D — each link runs producer → consumer (the inverse edge's *target* is the MF), with the expected flagged-bnode count; D's redundant `has_output`/`output_of` pair is one link, not two
- `test_find_mf_causal_links_inverse_no_link()`: Subgraphs E (self-loop via `input_of`) and F (`input_of` a BP) — no links, no `mf_causal_mf` failure
- `test_compute_model_stats_counts_inverse_chain_links()`: `mf_causal_edge_count` is 5 for implicit_causal_inverse_example.ttl (A1 + B1 + C2 + D1)
- `test_print_non_standard_annotation_failed_checks()`: Tests TSV report output, verifies that:
  - Output has correct 6-column TSV format (model ID, title, reason, source, predicate, object)
  - Failure reasons are valid check names
  - GO term labels are resolved to human-readable form (not just CURIEs)
  - Output is de-duplicated (no duplicate rows)
- `test_print_non_standard_annotation_failed_checks_multiple_reasons()`: Tests reporting with inconsistent_evidence failures:
  - Verifies correct format for models with evidence consistency failures
  - Confirms inconsistent_evidence check failures are properly reported
- `test_edges_without_evidence()`: Tests that edges without evidence are included in annotation subgraph assembly (Issue #14):
  - Verifies model 66c7d41500000016 is parsed as one annotation subgraph (not two)
  - Verifies the no-evidence causal edge is present in the annotation with empty evidence_uris
  - Verifies the combined annotation is classified as non-standard
- `test_edges_without_evidence_report_column()`: Tests counting of edges without evidence:
  - Model 66c7d41500000016 should have exactly 1 edge without evidence
  - Model MGI_MGI_1100089 should have 0 edges without evidence
- `test_no_evidence_edge_gocam_relations_filter()`: Regression test for OBO namespace filter in no-evidence edge extraction:
  - Verifies model 57c82fad00000252 is parsed as 0 standard + 1 non-standard annotation (not 3+1)
  - Confirms non-GO-CAM axiom edges (oboInOwl#id, rdfs:label) are filtered out during extraction
- `test_edge_without_evidence_filter()`: Tests that annotations with no-evidence edges get `edge_without_evidence` failed check:
  - Uses model 66c7d41500000016 which has 1 no-evidence causal edge
  - Verifies the no-evidence edge's bnode ID is recorded in failed_checks
  - Verifies model MGI_MGI_1100089 (all edges have evidence) is unaffected
- `test_edge_without_evidence_all_edges_no_evidence()`: Tests all-no-evidence subgraph using model 67369e7600005491:
  - Verifies the GO:0006954 (inflammatory response) subgraph with 3 no-evidence edges is non-standard
  - All 3 no-evidence edges are flagged in `failed_checks["edge_without_evidence"]`
- `test_date_tolerant_evidence_grouping()`: Tests date-tolerant evidence grouping for Issue #15:
  - Evidence differing only in dates (dc:date, dcterms:created) is grouped together
  - Annotation with date-differing evidence is classified as standard
  - Evidence grouping produces correct number of groups with evidence from all edges
- `test_date_update_on_split()`: Tests date update during evidence splitting for Issue #15:
  - After splitting, all evidence nodes have the most recent dc:date (2023-02-13)
  - Verifies the split output file has updated dates
- `test_date_change_report()`: Tests date change record collection during splitting for Issue #15:
  - Verifies split returns date change records with model ID, title, dates, and edge type URIs
  - Verifies original and new dates differ, and new date is the most recent (2023-02-13)
  - Verifies edge labels can be resolved via `term_label()`
- `test_get_extension_edges()`: Tests `get_extension_edges()` backbone-vs-extension classification on the 5-edge GO:0120045 annotation in 5966411600000001.ttl:
  - Returns exactly the 3 expected extension edges, identified by `(predicate, source_type, target_type)` tuples
  - Confirms the 2 remaining backbone edges (MF-enabled_by-GP and root-MF-part_of-BP) are not in the result
  - Searches both `standard_annotations` and `non_standard_annotations` since the method works regardless of classification
- `test_gene_product_namespace_key()`: Unit test for `_gene_product_namespace_key()` (Issue #22):
  - Maps MOD / ComplexPortal / PR URIs (including MGI's double-prefixed form and the PomBase compact-colon form `identifiers.org/PomBase:...`) to the expected `GP_NAMESPACE_KEYS` keys
  - Confirms anatomy/ontology terms (EMAPA, WBbt, CL, UBERON, GO, RO, BFO, CHEBI) and HGNC resolve to keys absent from the allowlist, and non-URIRef nodes return `None`
- `test_gp_mf_relation_ignores_anatomy_target()`: Verifies an `MF ─occurs_in→ WBbt` anatomy edge (mf_occurs_in_anatomy_example.ttl) is not flagged `invalid_gp_mf_relation` (Issue #22 regression)
- `test_gp_mf_relation_allows_mf_to_gp_has_input_output()`: Verifies `MF ─has_input/has_output→ GP` edges (mf_to_gp_has_input_output_example.ttl) are not flagged `invalid_gp_mf_relation` (Issue #22)
- `test_relation_infrastructure()`: Verifies the new shared constants and cached relation URIs are populated correctly: `acts_upstream_relations` contains RO:0002264 and its descendants, `ROOT_GO_TERMS` has all three aspect roots, `ANATOMY_NAMESPACE_KEYS` includes `cl`/`uberon`, and all `rel_*` cached URIs resolve correctly
- `test_go_aspect()`: Unit test for `_go_aspect()`: MF/BP/CC GO terms return the correct aspect, non-GO/anatomy/GP entities return `None`
- `test_is_root_go_term()`: Unit test for `_is_root_go_term()`: the three root terms return `True`; non-root GO terms, BNodes, and `None` return `False`
- `test_is_anatomical_structure()`: Unit test for `_is_anatomical_structure()`: GO CCs, CL, UBERON, EMAPA return `True`; GP, ChEBI, MF, BP return `False`
- `test_category()`: Unit test for `_category()`: MF/BP/CC GO terms, GP (MGI/PR), and anatomy (CL) return the correct category string; ChEBI and `None` return `None`
- `test_invalid_bp_cc_relation()`: Tests that only the wrong-relation `BP─located_in→CL` edge in bp_cc_relation_example.ttl is flagged under `invalid_bp_cc_relation`
- `test_invalid_gp_cc_relation()`: Tests the #3 CC-subhierarchy split on gp_cc_relation_example.ttl via the per-edge `_flagged_sigs` helper — only `GP─part_of→anatomical-CC` and `GP─located_in→complex` are flagged; `located_in`/`is_active_in`→anatomical and `part_of`→complex pass
- `test_cc_branch()`: Unit test for `_cc_branch()`: protein-containing complex terms (incl. the `GO:0032991` root, reflexive) return `"complex"`; cellular anatomical structures, the `GO:0110165` root, and virion component `GO:0044423` return `"anatomical"`; non-CC GO terms, GPs, BNodes, the bare CC root `GO:0005575`, and `None` return `None`
- `test_invalid_gp_bp_relation()`: Tests that only the wrong-relation `GP─part_of→BP` edge in gp_bp_relation_example.ttl is flagged under `invalid_gp_bp_relation`
- `test_invalid_gp_bp_relation_skipped_without_ro()`: Verifies that `invalid_gp_bp_relation` is not recorded when no RO ontology is loaded
- `test_invalid_mf_bp_relation()`: Tests that `part_of`/`causally_upstream_of_or_within` MF→BP edges in real fixtures pass, and only the wrong-relation `root-MF─located_in→BP` edge in mf_bp_relation_example.ttl is flagged
- `test_invalid_mf_cc_relation()`: Tests that only the wrong-relation `root-MF─located_in→CC` edge in mf_cc_relation_example.ttl is flagged under `invalid_mf_cc_relation`
- `test_relation_rules_ignore_extension_edges()`: Regression test for the backbone-only gate. Verifies `MGI_MGI_1100089.ttl` keeps its full 28 standard annotations and that its `BP→anatomy` extension edges (`results_in_development_of` RO:0002296, `results_in_acquisition_of_features_of` RO:0002315, `acts_on_population_of` RO:0012003) are NOT flagged by any relation-validity check
- `test_multiple_mf_bp()`: Tests that both MF→BP edges in multi_mf_bp_example.ttl are flagged under `multiple_mf_bp` (the new key), and the old `multiple_mf_part_of` key is absent
- `test_multiple_mf_anatomy()`: Tests that both MF→anatomy edges in multi_mf_anatomy_example.ttl are flagged under `multiple_mf_anatomy`
- `test_enabler_not_gp()`: Tests that only the ChEBI-enabled edge in enabler_not_gp_example.ttl is flagged under `enabler_not_gp`
- `test_mgi_2182965_lead_aspect_is_mf()`: Tests that MGI_MGI_2182965's single annotation has remainders-report lead aspect MF (not BP), via `pick_lead_aspect(builder.get_primary_go_terms(annot))` (imported directly from `gocam_unwinder.gocam_ttl`). Regression for the root-MF BP gate: the specific MF (`GO:0005515`) `─part_of→` BP must not make BP win
- `test_mgi_2182965_specific_mf_part_of_bp_is_not_backbone()`: Tests that for MGI_MGI_2182965 `get_primary_go_terms()` returns only an `MF` key (primary `GO:0005515`, no `BP`) and that the specific-MF `─part_of→` BP edge appears in `get_extension_edges()` — confirming `_backbone_role()`'s root-MF gate classifies it as an extension
- `test_causal_root_mf_to_bp_is_backbone()`: Tests that a `root-MF ─causally_upstream_of_or_within (RO:0002418)→ BP` edge (the passing causal edge in mf_bp_relation_example.ttl) is a BP backbone — `get_primary_go_terms()` registers the BP primary (`GO:0006954`) and the edge is not in `get_extension_edges()`. Confirms `_backbone_role()` accepts the full `mf_bp_valid_relations` set, not just `part_of`
- `test_get_primary_individuals()`: Tests that `get_primary_individuals()` on 5966411600000001.ttl's GO:0120045 annotation returns `{"MF": [...0003], "BP": [...0004]}` (individual URIs, not types) and no `"CC"` key
- `test_extension_chain_start()`: Tests `_extension_chain_start()` on two shapes: for `5fb9cc0600000760.ttl` (BP-led) the nested `multivesicular body ─part_of→ late endosome` edge walks back to the **root MF** (`…761`, GO:0003674) via `occurs_in` — *not* the BP primary (`…764`); for `cc_nested_anatomy_example.ttl` (CC-led) it stops at the CC individual (`cc1`) via `part_of` — *not* the GP (the case a boundary-edge approach would get wrong because the CC is itself anatomical)
- `test_rewrite_edge_source_and_relation()`: Tests the low-level `GoCamGraph.rewrite_edge_source_and_relation()` on the `CL─part_of→EMAPA` edge in 5966411600000001.ttl: after re-pointing onto the BP individual (`...0004`) with `occurs_in`, the new assertion triple is present and the old gone, the `owl:Axiom` bnode's `annotatedSource`/`annotatedProperty` are swapped, and `annotatedTarget` + `lego:evidence` are preserved
- `test_plan_nested_anatomy_fixes_bp()`: BP-led real fixture (5966411600000001.ttl) — `plan_nested_anatomy_fixes()` yields exactly one instruction: the `CL─part_of→EMAPA` edge re-pointed onto the primary BP individual (`...0004`) with `occurs_in`; the direct `BP─occurs_in→CL` extension is not in the plan
- `test_plan_nested_anatomy_fixes_mf()`: MF-led synthetic fixture (mf_nested_anatomy_example.ttl) — the nested edge is re-pointed onto the primary MF individual with `occurs_in`
- `test_plan_nested_anatomy_fixes_cc()`: CC-led synthetic fixture (cc_nested_anatomy_example.ttl) — the nested edge is re-pointed onto the primary CC individual but **keeps** `part_of`
- `test_plan_nested_anatomy_fixes_chain_start_differs_from_primary()`: BP-led real fixture (5fb9cc0600000760.ttl) — the one planned rewrite re-points the nested `multivesicular body ─part_of→ late endosome` edge onto the **root MF** (`…761`) with `occurs_in`, and asserts `new_source_uri != get_primary_individuals(annot)["BP"][0]` (the BP primary `…764`). Regression for the extension-start-vs-primary distinction, plus the new `new_source_type` instruction-dict key
- `test_anatomy_attachment_is_simple()`: Tests `_anatomy_attachment_is_simple` — `True` for `5966411600000001`'s single-boundary anatomy region, `False` for `nested_anatomy_multi_boundary_example` and `5745387b00001376` (regions with >1 boundary edge)
- `test_plan_nested_anatomy_fixes_skips_multi_boundary()`: Tests that `plan_nested_anatomy_fixes` plans no rewrite for the multi-boundary fixture while `5966411600000001` still yields its one rewrite (the real `5745387b00001376` regression is covered by `test_anatomy_attachment_is_simple` and `test_remainders_report_fixable_column`)
- `test_remainders_report_fixable_column()`: Tests the remainders report's `Fixable` column. Invokes `gocam_ttl.main()` with `--remainders-report` end-to-end against `resources/test/` (monkeypatching `gocam_unwinder.gocam_ttl.GoCamGraphBuilder` to the session `builder` to avoid re-parsing the GO ontology, and `sys.argv`), parses the TSV, and asserts the header has `Fixable` immediately after `Target` and five ground-truth rows: `5966411600000001`'s `CL:0000202 ─part_of→ EMAPA:17597` is `Yes`; `multi_mf_anatomy_example`'s `identical protein binding ─RO:0001025→ CL:0000066` (non-anatomy MF source) is `No`; `57c82fad00000252`'s `nucleus ─part_of→ WBbt:0005396` is `No` despite both endpoints being anatomical (its annotation has an ambiguous primary individual, so the planner skips it — the design-intent guard that the column defers to `plan_nested_anatomy_fixes`, not a naive both-anatomical check); `5745387b00001376`'s `UBERON:0000965 ─part_of→ UBERON:0000019` row reads `Fixable=No` (a both-anatomical nested edge in a complex developmental subgraph whose anatomy region has multiple attachment points); and `5fb9cc0600000760`'s `multivesicular body ─part_of→ late endosome` row reads `Fixable=Yes` (the extension-start case — the edge de-nests onto the root MF rather than the BP primary)
- `test_nested_fix_report_has_new_source_column()`: End-to-end test running `gocam_ttl.main()` with `--fix-nested-anatomy --nested-fix-report` on `5fb9cc0600000760.ttl`: asserts the report header is the 10 columns (`New Source` between `Target` and `New Relation`, `Action` last), the row's `Action` is `rewrite`, and its `New Source` (root MF, GO:0003674) differs from its `Primary Term` (axis elongation, GO:0003401). Expected label strings are resolved via `builder.term_label()` so the test is immune to underscore-vs-space rendering
- `test_plan_nested_anatomy_fixes_deletes_disallowed_start_relation()`: On `5c4605cc00000891.ttl` (ZFIN), verifies `plan_nested_anatomy_fixes()` emits exactly 4 instructions, all with `action="delete"` and `new_source_uri`/`new_property_uri` `None`, one per both-anatomical nested `ZFA ─part_of→ ZFA` edge whose chain departs the backbone via `results_in_specification_of` (RO:0002356). Asserts the four `(old_source_uri, target_uri)` pairs
- `test_delete_edge_removes_assertion_axiom_and_prunes_orphan()`: On `5c4605cc00000891.ttl`, verifies `GoCamGraph.delete_edge()` removes the nested edge's assertion triple and its entire reified `owl:Axiom` bnode and **returns** the axiom's evidence individual (917), and that `prune_orphan_individuals()` then drops the orphaned target individual (903) **and** the dangling evidence node (917) while keeping the still-referenced source (902) and the direct `results_in_specification_of` extension onto it
- `test_nested_fix_report_records_deletions()`: End-to-end `gocam_ttl.main()` with `--fix-nested-anatomy --nested-fix-report` on `5c4605cc00000891.ttl`: asserts the report's last column is `Action`, there are 4 `delete` rows with blank `New Source`/`New Relation`, and the written output model has the nested edges + their orphaned target individuals + their evidence individuals (917/927/920/923) removed while the direct `results_in_specification_of` extensions survive
- `test_get_groups_falls_back_to_statement_level_providedby()`: Tests that a model with no model-level `providedBy` (providedby_statement_only_example.ttl) still reports its group: `get_groups()` falls back to the statement-level `providedBy` (`http://informatics.jax.org`) and `gocam.groups` resolves to `MGI`. Regression for the blank Groups column (MGI_MGI_104518 and ~100 other corpus models)
- `test_get_groups_prefers_model_level_when_present()`: Tests that when the model node DOES carry `providedBy` (MGI_MGI_1100089.ttl), `get_groups()` returns exactly that model-level value — the statement-level fallback must not activate or double-count
- `test_get_primary_go_terms()`: Tests that `get_primary_go_terms()` on 5966411600000001.ttl's GO:0120045 annotation returns `{"MF": [GO:0003674], "BP": [GO:0120045]}` (type URIs, one per aspect) and no `"CC"` key
- `test_resolve_mf_type_direct_uri()`: Tests that `_resolve_mf_type()` returns the input `URIRef` unchanged when it is a known MF URI (GO:0042802), using an empty graph
- `test_resolve_mf_type_non_mf_uri_returns_none()`: Tests that `_resolve_mf_type()` returns `None` for a non-MF (BP) URI (GO:0006954), using an empty graph
- `test_resolve_mf_type_complement_of_mf()`: Tests that `_resolve_mf_type()` resolves an `owl:complementOf` bnode class expression to the complemented MF URI (GO:0042802) via the `owl:complementOf` triple in a synthetic graph (NOT-qualified MF handling)
- `test_gp_mf_relation_allows_enables()`: Verifies no annotation in MGI_MGI_1100089.ttl is flagged `invalid_gp_mf_relation`, confirming `enabled_by` backbone edges are accepted
- `test_gp_mf_relation_allows_contributes_to()`: Verifies the single annotation in contributes_to_example.ttl is not flagged `invalid_gp_mf_relation` and stays standard, confirming `contributes_to` (RO:0002326) is a valid GP→MF relation
- `test_gp_mf_relation_rejects_other_predicate()`: Verifies invalid_gp_mf_relation_example.ttl's annotation is flagged `invalid_gp_mf_relation` and lands non-standard (0 standard, 1 non-standard)
- `test_print_non_standard_annotation_failed_checks_includes_gp_mf_relation()`: Verifies `print_non_standard_annotation_failed_checks()` output for invalid_gp_mf_relation_example.ttl contains `"invalid_gp_mf_relation"`
- `test_collect_model_files_skip_filenames()`: Tests that `collect_model_files()` with `skip_filenames={"b.ttl"}` returns only a.ttl and c.ttl (and ignores notes.txt) from a temp directory
- `test_collect_model_files_combines_filters()`: Tests that `collect_model_files()` applies `skip_prefixes`, `skip_filenames`, and `model_id_filter` together, returning only the one file passing all three
- `test_classify_model_files_gives_the_reason_for_every_skipped_file()`: `classify_model_files()` returns the paths to process and `(filename, reason, detail)` for every other `.ttl` (`skip_prefix` + the prefix, `skip_list`, `not_in_model_id_list`; first matching rule; sorted by file name; non-`.ttl` files in neither list). `collect_model_files()` is its first element
- `test_skipped_models_report_cli()`: End-to-end `main()` over a temp folder (a normal model, a `SYNGO_` file, a skip-list file, a modelstate-`delete` model) with `--skipped-models-report`: the TSV has one row per skipped model with its reason (the skip-list row's `Detail` is the list file), the stats report has only the remaining model, and the run prints `Model files (.ttl) found: 4`, one `Skipped, ...` line per rule (0 for a prefix that matched nothing) and `Models reported: 1`
- `test_builder_api_state_defaults()`: Verifies the session builder initializes the OLS API state correctly (`resolve_labels_api=False`, empty `_api_label_cache`, `_api_session=None`, `_api_consecutive_failures=0`, `_api_disabled=False`) and the `OLS4_TERMS_URL`/`OLS4_TIMEOUT`/`OLS4_MAX_CONSECUTIVE_FAILURES` constants
- `test_select_label_prefers_defining_ontology()`: Tests that `_select_label()` returns the label from the `is_defining_ontology=True` entry (the `cl` "neuron") over same-label entries from other ontologies and junk labels
- `test_select_label_prefix_match_when_no_defining()`: Tests that `_select_label()` falls back to the entry whose `ontology_name` matches the CURIE prefix when none is defining (picks `uberon` for `UBERON:0000955`)
- `test_select_label_first_real_label_fallback()`: Tests that `_select_label()` returns the first non-junk label when there is no defining entry and no prefix match, skipping a junk label equal to the ID fragment
- `test_select_label_single_defining()`: Tests that `_select_label()` returns `"germ cell"` for a single defining-ontology entry
- `test_select_label_empty_returns_none()`: Tests that `_select_label()` returns `None` for an empty term list
- `test_select_label_only_junk_returns_none()`: Tests that `_select_label()` returns `None` when every candidate label is junk (equal to the ID fragment/CURIE), even the defining one
- `test_select_label_defining_junk_falls_through_to_real()`: Tests that `_select_label()` skips a defining entry whose label is a junk ID and returns the first real label from a later non-defining entry
- `test_fetch_label_from_ols_success()`: Tests `_fetch_label_from_ols()` with a `_FakeSession` returning a valid OLS4 payload — returns `"neuron"`, makes exactly one HTTP call, leaves `_api_consecutive_failures` at 0 and `_api_disabled` `False`
- `test_fetch_label_from_ols_network_error_returns_none()`: Tests that `_fetch_label_from_ols()` returns `None` and increments `_api_consecutive_failures` on a `requests.ConnectionError`
- `test_fetch_label_from_ols_circuit_breaker()`: Tests that after `OLS4_MAX_CONSECUTIVE_FAILURES` consecutive failures `_api_disabled` becomes `True` and a subsequent call returns `None` with no further network request (`session.calls == 0`)
- `test_fetch_label_from_ols_http_error_returns_none()`: Tests that `_fetch_label_from_ols()` returns `None` and increments `_api_consecutive_failures` on a non-2xx response (`raise_for_status()` raises)
- `test_fetch_label_from_ols_non_dict_json_returns_none()`: Tests that `_fetch_label_from_ols()` returns `None` and increments `_api_consecutive_failures` when the 2xx JSON body is a non-dict (no `_embedded`)
- `test_term_label_api_fallback()`: Tests that `term_label()` returns `"neuron"` for a CL URI when `resolve_labels_api=True` with a wired-up `_FakeSession` (via the `api_builder` fixture), confirming the OLS4 fallback path is reached
- `test_term_label_api_cached_once()`: Verifies a successful OLS lookup is cached so a second `term_label()` on the same URI returns the label without a second network request (`session.calls == 1`)
- `test_term_label_api_miss_negative_cached()`: Verifies an OLS miss (0 terms) is negatively cached so the CURIE fallback is returned on the second call without a second request (`session.calls == 1`)
- `test_term_label_api_disabled_no_network()`: Verifies that with `resolve_labels_api=False`, `term_label()` returns the CURIE and `_fetch_label_from_ols` is never invoked (monkeypatched to raise if called)
- `test_term_label_api_network_error_returns_curie()`: Verifies a `requests.ConnectionError` during an OLS lookup makes `term_label()` return the CURIE rather than raise
- `test_gocam_ttl_parser_has_no_label_api_flag()`: Verifies the CLI parser exposes `--no-label-api`, setting `no_label_api=True` when present and `False` by default
- `test_plan_nested_anatomy_fixes_warn_param()`: Verifies `plan_nested_anatomy_fixes(gocam, warn=False)` returns the same plan (same `bnode_id`s, length 1) as the default call on 5966411600000001.ttl — `warn` only suppresses output
- `test_model_stats_base_header()`: Verifies `ModelStats.base_header()` returns exactly the 12-column `--basic-report` header (`MF->MF Edges` right after `MF-causal->MF Edges`)
- `test_model_stats_base_row_formatting()`: Verifies `to_base_row()` renders `mixed_annotation_type=True` as `"Yes"`, a groups list as pipe-separated, and numeric fields as strings
- `test_model_stats_base_row_empties()`: Verifies `to_base_row()` renders empty `groups`/`multi_evidence_go_terms` and a `None` `modelstate` as `""`, and `mixed_annotation_type=False` as `"No"`
- `test_model_stats_extended_header()`: Verifies `extended_header()` is the 12 base columns + 5 triage columns (`Nested MF/BP/CC Extensions`, `Fixable (Standard)`, `Fixable (Non-Standard)`) + one `fail:<name>` column per `CHECK_NAMES` entry (`17 + len(CHECK_NAMES)` total)
- `test_model_stats_extended_row_failcounts_order()`: Verifies `to_extended_row()` emits columns 12–16 (0-based) as the nesting/fixable counts and the `fail:` columns in `CHECK_NAMES` order (correct count at the `edge_without_evidence` position, `"0"` elsewhere)
- `test_nesting_attributable_checks_subset_of_check_names()`: Verifies every `NESTING_ATTRIBUTABLE_CHECKS` entry is also in `CHECK_NAMES`
- `test_compute_model_stats_base()`: Verifies `compute_model_stats` on MGI_MGI_1100089.ttl returns `standard_count == 28`, a non-zero `std_multi_evidence_count`, a 12-element base row, and leaves extended fields (`nested_bp_count`, `fixable_standard_count`) at 0
- `test_compute_model_stats_nested_buckets()`: Verifies `compute_model_stats(..., extended=True)` on 5966411600000001.ttl reports `nested_bp_count == 1` and `nested_mf_count == nested_cc_count == 0`
- `test_compute_model_stats_failure_counts()`: Verifies on SYNGO_5371.ttl that `failure_counts` has a key for every `CHECK_NAMES` entry, `failure_counts["invalid_mf_cc_relation"] >= 1`, and `failure_counts["mf_causal_mf"] == 0`
- `test_compute_model_stats_edge_without_evidence_count()`: Verifies `compute_model_stats(..., extended=True)` on 66c7d41500000016.ttl records `failure_counts["edge_without_evidence"] >= 1`
- `test_compute_model_stats_fixable_standard()`: Verifies on mf_nested_anatomy_example.ttl (standard annotation with a nested anatomy edge) that `fixable_standard_count == 1` and `fixable_nonstandard_count == 0`
- `test_compute_model_stats_fixable_nonstandard()`: Verifies on mf_nested_anatomy_noev_example.ttl (fixer target whose failed checks are all in `NESTING_ATTRIBUTABLE_CHECKS`) that `fixable_nonstandard_count == 1` and `fixable_standard_count == 0`
- `test_compute_model_stats_unfixable_nonstandard()`: Verifies on mf_nested_anatomy_unfixable_example.ttl (fixer target whose only failed check, `invalid_gp_cc_relation`, is NOT in `NESTING_ATTRIBUTABLE_CHECKS`) that neither fixable count increments and `failure_counts["invalid_gp_cc_relation"] >= 1`
- `test_no_gp_at_all_flags_gp_less_annotation()`: Verifies in no_gp_at_all_example.ttl that the GP-less annotation has `failed_checks == {"no_gp_at_all"}` (all edges recorded) and is non-standard, while the GP-bearing annotation passes and is standard
- `test_no_gp_at_all_in_check_names()`: Verifies `"no_gp_at_all"` is in `CHECK_NAMES` and absent from `NESTING_ATTRIBUTABLE_CHECKS`
- `test_no_gp_at_all_in_criteria_report()`: Verifies `print_non_standard_annotation_failed_checks` on no_gp_at_all_example.ttl emits at least one row containing `"no_gp_at_all"`
- `test_relation_fixtures_keep_one_standard_annotation()`: Verifies that after GP backbones were added, each of mf_cc_relation_example, mf_bp_relation_example, bp_cc_relation_example, mf_occurs_in_anatomy_example has exactly one standard annotation with empty `failed_checks` and at least one GP endpoint
- `test_modelstate_prefers_delete_when_multivalued()`: Verifies a model carrying multiple `modelstate` values including `"delete"` (multi_modelstate_delete_example.ttl) reports `gocam.modelstate == "delete"` regardless of rdflib iteration order
- `test_collect_model_remainders_fixable_row()`: Tests `collect_model_remainders(builder, gocam)` (from `remainders_report.py`) on 5966411600000001.ttl — verifies it returns a row for `CL:0000202 ─part of→ EMAPA:17597` with `Fixable="Yes"` and a `nested_bp_extensions` bucket hit
- `test_main_callable()`: Tests that `gocam_ttl.main()` runs end-to-end on a single model and writes a TSV with a header row to `--report-file` (with `GoCamGraphBuilder` monkeypatched to the session builder)
- `test_report_file_extended_by_default()`: Verifies `--report-file` writes the extended header (`ModelStats.extended_header()`) by default when no `--basic-report` flag is passed
- `test_report_file_basic_with_flag()`: Verifies `--basic-report` switches `--report-file` back to the base 12-column header (`ModelStats.base_header()`)
- `test_get_evidence_metadata_reference_only()`: Verifies `get_evidence_metadata(uri, reference_only=True)` on reference_only_evidence_example.ttl returns only the `dc:source` component (`(("…/dc/elements/1.1/source", ("PMID:1111",)),)`) and `()` for evidence with no `dc:source`
- `test_reference_only_evidence_classification()`: Parametrized over subgraphs A–E × `reference_only_evidence` False/True (set on the session builder via `monkeypatch.setattr`) — by default all five are non-standard with `failed_checks == {"inconsistent_evidence"}`; reference-only makes A, B, D, E standard and leaves C (PMID differs) non-standard
- `test_reference_only_evidence_does_not_change_split()`: With the builder in reference-only mode, subgraph D is standard, yet after `split_evidence_and_write_ttl()` its `enabled_by` axiom keeps exactly one of its two same-PMID evidence — splitting still groups on the full signature
- `test_reference_only_evidence_rejects_split_evidence()`: `main()` with `--reference-only-evidence --split-evidence` exits with code 2, the argparse error line names both flags, and `GoCamGraphBuilder` is never constructed (fails fast)
- `test_reference_only_evidence_cli_report()`: End-to-end `main()` with `--reference-only-evidence --basic-report --report-file`; the fake builder factory requires the `reference_only_evidence` kwarg, and the stats row reports 4 standard / 1 non-standard annotations
- `test_get_title_replaces_tabs_and_line_breaks()`, `test_get_title_changes_none_for_plain_title()`, `test_get_title_changes_flattened()`, `test_get_title_changes_multiple_titles()`, `test_get_title_changes_ignores_repeated_title()`, `test_title_changes_report_cli()`: `get_title()` flattens `\t`/`\n`/`\r` to spaces; `GoCamGraph.get_title_changes()` returns `(title, original, change)` rows (`flattened`; `kept` then `dropped` for several titles; none for a plain or repeated title); `--title-changes-report` writes them with `gomodel:` IDs and escaped originals. The models are written to `tmp_path` by `_write_title_model()` (not `resources/test/`)
- `tests/test_makefile_non_std.py`: runs `make non_std` against the real Makefile with `PYTHON` pointed at a fake interpreter that logs its argv and writes the report files. `test_non_std_runs_report_only_pass` (no `--split-evidence`/`--output-dir`/`--date-change-report`, no `models_split/`; `--reference-only-evidence` passed by default), `test_non_std_skips_when_up_to_date`, `test_non_std_reruns_when_reference_only_toggled` (default and `1` are the same mode; `0` reruns), `test_reference_only_is_switched_off_with_0_or_empty` (as a make variable or from the environment; the marker says `reference_only_evidence=0`), `test_reference_only_mode_is_printable` (`print-REFERENCE_ONLY` is `1` or `0`), `test_non_std_reruns_when_skip_list_changes`, `test_non_std_reruns_after_failed_pass` (a pass that fails before writing the remainders report is redone), `test_python_env_var_does_not_change_recipes` (an exported `PYTHON` is ignored), `test_non_std_reruns_for_folder_without_title_changes` (a marker without the title-changes path reruns the pass), `test_non_std_writes_the_skipped_models_report` (`--skipped-models-report <TARGET_DIR>/report_pass_skipped_<DATE>.tsv`, the three `--skip-prefix` values, `print-SKIP_PREFIXES`), `test_non_std_reruns_for_folder_without_skipped_models_report`, `test_non_std_downloads_ontologies_into_target_dir` (with a fake `wget` first on `PATH`: GO/RO/groups.yaml land in `<TARGET_DIR>/` and reach gocam_ttl.py, no `.tmp` left, a same-day re-run downloads nothing), `test_failed_download_leaves_no_ontology_file` (a failed `wget` leaves no `go_current.json` and the next run downloads again), `test_lego_journal_stays_in_target` (`LEGO_JOURNAL` stays `target/blazegraph-lego.jnl`; GO/RO/groups paths are `target_<DATE>/...`); `test_non_std_runs_report_only_pass` also checks `--title-changes-report <TARGET_DIR>/title_changes.tsv`
- `tests/test_export_sae_gpads.py`: runs the real `export_sae_gpads.sh` end to end with every Makefile path (`TARGET_DIR`, ontologies, `LEGO_JOURNAL`) and `PYTHON` overridden through `MAKEFLAGS`, a fake minerva checkout on `dev` (its `bin/minerva-cli.sh` writes an empty journal and one GPAD 2.0 per model), and a fake `java`. `test_writes_title_lookup_for_selected_models`, `test_writes_title_changes_for_selected_models`, `test_selection_reads_the_causal_column_not_mf_mf_edges` (a stats report that also has `MF->MF Edges`: 0 causal / 5 MF→MF is selected, 2 causal is excluded `mf_causal_nonzero`), `test_fails_without_title_changes_report`, `test_reference_only_evidence_is_on_by_default` and `test_reference_only_evidence_can_be_switched_off` (`0` or empty: provenance and `.non_std_mode` agree, and the mode is printed at step 1), `test_run_logs_every_filter` (`reports/FILTERS.txt` is printed at the end, `skip_prefixes=` is in the provenance, the skipped-models report is copied to `reports/`)
- `tests/test_collect_sae_reports.py`: `SUMMARY.txt` per step, and `FILTERS.txt` from a run folder where every filter stopped something (`Run.full_step1()`): report-pass skips per rule incl. a 0 line, selection reasons and per-group breakdowns, steps 2 and 3, steps not run yet, unaccounted model files, a folder without the skipped-models report
- `tests/test_docker_scripts.py`: tests `docker/build_image.sh` and `docker/run_sae.sh` with a fake `docker` (logs argv; `FAKE_IMAGE_MISSING=1` makes `image inspect` fail) and, where needed, a fake `git` for `ls-remote`. build_image: resolves `MINERVA_REF` to a commit and passes both as build args; fails without a docker call for an unknown ref; `DOCKER_NETWORK` becomes `--network` (none by default). run_sae: the `docker run` command (user, `HOME=/tmp`, `PYTHONPATH`, same-path mounts, no `-t` without a terminal), git-top-level vs plain models mount, a single mount for models inside the repo, forwarding only set settings (never `MINERVA_CLI_DIR`/`MINERVA_BRANCH`/`LEGO_JOURNAL`), `DATE` defaulting to the host's date, the `SKIP_LIST` mount and the missing-`SKIP_LIST` error, `--sig-proxy=false` only without a terminal (pty-based test for the terminal case), `TINI_KILL_PROCESS_GROUP=1`, finding the models' git top level without `git -C` (fake git 1.8.3), `--user` from `SUDO_UID`/`SUDO_GID` under sudo, usage errors, refusing `REBUILD_MINERVA`, building a missing image, and `DOCKER_NETWORK` passed as `--network` to the run and to an automatic build (not forwarded as `-e`)
