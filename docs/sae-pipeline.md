# Re-ingesting the standard-annotation (SAE) models: how to run it

This is the runbook for [issue #30](https://github.com/geneontology/go-cam-evidence-unwinder/issues/30).
It regenerates the standard-annotation GO-CAM models of noctua-models from their own
GPAD, so they can be opened in the annotation editor (SAE):

1. **Reports and GPAD export** (this repo, in Docker): analyse every model, export one
   GPAD 2.0 file per model with minerva, and select the models to re-ingest.
2. **GPAD → TTL** (ontobio's gocamgen, in the same Docker image): rebuild each selected
   model from its GPAD, keeping its ID, title, state and other model-level annotations,
   tagging it `annotation-editor-sae true`, and adding a dated model comment that says
   it went through this process.
3. **Branch + commit** (on the host, with your git identity): put the rebuilt models on
   a new branch of noctua-models. You then push it and open the pull request.

You need a Linux machine with Docker and git (written for Ubuntu 24.04, ~64 GB RAM).
Nothing else is installed on the host: Python, Java and minerva are in the image.

## 1. Get the three checkouts, side by side

```bash
mkdir sae && cd sae
git clone -b issue-30-sae-gpad-export https://github.com/geneontology/go-cam-evidence-unwinder.git
git clone -b gocamgen-annotation-editor-sae https://github.com/biolink/ontobio.git
git clone --depth 1 https://github.com/geneontology/noctua-models.git      # master
```

They must sit next to each other under these names (or set `ONTOBIO_DIR`, and pass
the models path, yourself). `--depth 1` is enough for noctua-models and much faster;
to refresh an existing clone, `git -C noctua-models pull` on `master`.

## 2. Check the machine

```bash
cd go-cam-evidence-unwinder
docker/check_setup.sh
```

It prints `OK`, `WARN` or `FAIL` per check (the checkouts and their branches, Docker,
container networking, RAM, disk, your git identity) and changes nothing. Fix every
`FAIL`. If it says containers cannot resolve host names, run
`export DOCKER_NETWORK=host` in this shell and check again; keep that setting for the
commands below.

## 3. Run steps 1 and 2

```bash
nohup docker/run_pipeline.sh ../noctua-models/models > pipeline.log 2>&1 &
tail -f pipeline.log          # Ctrl-C stops the tail, not the run
```

The first run also builds the Docker image (10–20 minutes) and, if
`target/blazegraph-lego.jnl` is missing, minerva's ontology journal (slow; copying that
file from another machine into `target/` skips it).

Everything is written to `target_<DATE>/` in this checkout, where `<DATE>` is the day
the run started (`YYYYMMDD`). The run is finished when the log ends with
`### SAE pipeline, DATE=...: finished in ...`, preceded by the commands for step 3.

- To see whether a run is going: `docker ps --filter label=gocam-unwinder-sae`.
- To stop it: `docker stop $(docker ps -q --filter label=gocam-unwinder-sae)`. Stop the
  container this way. Killing `run_pipeline.sh` or the `docker` command on the server
  (`kill`, `pkill`) leaves the container running.
- If the log ends with `... Killed  "$DOCKER_DIR/run_sae.sh" "$1"`, the pipeline did not
  fail: something on the server killed the `docker` command that was following the
  container (a `kill -9`, the kernel's out-of-memory killer, a clean-up of your login
  session). The container may still be running; check with the `docker ps` command
  above. If it is, follow it with `docker logs -f <container id>` and, when it has
  finished, run step 2 yourself: `DATE=<that run's date> docker/run_gocamgen.sh`.
- If it stops with an error, the last lines of `pipeline.log` say what and where.
  After fixing the cause, run the same command again **with the same date**
  (`DATE=20261216 nohup docker/run_pipeline.sh ...`): the finished parts of step 1 (the
  report pass, the journal, the GPAD export) are skipped. Step 2 always converts all
  models again (about an hour).
- The two steps can also be run one at a time: `docker/run_sae.sh ../noctua-models/models`,
  then `docker/run_gocamgen.sh` (it picks up the most recent finished export, or `DATE=`).
- After step 2 the run also checks the new models with noctua-models' own QC queries
  (`docker/run_qc.sh`, a few minutes; see "QC queries" below).

## 4. Read the reports

```bash
less target_<DATE>/reports/SUMMARY.txt
```

`reports/` holds a copy of every report of the run; `SUMMARY.txt` has the counts for
each step and one line on what each file is. The ones to look at:

| File | What it tells you |
|---|---|
| `SUMMARY.txt` | Counts per step: models selected, GPADs exported, converted / not converted |
| `FILTERS.txt` | Every filter of the run in order, with how many models each one stopped (see below) |
| `report_pass_skipped_<DATE>.tsv` | Model files step 1 did not analyse, so they were never candidates, with the reason |
| `sae_models_<DATE>.tsv`, `sae_excluded_<DATE>.tsv` | Which models were selected for re-ingest, which were not, and why |
| `gocamgen_results_<DATE>.tsv` | One row per selected model: `converted`, `incomplete`, `failed` or `no_annotations` |
| `gocamgen_failures_<DATE>.tsv` | The rows that are not `converted`, with the reason |
| `gocamgen.log` | Everything gocamgen printed, including per-annotation warnings |
| `models_sae_qc_<DATE>.tsv`, `models_sae_qc_rows_<DATE>.tsv` | Which regenerated models have result rows from noctua-models' QC queries, and the rows |

### QC queries: will noctua-models open issues for these models?

noctua-models keeps SPARQL checks in its `sparql/` folder (individuals with no edge,
edges reified more than once). When models are pushed to its `master`, a workflow
(`check-models`) runs them over every changed model and opens a GitHub issue for each
model that has result rows its previous version did not have. A regenerated model has
new individual IRIs, so every result row it has counts as new.

`docker/run_qc.sh` runs the same queries, from the noctua-models checkout of the run,
over every `converted` model. `docker/run_pipeline.sh` does this after step 2; for a run
that finished before this step existed, or after running step 2 again:

```bash
DATE=<DATE> docker/run_qc.sh
```

`SUMMARY.txt` then shows how many models are `clean` (no result rows), have `rows`, or
could not be checked (`error`), and how many have rows per query. `rows` and `error`
models are listed with the details in `models_sae_qc_rows_<DATE>.tsv`. Result rows do
not stop the run or the commit step: they tell you, before the pull request, how many
issues to expect, so you can fix the cause or warn the people who would be assigned.

That workflow starts one Java process per model, query and version, so for a commit of
tens of thousands of models it may run for a very long time or hit GitHub's limits. Tell
the noctua-models maintainers before such a commit lands on `master`.

### Which models were filtered out, and where

A model file can drop out at four places. `FILTERS.txt` lists them in order with the
counts (and the settings that applied), and each step prints it at its end, so it is
also in `pipeline.log`:

1. **Report pass** (step 1). Files whose name starts with `SYNGO`, `R-HSA` or
   `YeastPathways` (`SKIP_PREFIXES` in the Makefile), files in `SKIP_LIST`, and models
   with modelstate `delete` are not analysed. They have no row in the stats report →
   `report_pass_skipped_<DATE>.tsv`.
2. **SAE selection** (step 1). From the stats report, by the groups on the model:
   - `SAE_GROUPS` (default `MGI`, `SGD`, `WB`, `Xenbase`, `ZFIN`): the groups whose
     models are re-ingested. A model needs at least one of them.
   - `ALLOWED_EXTRA_GROUPS` (default `GO Central`): may be on a model next to an SAE
     group. A model with only these is not selected.
   - Any other group on a model (FlyBase, UniProt, ...) excludes it.
   - The model must also have 0 `MF-causal->MF Edges`, unless all its SAE groups are in
     `MF_CAUSAL_EXEMPT_GROUPS` (default `ZFIN`).

   Models that are not selected → `sae_excluded_<DATE>.tsv`. `FILTERS.txt` shows the
   three lists as the run used them, and counts the excluded models per group that is
   not allowed and the selected ones per group.
3. **GPAD export** (step 1). Selected models minerva exported no GPAD for →
   `sae_gpad_missing_<DATE>.txt`.
4. **GPAD → TTL** (step 2). Models that are not `converted` →
   `gocamgen_failures_<DATE>.tsv`.

To see what happened to one model: `grep -r <model-id> target_<DATE>/reports/`.

Only `converted` models are replaced in noctua-models. A model that is `incomplete`
(some annotations could not be translated), `failed` (for example a GPAD line that
ontobio rejects: an unknown evidence code, a with/from it cannot parse) or
`no_annotations` keeps its original TTL, so nothing is lost; those models are simply
not re-ingested by this run. The partial output of `incomplete` models is kept in
`target_<DATE>/models_sae_incomplete/` for inspection only.

An obsolete GO term does not stop a model: the term is put back in the new model as
it was in the original, also when GO names a replacement for it. Such a model is
`converted`, and its `Detail` in `gocamgen_results_<DATE>.tsv` names the terms
(`Obsolete term(s) kept: GO:...`). To list them:

```bash
grep 'Obsolete term(s) kept' target_<DATE>/gocamgen_results_<DATE>.tsv
```

## 5. Commit to a new noctua-models branch (step 3)

On the host, as yourself (not in Docker, not with sudo):

```bash
./commit_sae_models.sh --dry-run     # shows the checks and the commit message; changes nothing
./commit_sae_models.sh
```

It creates the branch `sae-reingest-<DATE>` in `../noctua-models`, copies the converted
models over the originals and commits them. It does **not** push. It refuses, and
changes nothing, if noctua-models has moved since the export, has uncommitted changes
under `models/`, or the branch already exists. When it is done it prints the two
commands left to you:

```bash
git -C ../noctua-models push -u origin sae-reingest-<DATE>
(cd ../noctua-models && gh pr create --base master --head sae-reingest-<DATE> \
    --title "..." --body-file .../target_<DATE>/reports/pr_body.md)
```

Without `gh`, push and open the URL git prints, then paste `reports/pr_body.md` as the
description. To undo the commit step before pushing:
`git -C ../noctua-models checkout master && git -C ../noctua-models branch -D sae-reingest-<DATE>`,
then delete the `committed_*` lines at the end of `target_<DATE>/gocamgen_provenance.txt`.

If you run step 1 again for a date (for example with other selection settings), run
step 2 again as well: the commit step and the round-trip check refuse to use models
converted from an earlier export.

## Optional: round-trip check

```bash
nohup docker/run_roundtrip.sh > roundtrip.log 2>&1 &
```

Loads the regenerated models into a second journal, exports GPAD from them and compares
each with the GPAD it was built from. Results: `gpad_roundtrip_diff_<DATE>.tsv` (one
row per model: `identical`, `different` or `missing_roundtrip`) and
`gpad_roundtrip_diff_details_<DATE>.txt` (the differing lines), both also in
`reports/`. TTL → GPAD → TTL is expected to lose some detail, so differences are
reported, not treated as errors: the commit step commits every converted model, and
this report is the record of which ones differ. It is separate from the
main run because it adds a second journal load and GPAD export; run it before or after
the commit step.

## How long it takes

Measured on a 10-core laptop (Docker Desktop), not yet on the server:

| Part | Time for all of noctua-models (~56,000 models, ~45,500 selected) |
|---|---|
| Report pass (`make non_std`) | about 1 h, runs at the same time as the next two rows |
| Load all models into a journal | about 55 min |
| GPAD export | 1–1.5 h |
| GPAD → TTL, 4–8 workers | 1–1.5 h (8–11 models per second) |
| Commit step | minutes |
| **Steps 1 + 2** | **about 3–4 h** |

If it is too slow on the server, in order of effect:

- `JOBS=<n>` sets the number of GPAD → TTL workers (default: the CPU count, at most 8;
  each needs about 300 MB). More workers help up to the number of real cores.
- `MINERVA_CLI_MEMORY=24G` gives minerva a larger heap (default 12G) for the journal
  load and the GPAD export.
- Put the checkout on a local SSD: the journal load is disk-bound.
- The Reactome, SynGO and YeastPathways models (10 % of the files, 19 % of the bytes)
  are never selected but are still loaded into the journal. Excluding them from the
  journal load would shorten it; that is not implemented.

## Settings

Set them in front of the command, e.g. `DATE=20261216 JOBS=12 docker/run_pipeline.sh ...`.

| Setting | Default | Meaning |
|---|---|---|
| `DATE` | today | Names the run folder `target_<DATE>/`. Later steps default to the most recent finished run |
| `MINERVA_CLI_MEMORY` | `12G` | Java heap for minerva. Must fit in RAM next to the report pass |
| `SAE_PARALLEL` | `1` | `0` runs the report pass before, not during, the journal load (for machines short on RAM) |
| `JOBS` | CPUs, max 8 | Worker processes of GPAD → TTL and of the QC queries |
| `QC_QUERIES_DIR` | `sparql/` of the noctua-models checkout | Folder of `*.rq` queries for `docker/run_qc.sh` |
| `MODEL_COMMENT_DATE` | today | Date in the comment step 2 adds to every regenerated model: `Model derived from GPAD output as part of standard annotation/GO-CAM splitting. <date>.` Format `2026-12-21` |
| `MODEL_COMMENT` | the text above | Replaces the whole comment. Set it empty (`MODEL_COMMENT=`) to add none |
| `DOCKER_NETWORK` | Docker's default | `host` if containers cannot reach the internet |
| `ONTOBIO_DIR` | `../ontobio` | The ontobio checkout |
| `ALLOW_MODELS_MOVED` | unset | `1` lets steps 2 and 3 go on although noctua-models is no longer at the exported commit |
| `BRANCH` | `sae-reingest-<DATE>` | Branch the commit step creates |

| `REFERENCE_ONLY_EVIDENCE` | `1` | The reports of step 1 call an annotation's evidence consistent when its edges share the reference (e.g. the PMID). `0` also compares the evidence code, contributor and other metadata, so more annotations count as non-standard. Does not change which models are selected |
| `SAE_GROUPS` | `MGI,SGD,WB,Xenbase,ZFIN` | Groups whose models are re-ingested (comma-separated labels from `groups.yaml`) |
| `ALLOWED_EXTRA_GROUPS` | `GO Central` | Groups allowed on a model next to an SAE group |
| `MF_CAUSAL_EXEMPT_GROUPS` | `ZFIN` | SAE groups whose models are selected whatever their `MF-causal->MF Edges` count |

The other selection settings (`SKIP_LIST`, ...) are described at the top of
`export_sae_gpads.sh`.

## What is in `target_<DATE>/`

| Path | Written by | Content |
|---|---|---|
| `gpad_export_full/<id>.gpad` | step 1 | GPAD 2.0 of every model |
| `gpad_sae/<id>.gpad` | step 1 | GPADs of the selected models: the input of step 2 |
| `sae_gpad_export_provenance.txt` | step 1 | Commits of noctua-models, minerva and this repo; settings |
| `go_current.json`, `ro_current.json`, `ro_current.owl`, `groups.yaml` | step 1 | The ontologies and metadata the run used (downloaded once per run folder) |
| `models_sae/<id>.ttl` | step 2 | The regenerated models: the input of step 3 |
| `models_sae_incomplete/<id>.ttl` | step 2 | Partly translated models, for inspection only |
| `gocamgen_provenance.txt` | steps 2, 3 | ontobio commit, counts; after step 3 the branch and commit |
| `models_sae_qc_<DATE>.tsv`, `models_sae_qc_rows_<DATE>.tsv` | QC queries | Result rows of noctua-models' QC queries per regenerated model |
| `reports/` | every step | Copies of all reports, `SUMMARY.txt`, `FILTERS.txt`, and after step 3 `pr_body.md` |
| `blazegraph-full.jnl`, `blazegraph-sae.jnl` | step 1, round trip | Journals (several GB; safe to delete after the run) |

A run needs about 10 GB of disk. `make clean-all` deletes every `target_*/` folder.

## When something goes wrong

| Message | What to do |
|---|---|
| `Could not resolve host` during the build or a run | `export DOCKER_NETWORK=host`, run again |
| `permission denied` talking to Docker | `sudo usermod -aG docker $USER`, log out and in; or run the `docker/` scripts with `sudo` (outputs stay owned by you) |
| `the GPAD export for DATE=... did not finish` | Step 1 failed or is still running: check `pipeline.log`, run it again with that `DATE` |
| `noctua-models is at ..., but the GPADs were exported from ...` (or `... regenerated from ...`) | The checkout moved after the export. Check the exported commit out again, or re-run the pipeline; `ALLOW_MODELS_MOVED=1` only if you know the models did not change |
| `has uncommitted or untracked changes` (commit step) | Clean up `noctua-models/models` (`git status`), then run it again |
| `has staged changes` (commit step) | Something is staged in noctua-models (`git status`): commit it or `git restore --staged .`, then run it again |
| `the GPAD export ... was run again ... after the GPAD -> TTL step` | Run `docker/run_gocamgen.sh` again for that `DATE` |
| `branch ... already exists` (commit step) | `git -C ../noctua-models branch -D <branch>`, or `BRANCH=another-name` |
| `Could not load the GO-CAM ShEx shapes ...` (step 2) | The container needs `raw.githubusercontent.com` once at the start of step 2: fix the network (`DOCKER_NETWORK=host`) and run `docker/run_gocamgen.sh` |
| Java `OutOfMemoryError` | Raise `MINERVA_CLI_MEMORY`; with little RAM also `SAE_PARALLEL=0` |
| Many `failed` models | Look at the reasons in `gocamgen_failures_<DATE>.tsv`; these are GPAD lines ontobio rejects, and are fixed in ontobio or in the model, not here |

## Without Docker

The same steps run directly on a machine that has Python 3.10 with this repo's and
ontobio's requirements, Java 17, `make`, and a minerva `dev` checkout with a built
minerva-cli: `./export_sae_gpads.sh <models>`, `./gocamgen_sae_models.sh`,
`./qc_sae_models.sh`, `./commit_sae_models.sh`, and optionally `./roundtrip_sae_models.sh`. Each script's
header documents its settings.
