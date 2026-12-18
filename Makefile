# Use bash so recipes can run `set -o pipefail` (the system make is GNU 3.81, which
# silently ignores .SHELLFLAGS). Recipes that pipe a command into `tee` prepend
# `set -o pipefail` so a crash in `python3 ... | tee log` is not hidden by tee's
# exit 0 (which made `make` report "Pipeline complete" on a failed run).
SHELL := /bin/bash

# Configuration
DATE := $(shell date +%Y%m%d)
TARGET_DIR := target_$(DATE)
MODELS_DIR := /Users/ebertdu/go/noctua-models/models
MINERVA_CLI_DIR := /Users/ebertdu/go/minerva/minerva-cli
# GO, RO and groups.yaml are downloaded into each run's $(TARGET_DIR) on its first
# run, so the reports sit next to the exact files they were built from. The large
# ontology journal minerva builds from go-lego.owl stays shared in target/.
GO_ONTOLOGY := $(TARGET_DIR)/go_current.json
RO_ONTOLOGY := $(TARGET_DIR)/ro_current.owl
GROUPS_YAML := $(TARGET_DIR)/groups.yaml
# RO again, as obographs JSON: what ontobio's gocamgen reads (see gocamgen_sae_models.sh)
RO_JSON := $(TARGET_DIR)/ro_current.json
LEGO_JOURNAL := target/blazegraph-lego.jnl

# Python interpreter for every recipe. Override on the command line only
# (`make PYTHON=env/bin/python ...`); an exported PYTHON is deliberately ignored.
PYTHON := python3

# Optional list of .ttl filenames to skip (one per line), e.g. true GO-CAMs.
# Produce via gocam-py's fetch_true_go_cams.sh, then extract success model IDs as <id>.ttl.
# Usage: make pipeline SKIP_LIST=path/to/true_gocam_skip_list.txt
SKIP_LIST ?=
# Model files whose name starts with one of these are skipped by every gocam_ttl.py
# pass (SynGO, Reactome and YeastPathways imports). They get no row in the reports.
SKIP_PREFIXES := SYNGO R-HSA YeastPathways
SKIP_PREFIX_ARGS = $(foreach p,$(SKIP_PREFIXES),--skip-prefix $(p))

# Whether to pass --split-evidence to the unwinder. Defaults to enabled.
# Usage: make pipeline SPLIT_EVIDENCE=     (disable)
#        make pipeline SPLIT_EVIDENCE=1    (enable, default)
SPLIT_EVIDENCE ?= 1

# Reporting only: pass --reference-only-evidence so inconsistent_evidence fires only
# when the evidence reference (dc:source, e.g. PMID) differs across edges. Affects
# only the `non_std` report pass (the CLI forbids combining it with --split-evidence);
# switching it reruns that pass (see $(NON_STD_MODE)). On by default; 0 or empty
# switches it off, on the command line or in the environment.
# Usage: make non_std                             (on, default)
#        make non_std REFERENCE_ONLY_EVIDENCE=0   (off: compare all evidence metadata)
REFERENCE_ONLY_EVIDENCE ?= 1
# The setting as 1 or 0 (`make -s print-REFERENCE_ONLY`).
REFERENCE_ONLY := $(if $(filter-out 0,$(strip $(REFERENCE_ONLY_EVIDENCE))),1,0)

# Output directories and files
MODELS_SPLIT := $(TARGET_DIR)/models_split
MODELS_SPLIT_ORIG := $(TARGET_DIR)/models_split_orig
BLAZEGRAPH_DEV := $(TARGET_DIR)/blazegraph-dev.jnl
BLAZEGRAPH_PROD := $(TARGET_DIR)/blazegraph-prod.jnl
GPAD_EXPORT_DEV := $(TARGET_DIR)/gpad_export_dev
GPAD_EXPORT_PROD := $(TARGET_DIR)/gpad_export_prod
GPAD_DEV := $(TARGET_DIR)/gpad_export_dev.gpad
GPAD_PROD := $(TARGET_DIR)/gpad_export_prod.gpad
GPAD_DIFF := $(TARGET_DIR)/gpad_diff.txt
REPORT_FILE := $(TARGET_DIR)/noctua_models_graph_counts_$(DATE).tsv
CRITERIA_FAIL_REPORT := $(TARGET_DIR)/models_split_criteria_failures_$(DATE).tsv
DATE_CHANGE_REPORT := $(TARGET_DIR)/date_changes_$(DATE).tsv
NON_STD_REPORT := $(TARGET_DIR)/remainders_report_$(DATE).tsv
NON_STD_LOG := $(TARGET_DIR)/remainders_report_$(DATE).log
NON_STD_MODE := $(TARGET_DIR)/.non_std_mode
# Models whose reported title differs from their dc:title (see `non_std`)
TITLE_CHANGES := $(TARGET_DIR)/title_changes.tsv
# The model files `make non_std` did not report on, with the reason (skip prefix,
# skip list, modelstate "delete").
SKIPPED_MODELS_REPORT := $(TARGET_DIR)/report_pass_skipped_$(DATE).tsv
MODELS_NESTED_FIXED := $(TARGET_DIR)/models_nested_fixed
NESTED_FIX_REPORT := $(TARGET_DIR)/nested_fixes_$(DATE).tsv
NESTED_FIX_LOG := $(TARGET_DIR)/nested_fixes_$(DATE).log
# Issue #30: the whole (unsplit) $(MODELS_DIR) corpus in one journal + one GPAD per model
BLAZEGRAPH_FULL := $(TARGET_DIR)/blazegraph-full.jnl
GPAD_EXPORT_FULL := $(TARGET_DIR)/gpad_export_full

# Issue #30: the SAE models regenerated from GPAD (gocamgen_sae_models.sh), and the
# optional round-trip check on them (roundtrip_sae_models.sh): their own journal and
# one GPAD per model, to compare with gpad_sae/
MODELS_SAE := $(TARGET_DIR)/models_sae
BLAZEGRAPH_SAE := $(TARGET_DIR)/blazegraph-sae.jnl
GPAD_ROUNDTRIP := $(TARGET_DIR)/gpad_roundtrip

# Java heap for minerva-cli in the gpad_export_full and gpad_roundtrip targets
MINERVA_CLI_MEMORY ?= 12G

# Google Drive folder for published report sheets (override on the CLI if needed)
GDRIVE_FOLDER_ID ?= 1ORulffGbEQANu8-jViGJaFn-mPMpQRfs

# Default target
.PHONY: all test clean pipeline fix_nested_anatomy
all: pipeline

# Run tests
test: target/go_20250601.json
	pytest

# Download GO ontology (specific version for tests)
%/go_20250601.json:
	mkdir -p $*
	wget https://release.geneontology.org/2025-06-01/ontology/go.json -O $@

# Per-run inputs (see GO_ONTOLOGY above). The rules name $(TARGET_DIR) rather than
# the variables, so overriding e.g. GO_ONTOLOGY=... on the command line never
# downloads into that path. Each downloads to $@.tmp and renames it only on
# success, so a broken-off download leaves no file make would treat as up to date.

# Download current GO ontology
$(TARGET_DIR)/go_current.json:
	mkdir -p $(@D)
	wget https://current.geneontology.org/ontology/go.json -O $@.tmp
	mv $@.tmp $@

# Download current RO ontology
$(TARGET_DIR)/ro_current.owl:
	mkdir -p $(@D)
	wget http://purl.obolibrary.org/obo/ro.owl -O $@.tmp
	mv $@.tmp $@

# Download current RO ontology as obographs JSON (for ontobio's gocamgen)
$(TARGET_DIR)/ro_current.json:
	mkdir -p $(@D)
	wget http://purl.obolibrary.org/obo/ro.json -O $@.tmp
	mv $@.tmp $@

# Download groups.yaml for resolving group URIs to labels
$(TARGET_DIR)/groups.yaml:
	mkdir -p $(@D)
	wget https://raw.githubusercontent.com/geneontology/go-site/master/metadata/groups.yaml -O $@.tmp
	mv $@.tmp $@

# Full pipeline
pipeline: $(GPAD_DIFF)
	@echo "Pipeline complete. Results in $(TARGET_DIR)/"

# Just split evidence, don't run GPAD diff
models_split: $(MODELS_SPLIT)
	@echo "Pipeline complete. Results in $(TARGET_DIR)/"

# Step 1: Run the unwinder to create split models
$(MODELS_SPLIT): $(GO_ONTOLOGY) $(RO_ONTOLOGY) $(GROUPS_YAML)
	mkdir -p $(MODELS_SPLIT)
	set -o pipefail; $(PYTHON) src/gocam_unwinder/gocam_ttl.py \
		-d $(MODELS_DIR) \
		-o $(GO_ONTOLOGY) \
		-r $(RO_ONTOLOGY) \
		--groups-yaml $(GROUPS_YAML) \
		$(SKIP_PREFIX_ARGS) \
		$(if $(SKIP_LIST),--skip-file $(SKIP_LIST),) \
		$(if $(SPLIT_EVIDENCE),--split-evidence,) \
		--output-dir $(MODELS_SPLIT) \
		--report-file $(REPORT_FILE) \
		--criteria-fail-report $(CRITERIA_FAIL_REPORT) \
		--remainders-report $(NON_STD_REPORT) \
		--date-change-report $(DATE_CHANGE_REPORT) \
		| tee $(TARGET_DIR)/gocam_ttl.log
	touch $@

# Step 2: Copy original models that were split for comparison
$(MODELS_SPLIT_ORIG): $(MODELS_SPLIT)
	mkdir -p $(MODELS_SPLIT_ORIG)
	@for file in $(MODELS_SPLIT)/*; do \
		basename=$$(basename "$$file"); \
		original="$(MODELS_DIR)/$$basename"; \
		if [ -f "$$original" ]; then \
			cp "$$original" $(MODELS_SPLIT_ORIG)/; \
		fi; \
	done
	touch $@

# Step 3a: Create dev blazegraph journal (split models)
$(BLAZEGRAPH_DEV): $(MODELS_SPLIT)
	rm -f $(BLAZEGRAPH_DEV)
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=12G bin/minerva-cli.sh \
		--import-owl-models \
		-j $(CURDIR)/$(BLAZEGRAPH_DEV) \
		-f $(CURDIR)/$(MODELS_SPLIT)

# Step 3b: Create prod blazegraph journal (original models)
$(BLAZEGRAPH_PROD): $(MODELS_SPLIT_ORIG)
	rm -f $(BLAZEGRAPH_PROD)
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=12G bin/minerva-cli.sh \
		--import-owl-models \
		-j $(CURDIR)/$(BLAZEGRAPH_PROD) \
		-f $(CURDIR)/$(MODELS_SPLIT_ORIG)

# Step 4a: Export GPAD from dev journal
$(GPAD_EXPORT_DEV): $(BLAZEGRAPH_DEV)
	mkdir -p $(GPAD_EXPORT_DEV)
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=12G bin/minerva-cli.sh \
		--lego-to-gpad-sparql \
		-i $(CURDIR)/$(BLAZEGRAPH_DEV) \
		-ontojournal $(CURDIR)/$(LEGO_JOURNAL) \
		--gpad-output $(CURDIR)/$(GPAD_EXPORT_DEV)
	touch $@

# Step 4b: Export GPAD from prod journal
$(GPAD_EXPORT_PROD): $(BLAZEGRAPH_PROD)
	mkdir -p $(GPAD_EXPORT_PROD)
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=12G bin/minerva-cli.sh \
		--lego-to-gpad-sparql \
		-i $(CURDIR)/$(BLAZEGRAPH_PROD) \
		-ontojournal $(CURDIR)/$(LEGO_JOURNAL) \
		--gpad-output $(CURDIR)/$(GPAD_EXPORT_PROD)
	touch $@

# Step 5a: Sort and dedupe dev GPAD
$(GPAD_DEV): $(GPAD_EXPORT_DEV)
	cat $(GPAD_EXPORT_DEV)/* | grep -v gpa-version | sort | uniq > $(TARGET_DIR)/gpad_export_dev.unsorted.gpad
	$(PYTHON) sort_gpad_col12.py -f $(TARGET_DIR)/gpad_export_dev.unsorted.gpad > $@

# Step 5b: Sort and dedupe prod GPAD
$(GPAD_PROD): $(GPAD_EXPORT_PROD)
	cat $(GPAD_EXPORT_PROD)/* | grep -v gpa-version | sort | uniq > $(TARGET_DIR)/gpad_export_prod.unsorted.gpad
	$(PYTHON) sort_gpad_col12.py -f $(TARGET_DIR)/gpad_export_prod.unsorted.gpad > $@

# Step 6: Generate GPAD diff
$(GPAD_DIFF): $(GPAD_PROD) $(GPAD_DEV)
	diff $(GPAD_PROD) $(GPAD_DEV) > $@ || true
	@echo "GPAD diff written to $@"

# Report-only pass: stats, criteria-failure and remainders reports from one
# gocam_ttl.py run over $(MODELS_DIR), plus $(TITLE_CHANGES), the models whose
# reported title differs from their dc:title (tabs and line breaks replaced with
# spaces, or other titles dropped). No evidence splitting (no models_split,
# no blazegraph, no GPAD export). It passes --reference-only-evidence (evidence
# compared by its reference only) unless REFERENCE_ONLY_EVIDENCE is 0 or empty.
#
# It is a file target on $(NON_STD_REPORT), so a same-day re-run (e.g. of
# export_sae_gpads.sh) skips it when the reports are up to date. gocam_ttl.py
# writes the remainders report last, after a complete pass, so a pass that fails
# or is interrupted leaves it missing or out of date and the next run redoes it.
# $(NON_STD_MODE) records the settings that change the reports (reference-only
# mode, models dir, skip list, skip prefixes) and the title-changes and
# skipped-models paths; it is rewritten only when they change, which forces a
# re-run. (So a folder written before the title-changes or skipped-models report
# existed gets one on its next run.)
# Known limit: models_split and fix_nested_anatomy write the same report names.
# If one of them runs after `non_std` on the same day, a later `non_std` in the
# same reference-only mode sees the reports as up to date.
$(NON_STD_MODE): FORCE
	@mkdir -p $(TARGET_DIR)
	@printf '%s\n' 'reference_only_evidence=$(REFERENCE_ONLY)' \
		'models_dir=$(MODELS_DIR)' 'skip_list=$(SKIP_LIST)' \
		'title_changes=$(TITLE_CHANGES)' 'skip_prefixes=$(SKIP_PREFIXES)' \
		'skipped_models=$(SKIPPED_MODELS_REPORT)' > $@.tmp
	@if cmp -s $@.tmp $@; then rm -f $@.tmp; else mv $@.tmp $@; fi

$(NON_STD_REPORT): $(GO_ONTOLOGY) $(RO_ONTOLOGY) $(GROUPS_YAML) $(NON_STD_MODE)
	set -o pipefail; $(PYTHON) src/gocam_unwinder/gocam_ttl.py \
		-d $(MODELS_DIR) \
		-o $(GO_ONTOLOGY) \
		-r $(RO_ONTOLOGY) \
		--groups-yaml $(GROUPS_YAML) \
		$(SKIP_PREFIX_ARGS) \
		$(if $(SKIP_LIST),--skip-file $(SKIP_LIST),) \
		$(if $(filter 1,$(REFERENCE_ONLY)),--reference-only-evidence,) \
		--report-file $(REPORT_FILE) \
		--criteria-fail-report $(CRITERIA_FAIL_REPORT) \
		--title-changes-report $(TITLE_CHANGES) \
		--skipped-models-report $(SKIPPED_MODELS_REPORT) \
		--remainders-report $@ \
		| tee $(NON_STD_LOG)

.PHONY: non_std FORCE
non_std: $(NON_STD_REPORT)
	@echo "Remainders report: $(NON_STD_REPORT) (stats: $(REPORT_FILE), criteria failures: $(CRITERIA_FAIL_REPORT), title changes: $(TITLE_CHANGES))"

FORCE:

# Fix nested anatomy extensions: de-nest anatomy targets onto the annotation's
# primary term. This is an INDEPENDENT transformation of the source models -- it
# reads $(MODELS_DIR) directly (not the split output) and writes only the changed
# models to its own output dir, so it never conflicts with `models_split`. The CLI
# forbids combining --fix-nested-anatomy with --split-evidence in one invocation;
# run this target separately from the split pipeline.
# NOTE: REPORT_FILE, CRITERIA_FAIL_REPORT, and NON_STD_REPORT are also written here,
# but they are computed BEFORE any mutation so their content is byte-identical to
# what models_split produces -- re-running safely overwrites with identical content.
$(MODELS_NESTED_FIXED): $(GO_ONTOLOGY) $(RO_ONTOLOGY) $(GROUPS_YAML)
	mkdir -p $(MODELS_NESTED_FIXED)
	set -o pipefail; $(PYTHON) src/gocam_unwinder/gocam_ttl.py \
		-d $(MODELS_DIR) \
		-o $(GO_ONTOLOGY) \
		-r $(RO_ONTOLOGY) \
		--groups-yaml $(GROUPS_YAML) \
		$(SKIP_PREFIX_ARGS) \
		$(if $(SKIP_LIST),--skip-file $(SKIP_LIST),) \
		--fix-nested-anatomy \
		--output-dir $(MODELS_NESTED_FIXED) \
		--nested-fix-report $(NESTED_FIX_REPORT) \
		--report-file $(REPORT_FILE) \
		--criteria-fail-report $(CRITERIA_FAIL_REPORT) \
		--remainders-report $(NON_STD_REPORT) \
		| tee $(NESTED_FIX_LOG)
	touch $@

.PHONY: fix_nested_anatomy
fix_nested_anatomy: $(MODELS_NESTED_FIXED)
	@echo "Nested anatomy fixes written to $(MODELS_NESTED_FIXED)/ (report: $(NESTED_FIX_REPORT))"

# Issue #30: load EVERY model in $(MODELS_DIR) (original, unsplit) into one Blazegraph
# journal and export one GPAD per model, named <model-id>.gpad. Unlike the dev/prod
# journals above, this does not go through models_split. Use a minerva-cli built from
# minerva's dev branch: it writes GPAD 2.0, while master still writes 1.1.
# Each step builds into a .tmp path and renames it only on success, so an interrupted
# run leaves no partial journal or export dir that make would treat as up to date.
# Paths go through abspath because the recipes cd into $(MINERVA_CLI_DIR).
$(BLAZEGRAPH_FULL):
	mkdir -p $(TARGET_DIR)
	rm -f $@ $@.tmp
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=$(MINERVA_CLI_MEMORY) bin/minerva-cli.sh \
		--import-owl-models \
		-j $(abspath $@.tmp) \
		-f $(abspath $(MODELS_DIR))
	mv $@.tmp $@

$(GPAD_EXPORT_FULL): $(BLAZEGRAPH_FULL)
	rm -rf $@ $@.tmp
	mkdir -p $@.tmp
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=$(MINERVA_CLI_MEMORY) bin/minerva-cli.sh \
		--lego-to-gpad-sparql \
		-i $(abspath $(BLAZEGRAPH_FULL)) \
		-ontojournal $(abspath $(LEGO_JOURNAL)) \
		--gpad-output $(abspath $@.tmp)
	mv $@.tmp $@

.PHONY: gpad_export_full
gpad_export_full: $(GPAD_EXPORT_FULL)
	@echo "GPADs for all models in $(MODELS_DIR) written to $(GPAD_EXPORT_FULL)/"

# Issue #30, optional QC: load the regenerated SAE models ($(MODELS_SAE)) into their
# own journal and export one GPAD per model, as gpad_export_full does for the
# originals. Rebuilt when models_sae/ is replaced by a new gocamgen run.
$(BLAZEGRAPH_SAE): $(MODELS_SAE)
	rm -f $@ $@.tmp
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=$(MINERVA_CLI_MEMORY) bin/minerva-cli.sh \
		--import-owl-models \
		-j $(abspath $@.tmp) \
		-f $(abspath $(MODELS_SAE))
	mv $@.tmp $@

$(GPAD_ROUNDTRIP): $(BLAZEGRAPH_SAE)
	rm -rf $@ $@.tmp
	mkdir -p $@.tmp
	cd $(MINERVA_CLI_DIR) && \
	MINERVA_CLI_MEMORY=$(MINERVA_CLI_MEMORY) bin/minerva-cli.sh \
		--lego-to-gpad-sparql \
		-i $(abspath $(BLAZEGRAPH_SAE)) \
		-ontojournal $(abspath $(LEGO_JOURNAL)) \
		--gpad-output $(abspath $@.tmp)
	mv $@.tmp $@

.PHONY: gpad_roundtrip
gpad_roundtrip: $(GPAD_ROUNDTRIP)
	@echo "GPADs re-exported from $(MODELS_SAE)/ written to $(GPAD_ROUNDTRIP)/"

# Print a make variable, e.g. `make -s print-REPORT_FILE DATE=20261214`. Lets
# scripts reuse the paths defined here instead of copying them.
print-%:
	@echo '$($*)'

# Publish whichever of the four reports exist in $(TARGET_DIR) to Google Drive as
# Sheets via tsv2sheet. Push-only: does not build the reports. Missing reports are
# skipped; a failed upload aborts. Use DATE=YYYYMMDD to target a specific run's folder.
.PHONY: push-reports
push-reports:
	@set -e; \
	push() { \
		if [ -f "$$1" ]; then \
			echo "Pushing $$1 -> Google Drive folder $(GDRIVE_FOLDER_ID) as \"$$2\""; \
			tsv2sheet --folder-id $(GDRIVE_FOLDER_ID) --title "$$2" "$$1"; \
		else \
			echo "Skipping $$1 (not found)"; \
		fi; \
	}; \
	push "$(REPORT_FILE)" "Standard annotation model stats $(DATE)"; \
	push "$(CRITERIA_FAIL_REPORT)" "Standard annotation criteria failures $(DATE)"; \
	push "$(NON_STD_REPORT)" "Non-standard annotation remainders $(DATE)"; \
	push "$(NESTED_FIX_REPORT)" "Nested anatomical extensions fixed $(DATE)"

# Clean up generated files
clean:
	rm -rf $(TARGET_DIR)

# Clean all target directories
clean-all:
	rm -rf target_*