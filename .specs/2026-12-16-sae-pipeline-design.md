# SAE re-ingest pipeline, end to end (issue #30) — design

## Intent

Someone who does not know how the pieces work should be able to clone three repos
side by side, run a few commands on the Ubuntu 24.04 server (~64 GB RAM), and end up
with a branch of noctua-models holding the regenerated standard-annotation (SAE)
models, plus one folder of reports. Target wall time: 3-4 hours.

```
<work>/
  go-cam-evidence-unwinder/   branch issue-30-sae-gpad-export
  ontobio/                    branch gocamgen-annotation-editor-sae
  noctua-models/              master
```

## What exists, and what is missing

Exists: `docker/run_sae.sh` -> `export_sae_gpads.sh` (reports, journal, GPAD 2.0 per
model, SAE selection -> `target_<DATE>/gpad_sae/`). ontobio's
`gpad2gocams --group_by_model --model_annotations` turns one GPAD into one TTL.

Missing (measured on 2026-12-16, noctua-models @ 0aa021b: 55,955 models, 48,517 in
the stats report, ~45,500 selected):

1. **No batch GPAD -> TTL run.** One `gpad2gocams` call takes 34 s, 33 s of which is
   loading the ontologies; the model itself takes 0.6 s. One call per model is
   ~430 hours. This is the blocker.
2. **gocamgen is not hooked to the unwinder's outputs**: no RO JSON download, no
   Docker entry point, no fixed output path.
3. **No step that puts the new TTLs into noctua-models.**
4. **Reports are scattered** over `target_<DATE>/` among multi-GB journals.
5. **Step 1 is sequential**: the report pass (~1 h) and the journal load + GPAD
   export (~55 min + ~1-1.5 h) do not depend on each other but run one after the other.
6. **Nothing checks the server is set up** (clones, branches, Docker, DNS, disk).

## Goals

- Three commands for the operator, each with predictable inputs and outputs:
  1. `docker/run_pipeline.sh ../noctua-models/models` (= `run_sae.sh` then
     `run_gocamgen.sh`; each also runs on its own)
  2. `./commit_sae_models.sh` (branch + commit in the noctua-models clone)
  3. optional: `docker/run_roundtrip.sh` (QC)
- `docker/check_setup.sh` says what is wrong with the machine before a long run.
- All reports in `target_<DATE>/reports/`, with a `SUMMARY.txt`.
- A model that fails conversion never reaches noctua-models; the rest go on.

## Non-goals

- Archives of old models / GPADs / new models (decided by you: not in this pipeline).
- Pushing the branch or opening the PR: `commit_sae_models.sh` stops after the local
  commit and prints the push and PR commands (decided by you).
- A GPI. `--group_by_model` with the original model annotations needs none (taxon and
  title come from the original model).
- Speeding up minerva itself, or sharding the journal. Listed under "If it is too slow".
- Changing how models are selected, or what gocamgen emits for an annotation.

## Anti-goals

- A half-converted model (some annotation dropped) committed as if it were complete.
- Committing onto a noctua-models checkout other than the one the GPADs came from.
- Any change in what `docker/run_sae.sh` passes to Docker (its tests stay as they are).

## Approaches considered (GPAD -> TTL at scale)

- **A. Batch command in ontobio, ontologies loaded once, worker processes (chosen).**
  New `validate.py gpads2gocams`: one GPAD file per model in, one TTL per model out,
  a results TSV. The parent loads GO+RO and the ShEx/groups lookups once, then forks
  workers. Per-model failures are isolated.
- B. Concatenate all GPADs into one file and call the existing `gpad2gocams
  --group_by_model` once. Rejected: that command writes nothing if any line fails to
  parse (by design, for one model), so one bad line would block ~45,500 models; it
  also needs every original TTL parsed into one in-memory graph, and is single-process.
- C. Shell loop / GNU parallel over the existing command. Rejected: 34 s of start-up
  per model.

## Design

Decided by you: no archives; round-trip QC is an optional step; the last step is
branch + commit, shown at the end of the main run; failed models are listed and the
rest converted.

My calls (correct any of them):

### ontobio (branch gocamgen-annotation-editor-sae)

1. `ontobio/rdfgen/gocamgen/model_batch.py`: `convert_model_gpads(...)` and the
   per-model `convert_model_gpad(...)`.
   Per model `<id>.gpad`, statuses:
   - `converted`: TTL written to the target dir (written to a temp name, then renamed).
   - `incomplete`: translated, but gocamgen recorded errors (an extension it could
     not translate, ...). Written to `--incomplete_dir` if given, never to the target.
   - `failed`: a GPAD line the parser rejected, annotations whose `noctua-model-id`
     is not the file's model, no original TTL / no model-level annotations in it, a
     `GocamgenException`, or any other exception (type and message recorded).
   - `no_annotations`: header-only GPAD; nothing written.
   The shared in-memory store is replaced per model, so memory does not grow with
   the number of models.
2. `bin/validate.py gpads2gocams --gpad_dir --model_annotations_dir --target
   -o go.json -o ro.json [--incomplete_dir] [--report] [--jobs N] [--gpi_path]`.
   Exit 0 when the run completed, whatever the per-model statuses (the report and the
   printed counts carry them); exit 1 if nothing converted or an input is unusable.
   Workers are forked after the ontologies are loaded (`jobs` 1 = in-process).
   ShEx shapes and groups.yaml are fetched once in the parent, so a network problem
   is one clear error up front, not 45,000 model failures.
3. `AssocExtractor(..., quiet=True)` skips the progress bar (one per model otherwise).

### go-cam-evidence-unwinder (branch issue-30-sae-gpad-export)

4. `export_sae_gpads.sh`: steps 1 and 2 run concurrently (`SAE_PARALLEL=0` restores
   one after the other). The report pass goes to the background with its output in
   `target_<DATE>/non_std_pass.log`; a failure of either stops the run. Saves ~1 h.
   Ends by refreshing `reports/`.
5. `Makefile`: `$(TARGET_DIR)/ro_current.json` (RO as obographs JSON, what ontobio
   reads); `$(BLAZEGRAPH_SAE)` / `$(GPAD_ROUNDTRIP)` for the QC step.
6. `gocamgen_sae_models.sh` (runs in the container, or on a host with the Python env):
   reads the run's provenance for the models dir and commit; refuses if the export did
   not finish, or (unless `ALLOW_MODELS_MOVED=1`) if noctua-models moved since.
   Outputs in `target_<DATE>/`: `models_sae/<id>.ttl` (fresh each run),
   `models_sae_incomplete/`, `gocamgen_results_<DATE>.tsv`,
   `gocamgen_failures_<DATE>.tsv`, `gocamgen.log`, `gocamgen_provenance.txt`.
   Checks: every GPAD in `gpad_sae/` has a row; TTL count = `converted` count.
   `DATE` defaults to the newest finished run. `ONTOBIO_DIR` defaults to `../ontobio`.
   `JOBS` defaults to the CPU count, at most 8.
7. `docker/run_gocamgen.sh`, `docker/run_roundtrip.sh`: same image as `run_sae.sh`
   (it already has ontobio's dependencies; the ontobio checkout goes first on
   `PYTHONPATH`). Shared Docker arguments live in `docker/common.sh`. `run_sae.sh`
   is left as it is. `docker/run_pipeline.sh <models>` fixes `DATE` once and runs
   `run_sae.sh` then `run_gocamgen.sh`.
8. `commit_sae_models.sh` (host; needs only bash and git): requires the noctua-models
   checkout at the provenance commit with no uncommitted changes under `models/`;
   creates branch `sae-reingest-<DATE>`; overwrites `models/<id>.ttl` for every TTL in
   `models_sae/` (a TTL with no existing file is an error); commits; prints the push
   and `gh pr create` commands, with the PR text in `reports/pr_body.md`.
   `--dry-run` prints what it would do.
9. `roundtrip_sae_models.sh` (optional QC): load `models_sae/` into its own journal,
   export GPAD, and compare each model's annotation lines (headers dropped, sorted)
   with `gpad_sae/<id>.gpad`. Writes `gpad_roundtrip_diff_<DATE>.tsv` (per model:
   identical / different / missing, line counts) and `..._details.txt`.
   Differences are reported, not treated as errors.
10. `collect_sae_reports.sh`: copies the reports that exist into
    `target_<DATE>/reports/` and writes `SUMMARY.txt` (counts and what each file is).
    Called at the end of each step, so the folder is right after any of them.
11. `docker/check_setup.sh`: the three clones and their branches, Docker (daemon,
    version, DNS from a container), RAM, free disk, git identity for the commit step.
12. Docs: `docs/sae-pipeline.md` (the runbook: prerequisites, commands, outputs,
    timings, troubleshooting), linked from README; CLAUDE.md gets the new commands.

## Expected timing (Mac numbers; the server's are unknown)

| Step | Before | After |
|---|---|---|
| Report pass | ~1 h | runs alongside the next two |
| Journal load | ~55 min | ~55 min |
| GPAD export, 56k models | ~1-1.5 h (extrapolated from 13 models/s) | same |
| GPAD -> TTL, ~45.5k models | ~430 h | under 1 h with 8 workers (to be measured) |
| Total | not runnable | ~3-3.5 h |

### If it is too slow on the server

- Raise `JOBS` (each worker holds its own copy of the ontologies, ~1-2 GB).
- Leave Reactome / SynGO / YeastPathways out of the journal: 10% of the files, 19%
  of the bytes, and they can never be selected. Not done here because it changes
  what `gpad_export_full` means.
- Split the journal load and export over several minerva processes.

## Verification

- ontobio: pytest for the batch function and the CLI command (statuses, isolation of
  a failing model, jobs > 1, results file).
- unwinder: pytest for the new scripts with fake `docker` / `make` / `python`, and
  for `commit_sae_models.sh` against temporary git repos.
- On the Mac, end to end in Docker on a small models folder: `run_pipeline.sh`,
  `commit_sae_models.sh` against a temporary clone, `run_roundtrip.sh`; plus a timing
  run of `gpads2gocams` on a few hundred real models to check the per-model rate.
- The full-corpus run on the server is yours.
