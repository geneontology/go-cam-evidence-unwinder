# go-cam-evidence-unwinder
Find standard annotations with edges connected to multiple evidence nodes. The code will then duplicate ("unwind") the standard annotation for each evidence so that all edges have only have one evidence.

## Project Google drive
[Evidence unwinding project](https://drive.google.com/drive/u/0/folders/1ORulffGbEQANu8-jViGJaFn-mPMpQRfs)

## Usage

### Analyzing Models

The tool can analyze individual GO-CAM models or entire folders of models, producing a tab-separated report of statistics:

```bash
# Analyze a single model
python src/gocam_unwinder/gocam_ttl.py \
  -m path/to/model.ttl \
  -o path/to/go.json

# Analyze a folder of models
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o path/to/go.json
```

#### Model List Report

When analyzing models, the tool outputs a tab-separated report with the following columns:

- **Model ID**: The GO-CAM model identifier (e.g., `gomodel:12345678`)
- **Title**: The model's title (`dc:title`) on one line: tabs and line breaks become spaces, and a model with several titles reports one of them. `--title-changes-report PATH` lists every model whose title was changed that way, with the original title(s).
- **Standard Annotations**: Count of standard annotations found (annotation units with edges that share evidence nodes)
- **Non-Standard Annotations**: Count of non-standard annotations (e.g., Reactome pathway models with multiple `part_of` edges from molecular functions)
- **Multi-Evidence Annotations**: Count of standard annotations that have at least one edge connected to multiple evidence nodes
- **Mixed Annotation Type**: "Yes" if the model contains both standard and non-standard annotations, "No" otherwise

Example output:
```
Model ID                Title                                   Standard Annotations    Non-Standard Annotations    Multi-Evidence Annotations    Mixed Annotation Type
gomodel:SGD_S000004491  Yeast gene model                       3                       0                           1                             No
gomodel:R-HSA-9937080   Reactome pathway                       0                       1                           0                             No
gomodel:MGI_MGI_1335098 Mouse model with occurs_in extensions  34                      0                           10                            No
```

This report helps identify which models contain standard annotations that can be unwound (split by evidence) and which models contain non-standard structural patterns.

### Splitting Evidence (Unwinding)

To duplicate annotations so each edge has only one evidence node:

```bash
python src/gocam_unwinder/gocam_ttl.py \
  -m path/to/model.ttl \
  -o path/to/go.json \
  --split-evidence \
  --output-dir output/
```

The `--split-evidence` flag triggers the unwinding process:
- For each edge with multiple evidence nodes, the first evidence keeps the original blank node
- Additional evidence nodes get new blank nodes with suffixes (`-2`, `-3`, etc.)
- New individual URIs are created with matching suffixes
- Metadata (types, contributors, dates) is cloned to maintain provenance

### Separating Statistics and Split Messages

By default, statistics are written to stdout. To write statistics to a separate file and keep split evidence messages on stdout:

```bash
python src/gocam_unwinder/gocam_ttl.py \
  -d path/to/models/folder \
  -o path/to/go.json \
  --split-evidence \
  --output-dir output/ \
  --report-file statistics.tsv
```

This is useful when processing many models, as it prevents the statistics report from being mixed with the "Split evidence" progress messages.

### Re-ingesting the standard-annotation (SAE) models (issue #30)

The whole procedure, from three `git clone`s to a noctua-models branch ready to push,
is in **[docs/sae-pipeline.md](docs/sae-pipeline.md)**. In short, with this repo,
ontobio (`gocamgen-annotation-editor-sae`) and noctua-models (`master`) cloned side by side:

```bash
docker/check_setup.sh                                  # is this machine ready?
docker/run_pipeline.sh ../noctua-models/models         # reports + GPAD export, GPAD -> TTL, then noctua-models' QC queries
docker/run_qc.sh                                       # the QC queries alone (noctua-models sparql/*.rq over the new models)
less target_YYYYMMDD/reports/SUMMARY.txt               # all reports are in reports/
./commit_sae_models.sh --dry-run && ./commit_sae_models.sh   # new branch + commit; prints the push / PR commands
docker/run_roundtrip.sh                                # optional check: new TTL -> GPAD vs original GPAD
```

The section below describes the first half of `run_pipeline.sh` (`docker/run_sae.sh`) in detail.

### Running the SAE GPAD export in Docker

`export_sae_gpads.sh` (issue #30) needs Python 3.10, Java and a minerva-cli built from minerva's `dev` branch. On a machine that only has Docker, use the image in `docker/`:

```bash
# Build the image: Python 3.10, Java 17, make/git/wget, and minerva-cli built from
# minerva's dev branch (MINERVA_REF=<branch> to build another branch). Re-run it to
# pick up new minerva commits; the minerva build is reused until the branch moves.
docker/build_image.sh

# Run the export (builds the image first if it is missing). Outputs go to
# target_YYYYMMDD/ in this checkout, as with ./export_sae_gpads.sh.
docker/run_sae.sh /path/to/noctua-models/models

# The script's settings pass through, e.g.
DATE=20261215 MINERVA_CLI_MEMORY=16G docker/run_sae.sh /path/to/noctua-models/models
```

- Needs Docker 17.05 or newer (multi-stage builds); check with `docker version`.
- If containers can't reach the internet through Docker's default network (the build fails with `Could not resolve host: github.com`, or `docker run --rm python:3.10-slim-bookworm getent hosts github.com` prints nothing while the host resolves it), set `DOCKER_NETWORK=host` (e.g. `export DOCKER_NETWORK=host`): both scripts then build and run on the host's network. The run needs the network to download the ontologies and `groups.yaml` when they are missing from `target/`, and for some term-label lookups.
- The container runs as your user (under `sudo`, as the user who ran sudo), so output files are owned by you. This checkout is mounted read-write and the noctua-models checkout read-only, each at its own path.
- Forwarded settings: `DATE` (defaults to today on the host; the container's clock is UTC), `SAE_GROUPS`, `ALLOWED_EXTRA_GROUPS`, `MF_CAUSAL_EXEMPT_GROUPS`, `MINERVA_CLI_MEMORY`, `REFERENCE_ONLY_EVIDENCE` (on by default; `0` switches it off), `SKIP_LIST`, `ALLOW_STALE_MINERVA`, `SAE_PARALLEL`. `REBUILD_MINERVA` is not supported; re-run `docker/build_image.sh` instead. The lego journal is always `target/blazegraph-lego.jnl`.
- Ctrl-C (or `docker stop`) stops the whole pipeline. For long runs over ssh, `nohup docker/run_sae.sh /path/to/models > run.log 2>&1 &` keeps running if the session drops; stop it with `docker stop` (find it with `docker ps --filter label=gocam-unwinder-sae`). Killing the script or the `docker` command on the host leaves the container running.
- `MINERVA_CLI_MEMORY` (default 12G) is minerva's Java heap and must fit in the machine's RAM.
- The first run downloads the ontologies into `target/` and builds `target/blazegraph-lego.jnl` (slow, needs network). Copying an existing journal into `target/` skips that.
- A same-day re-run skips the report pass (`make non_std`) when its reports are up to date.
- `target_YYYYMMDD/sae_model_titles.tsv` is a Model ID → Title lookup for the selected models (IDs as in the `<id>.gpad` file names). `sae_model_title_changes.tsv` lists those whose title differs from the model's (line breaks or tabs made spaces, or other titles dropped), with the originals; `title_changes.tsv` does the same for every model in the stats report.
