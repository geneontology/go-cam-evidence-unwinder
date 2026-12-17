# Per-run ontologies Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Download GO, RO and groups.yaml into each `target_YYYYMMDD/` instead of the shared `target/`.

**Architecture:** Point the three Makefile variables at `$(TARGET_DIR)` and move the three download rules there, downloading via a `.tmp` file. `LEGO_JOURNAL` and the tests' `target/go_20250601.json` stay in `target/`.

**Tech Stack:** GNU make 3.81, bash, pytest (subprocess-driven Makefile tests).

**Affected Areas:** Makefile input paths; Makefile tests; CLAUDE.md and `docker/run_sae.sh` notes.

**Spec:** `.specs/2026-12-16-per-run-ontologies-design.md`

---

## Constraints

- GO URL `https://current.geneontology.org/ontology/go.json`; RO `http://purl.obolibrary.org/obo/ro.owl`; groups `https://raw.githubusercontent.com/geneontology/go-site/master/metadata/groups.yaml` (unchanged).
- `LEGO_JOURNAL := target/blazegraph-lego.jnl` unchanged.
- No git commits (user rule); leave staging to the user.

## Out of Scope

- `run_unwinder.sh`, refreshing `blazegraph-lego.jnl`, deleting old `target/` files.

## Review Focus

- A failed `wget` must not leave `go_current.json` behind (next run must download again).
- A same-day re-run must not download again.
- `GO_ONTOLOGY=<existing file>` on the command line (as the SAE/Makefile tests do) must not trigger a download.

---

## Tasks

### Task 1: Per-run ontology downloads

**Files:**
- Modify: `Makefile` (variables at lines 12-14; download rules at lines 82-95)
- Test: `tests/test_makefile_non_std.py`
- Modify: `CLAUDE.md` (pipeline commands, inputs/outputs, test list), `docker/run_sae.sh` (notes)

**Step 1: Write the failing tests** in `tests/test_makefile_non_std.py`

- Add a fake `wget` (on a tmp `bin/` prepended to `PATH`): logs `[url, -O path]` to `wget.jsonl`, writes `downloaded` to the `-O` path, or with `FAKE_WGET_FAIL=1` writes `partial` and exits 4.
- `Mk.make(..., ontologies=True)`: when `False`, don't pass `GO_ONTOLOGY`/`RO_ONTOLOGY`/`GROUPS_YAML` and put the fake `wget` first on `PATH`.
- `test_non_std_downloads_ontologies_into_target_dir`: first run → 3 downloads (the three URLs above), files `out/go_current.json`, `out/ro_current.owl`, `out/groups.yaml` contain `downloaded`, no `*.tmp` left; gocam_ttl argv has `-o out/go_current.json`, `-r out/ro_current.owl`, `--groups-yaml out/groups.yaml`. Second run → still 3 downloads, still 1 gocam_ttl call.
- `test_failed_download_leaves_no_ontology_file`: `FAKE_WGET_FAIL=1` → make fails, `out/go_current.json` absent, no gocam_ttl call; rerun without it → succeeds, GO file contains `downloaded`.
- `test_lego_journal_stays_in_target`: `make -s print-LEGO_JOURNAL` → `target/blazegraph-lego.jnl`; `make -s print-GO_ONTOLOGY DATE=20990101` → `target_20990101/go_current.json`.

**Step 2: Run to verify they fail**

Run: `pytest tests/test_makefile_non_std.py -v`
Expected: the 3 new tests FAIL (downloads go to `target/`, print gives `target/go_current.json`); existing tests PASS.

**Step 3: Implement in `Makefile`**

- `GO_ONTOLOGY := $(TARGET_DIR)/go_current.json`, `RO_ONTOLOGY := $(TARGET_DIR)/ro_current.owl`, `GROUPS_YAML := $(TARGET_DIR)/groups.yaml`.
- Rules `$(TARGET_DIR)/go_current.json:`, `$(TARGET_DIR)/ro_current.owl:`, `$(TARGET_DIR)/groups.yaml:` — each `mkdir -p $(@D)`, `wget <url> -O $@.tmp`, `mv $@.tmp $@`.

**Step 4: Run tests to verify they pass**

Run: `pytest tests/test_makefile_non_std.py tests/test_export_sae_gpads.py tests/test_docker_scripts.py -v`
Expected: all PASS.

**Step 5: Docs** — CLAUDE.md: `make target/go_current.json` etc. → `make target_$(date +%Y%m%d)/go_current.json`; "Pipeline inputs (in `target/`)" → in `target_YYYYMMDD/` with `blazegraph-lego.jnl` and `go_20250601.json` staying in `target/`; add the 3 tests to the `tests/test_makefile_non_std.py` entry. `docker/run_sae.sh`: "downloads the ontologies and groups.yaml into target/" → into the run's `target_YYYYMMDD/`.

**Step 6: Full suite** — `pytest -q`; expected all pass.
