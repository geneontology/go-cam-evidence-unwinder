# SAE Re-ingest Pipeline Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Make issue #30's reports -> GPAD -> TTL -> noctua-models branch run as a few commands on an Ubuntu 24.04 server, in 3-4 hours, for someone who does not know the internals.

**Architecture:** ontobio gains a batch GPAD -> TTL command that loads the ontologies once and forks workers. The unwinder repo gains the glue: a gocamgen step script, a commit script, an optional round-trip QC step, a reports collector, a setup check, and Docker wrappers that reuse the existing image.

**Tech Stack:** bash, GNU make, Python 3.10 (rdflib, ontobio, click, multiprocessing), Docker, pytest.

**Affected Areas:** ontobio `rdfgen/gocamgen` + `bin/validate.py`; unwinder shell scripts, Makefile, `docker/`, docs.

**Spec:** `.specs/2026-12-16-sae-pipeline-design.md`

---

## Context

`docker/run_sae.sh` already produces `target_<DATE>/gpad_sae/<id>.gpad` for the ~45,500 selected models. ontobio's `gpad2gocams --group_by_model` converts one GPAD per call and spends 33 of its 34 seconds loading ontologies, so it cannot be looped. Nothing connects the two repos, puts the TTLs into noctua-models, or gathers the reports.

## Global Constraints

- Two repos, two branches: `go-cam-evidence-unwinder` @ `issue-30-sae-gpad-export`, `ontobio` @ `gocamgen-annotation-editor-sae`. Layout: both and `noctua-models` are siblings.
- No `git commit` by Claude in either repo (`git add` only). Tests may commit inside pytest temp repos.
- `docker/run_sae.sh` and `docker/build_image.sh` are not edited; `tests/test_docker_scripts.py` passes unchanged.
- Shell scripts: `set -euo pipefail`, bash 3.2 compatible (macOS) and bash 5 (Ubuntu); `stat`/`date` calls must work on both.
- A model whose conversion is not `converted` never lands in `models_sae/`.
- Results TSV header, exact: `Model ID<TAB>Status<TAB>Annotations<TAB>Detail`. Statuses, exact: `converted`, `incomplete`, `failed`, `no_annotations`.
- Output names in `target_<DATE>/`, exact: `models_sae/`, `models_sae_incomplete/`, `gocamgen_results_<DATE>.tsv`, `gocamgen_failures_<DATE>.tsv`, `gocamgen.log`, `gocamgen_provenance.txt`, `non_std_pass.log`, `ro_current.json`, `blazegraph-sae.jnl`, `gpad_roundtrip/`, `gpad_roundtrip_diff_<DATE>.tsv`, `gpad_roundtrip_diff_details_<DATE>.txt`, `reports/` (`SUMMARY.txt`, `pr_body.md`).
- Branch name made by the commit step: `sae-reingest-<DATE>`.

## Out of Scope

- Archives; pushing or opening the PR; a GPI; sharding minerva; changes to selection rules or to what gocamgen emits per annotation.

## Review Focus

1. A GPAD whose lines carry another model's `noctua-model-id` -> that model is `failed`, nothing written under either ID (Task 1 test).
2. One model raising an unexpected exception (not `GocamgenException`) -> `failed` with the exception type; the other models still convert (Task 1 test).
3. `commit_sae_models.sh` run when noctua-models has moved off the provenance commit, or has local changes under `models/` -> refuses, touches nothing (Task 5 tests).
4. `gocamgen_sae_models.sh` run on a target dir whose export never finished (no `finished=` line) -> refuses (Task 4 test).
5. Step 1's background report pass fails while minerva is still running -> the run exits non-zero and says which log to read (Task 3 test).

---

## Tasks

### Task 1: ontobio batch conversion (`model_batch.py`)

**Files:**
- Create: `ontobio/ontobio/rdfgen/gocamgen/model_batch.py`
- Modify: `ontobio/ontobio/rdfgen/gocamgen/gocam_builder.py` (`AssocExtractor.__init__(..., quiet=False)`: no `click.echo`/progress bar when quiet)
- Test: `ontobio/tests/test_gocamgen_model_batch.py`

**Interfaces (produces):**
```python
RESULT_HEADER = ["Model ID", "Status", "Annotations", "Detail"]
STATUS_CONVERTED, STATUS_INCOMPLETE, STATUS_FAILED, STATUS_NO_ANNOTATIONS

@dataclass
class ModelResult:
    model_id: str; status: str; annotations: int; detail: str

def preload_lookups() -> None            # ShEx shapes + groups.yaml, once; raises GocamgenException with the cause
def convert_model_gpad(gpad_path, model_annotations_dir, target_dir, builder: GoCamBuilder,
                       incomplete_dir=None) -> ModelResult
def convert_model_gpads(gpad_paths, model_annotations_dir, target_dir, parser_config,
                        incomplete_dir=None, jobs=1, progress=None) -> List[ModelResult]   # sorted by model_id
def write_results(results, path) -> None
def count_by_status(results) -> Dict[str, int]
```
- Model ID = GPAD file name without `.gpad`. Original TTL = `<model_annotations_dir>/<id>.ttl`.
- Per model the builder gets a fresh memory store, a fresh error set, and `model_annotations` = the parsed original TTL.
- `converted` TTLs are written as `<target>/.<id>.ttl.tmp` then renamed. `Detail` is one line (tabs/newlines made spaces), at most 500 characters.
- `jobs > 1`: `multiprocessing.get_context("fork").Pool`, state inherited through a module global set before the pool starts; `imap_unordered`, chunksize 20. No fork available -> in-process.
- `progress(done, total, counts)` is called by the parent after each result.

**Steps:**
- [ ] Tests first (ontologies `tests/resources/go-binding.json` + `ro-gp2term-20210723.json`; GPADs and original TTLs written to `tmp_path`, as `tests/test_validate_cli.py` does): one good model -> `converted`, TTL has the original title and `annotation-editor-sae true`; header-only GPAD -> `no_annotations`, no file; GPAD line the parser rejects -> `failed`, no file; missing original TTL -> `failed`; foreign `noctua-model-id` -> `failed`, no file under either ID; `translate` monkeypatched to raise `RuntimeError` for one model -> that one `failed` with `RuntimeError` in Detail, the other `converted`; model with `model.errors` -> `incomplete`, TTL only in `incomplete_dir`; `jobs=2` gives the same statuses as `jobs=1`; `write_results` header and row order; store does not keep earlier models (context count stays 1).
- [ ] Run: `pytest tests/test_gocamgen_model_batch.py -v` -> fails on import.
- [ ] Implement; re-run -> pass. Also `pytest tests/test_gocamgen.py tests/test_validate_cli.py -m "not slow"` -> still pass.

### Task 2: ontobio CLI `gpads2gocams`

**Files:**
- Modify: `ontobio/bin/validate.py`, `ontobio/ontobio/rdfgen/gocamgen/README.md`
- Test: `ontobio/tests/test_validate_cli.py`

**Interface:** `validate.py gpads2gocams --gpad_dir DIR --model_annotations_dir DIR --target DIR -o ONT [-o ONT ...] [--incomplete_dir DIR] [--report PATH] [--jobs N] [--gpi_path GPI]`. `--report` defaults to `<target>/gocamgen_results.tsv`; `--jobs` defaults to 1. Creates `--target`/`--incomplete_dir` if missing. Prints a progress line every 500 models and a final count per status. Exit 1 (ClickException) when `--gpad_dir` has no `*.gpad`, when `preload_lookups` fails, or when nothing was `converted`; otherwise 0.

**Steps:**
- [ ] Tests: two GPADs (one good, one rejected line) -> exit 0, one TTL, report has both rows; empty dir -> exit 1; all failing -> exit 1 and report still written.
- [ ] Implement, run the file's tests.

### Task 3: unwinder Makefile + parallel step 1 + reports collector

**Files:**
- Modify: `Makefile` (`RO_JSON := $(TARGET_DIR)/ro_current.json` + download rule from `http://purl.obolibrary.org/obo/ro.json`, tmp-then-rename like the others; `MODELS_SAE`, `BLAZEGRAPH_SAE := $(TARGET_DIR)/blazegraph-sae.jnl`, `GPAD_ROUNDTRIP := $(TARGET_DIR)/gpad_roundtrip` built like `BLAZEGRAPH_FULL`/`GPAD_EXPORT_FULL` but from `$(MODELS_SAE)`; `gpad_roundtrip` phony)
- Modify: `export_sae_gpads.sh` (steps 1 and 2 concurrent unless `SAE_PARALLEL=0`; calls the collector at the end)
- Create: `collect_sae_reports.sh`
- Test: `tests/test_export_sae_gpads.py` (exists untracked in the original working copy; bring it over and extend), `tests/test_collect_sae_reports.py`

**Interfaces:**
- `collect_sae_reports.sh <DATE>`: creates `target_<DATE>/reports/`, copies every report that exists (list in the spec's goals + Global Constraints), writes `SUMMARY.txt`. Safe to re-run; never fails because an optional report is absent. Honors make's path overrides through `make -s print-TARGET_DIR`.
- Parallel step 1: report pass in the background with stdout+stderr to `$TARGET_DIR/non_std_pass.log`; on exit of the script for any reason the background job is killed; after `gpad_export_full` returns, `wait` for the report pass; if it failed, print the last 20 log lines and die naming the log.

**Steps:**
- [ ] Tests: existing export tests pass with the default (parallel) and with `SAE_PARALLEL=0`; a failing fake report pass -> non-zero exit, message names `non_std_pass.log`; collector copies what exists and writes `SUMMARY.txt` with the selected / converted / failed counts; collector succeeds on a dir with only step-1 outputs.
- [ ] Implement; `pytest tests/test_export_sae_gpads.py tests/test_collect_sae_reports.py tests/test_makefile_non_std.py`.

### Task 4: `gocamgen_sae_models.sh`

**Files:**
- Create: `gocamgen_sae_models.sh`
- Test: `tests/test_gocamgen_sae_models.py` (fake `python3` on PATH that plays `validate.py gpads2gocams`: writes TTLs and the results TSV from an env-given plan)

**Interface:** `./gocamgen_sae_models.sh` with env `DATE` (default: newest `target_*/sae_gpad_export_provenance.txt` holding `finished=`), `ONTOBIO_DIR` (default `../ontobio`), `JOBS` (default: CPU count, at most 8), `PYTHON` (default `python3`), `ALLOW_MODELS_MOVED=1`, `ONTOBIO_BRANCH` (default `gocamgen-annotation-editor-sae`; a different branch is a warning).
Preconditions (die): provenance exists and has `finished=`; `gpad_sae/` has `*.gpad`; `$ONTOBIO_DIR/bin/validate.py` knows `gpads2gocams`; models dir from provenance exists; its git HEAD equals `models_commit` (skipped when the provenance says not a git checkout).
Runs the converter into `models_sae.tmp` with output to `gocamgen.log` (also shown), then checks: results rows == GPAD count; TTL count == `converted` rows; then replaces `models_sae/`. Writes `gocamgen_failures_<DATE>.tsv` (header + non-`converted` rows), `gocamgen_provenance.txt`, calls the collector, prints counts and the exact `./commit_sae_models.sh` command.

**Steps:**
- [ ] Tests: happy path (outputs, provenance, next-step text); unfinished export refused; moved noctua-models refused and allowed with the override; TTL-count mismatch -> die and no `models_sae/`; default DATE picks the newest finished run.
- [ ] Implement; run tests.

### Task 5: `commit_sae_models.sh`

**Files:**
- Create: `commit_sae_models.sh`
- Test: `tests/test_commit_sae_models.py` (real git in `tmp_path` repos)

**Interface:** `./commit_sae_models.sh [--dry-run]`, env `DATE` (same default rule, but the run must also have `gocamgen_provenance.txt`), `BRANCH` (default `sae-reingest-<DATE>`), `ALLOW_MODELS_MOVED=1`.
Refuses when: `models_sae/` is empty; the checkout's HEAD is not `models_commit`; anything under the models dir is modified or staged; the branch already exists; a TTL in `models_sae/` has no file of that name in the models dir. Then: `git checkout -b`, copy, `git add` the models dir, commit (message: title line + counts + unwinder/ontobio/minerva/noctua-models commits), write `reports/pr_body.md`, print `git push -u origin <branch>` and the `gh pr create --base master --title ... --body-file ...` command. `--dry-run` prints the plan and changes nothing.

**Steps:**
- [ ] Tests: happy path (branch, one commit, only converted models changed, others byte-identical, original branch untouched); each refusal leaves HEAD, branch list and worktree as they were; `--dry-run` changes nothing.
- [ ] Implement; run tests.

### Task 6: round-trip QC

**Files:**
- Create: `roundtrip_sae_models.sh`, `src/gocam_unwinder/gpad_roundtrip.py`
- Test: `tests/test_gpad_roundtrip.py`

**Interface:** `python -m gocam_unwinder.gpad_roundtrip --original DIR --roundtrip DIR --ids FILE --report TSV --details TXT`; `compare_gpad_dirs(original_dir, roundtrip_dir, model_ids) -> List[Row]`. Row: `Model ID, Status (identical|different|missing_roundtrip), Original Lines, Round-trip Lines, Only In Original, Only In Round-trip`. Lines starting with `!` and blank lines are dropped; comparison is on the multiset of remaining lines. Details file: per differing model, `< line` / `> line`. The shell script runs `make gpad_roundtrip`, the comparison over the `converted` IDs, then the collector. Exit 0 when the comparison ran.

**Steps:**
- [ ] Tests for the three statuses, header/date lines ignored, duplicate lines counted.
- [ ] Implement; run tests.

### Task 7: Docker wrappers and setup check

**Files:**
- Create: `docker/common.sh`, `docker/run_gocamgen.sh`, `docker/run_roundtrip.sh`, `docker/run_pipeline.sh`, `docker/check_setup.sh`
- Test: `tests/test_docker_pipeline_scripts.py` (fake docker, as in `tests/test_docker_scripts.py`)

**Interfaces:**
- `common.sh` (sourced): `latest_finished_date <repo>`, `provenance_value <file> <key>`, `sae_docker_args` filling the `args` array with what `run_sae.sh` passes (init, tini group kill, tty / sig-proxy, user incl. sudo, `HOME=/tmp`, network, repo mount + workdir, image build when missing).
- `run_gocamgen.sh`: no arguments. Mounts the repo rw, the ontobio checkout ro, the models' git top level ro (from provenance). Forwards `DATE` (always, resolved on the host), `JOBS`, `ALLOW_MODELS_MOVED`, `ONTOBIO_BRANCH`; sets `ONTOBIO_DIR` and `PYTHONPATH=<repo>/src`. Runs `./gocamgen_sae_models.sh`.
- `run_roundtrip.sh`: mounts the repo only; forwards `DATE`, `MINERVA_CLI_MEMORY`; runs `./roundtrip_sae_models.sh`.
- `run_pipeline.sh <models>`: `DATE` fixed once, `run_sae.sh` then `run_gocamgen.sh`; stops at the first failure.
- `check_setup.sh [models-dir]`: prints OK/WARN/FAIL lines; exit 1 on any FAIL. Checks listed in the spec (item 11).

**Steps:**
- [ ] Tests: the docker argv of each wrapper (mounts, env, command), ontobio missing -> error before any docker call, `run_pipeline.sh` passes one DATE to both and stops when the first fails, `check_setup.sh` FAILs on a missing sibling clone.
- [ ] Implement; `pytest tests/test_docker_pipeline_scripts.py tests/test_docker_scripts.py`.

### Task 8: Docs

**Files:**
- Create: `docs/sae-pipeline.md` (runbook)
- Modify: `README.md` (link + the three commands), `CLAUDE.md` (commands, outputs, new tests)

### Task 9: End-to-end verification on the Mac

- [ ] Timing: `gpads2gocams` on a few hundred real GPADs (made by a small Docker run) with `--jobs 1` and `--jobs 4`; record models/s.
- [ ] `docker/run_pipeline.sh` on a small models folder, `commit_sae_models.sh` against a temporary clone, `docker/run_roundtrip.sh`; read `reports/SUMMARY.txt`.
- [ ] Full test suites of both repos.

---

## Verification Checklist

- [ ] `pytest` (unwinder) and `pytest -m "not slow" tests/test_gocamgen*.py tests/test_validate_cli.py` (ontobio) pass
- [ ] `tests/test_docker_scripts.py` unchanged and passing
- [ ] Small end-to-end Docker run produces `models_sae/`, `reports/SUMMARY.txt`, a commit on `sae-reingest-<DATE>` in a throwaway clone
- [ ] Measured GPAD -> TTL rate supports the under-1-hour estimate, or the doc states the real number
- [ ] New files listed for the user; nothing committed
