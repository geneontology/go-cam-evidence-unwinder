# Dockerized SAE GPAD export (issue #30) — design

## Intent

Run `export_sae_gpads.sh` on a Linux server that has only Python 3.6 but has Docker.
The container supplies Python 3.10, Java, make/git/wget and a minerva-cli built from
minerva's `dev` branch, so nothing needs installing on the server beyond Docker.

## Scope

- **Goals:** everything `export_sae_gpads.sh` runs: `make non_std` (incl.
  `REFERENCE_ONLY_EVIDENCE=1`), `make gpad_export_full` (minerva journal + GPAD 2.0
  export), and the selection/copy step. One command to build the image, one to run it.
- **Non-goals:** `models_split`, `fix_nested_anatomy`, the dev/prod `pipeline` GPAD diff,
  `push-reports` (tsv2sheet), running pytest in the container, pushing to a registry.
- **Also in scope (added 2026-12-15):** `make non_std` becomes a standalone report-only
  pass again; it must never build `models_split` (see "Makefile: `non_std`" below).
- **Anti-goals:** root-owned files left in the checkout; server results drifting from
  Mac results because Python packages floated to new versions; any change in what
  `export_sae_gpads.sh` does when run outside Docker, or to Makefile targets other
  than `non_std`.

## Constraints

- Server: Linux, probably x86_64 (the Mac is arm64), so the image is built on the server.
  Its Docker version is unknown, so the Dockerfile must not need BuildKit-only syntax
  (`RUN --mount`, heredocs).
- `MINERVA_CLI_MEMORY` defaults to 12G, so the server needs about 14 GB of free RAM.
- Network access from the container: ontology/groups downloads (wget), OLS label lookups,
  and, on the first run, minerva building `target/blazegraph-lego.jnl` from go-lego.owl
  (slow; copying the Mac's 1 GB journal into `target/` on the server skips it).
- Python 3.10 reached end of life in Oct 2026. It is kept because it is what the Mac
  results come from; moving to 3.12 is a separate change.

## Approaches considered

- **A. Image holds the tools; the repo checkout is mounted (chosen).** No rebuild for
  code changes; outputs and `target/` caches stay in the checkout; the script runs as is.
- B. Self-contained image with the code copied in. Rejected: rebuild per code change,
  and the script/Makefile assume outputs and caches live under the repo root.
- C. Build minerva at every container start. Rejected: minutes of Maven per run, a
  persisted Maven cache, a bigger image.

## Design

Decided by you: approach A; minerva-cli is built inside Docker (at image build time).

My calls (correct any of them):

1. **Files** (all new): `docker/Dockerfile`, `docker/build_image.sh`, `docker/run_sae.sh`,
   `docker/constraints.txt`, and a root `.dockerignore` that allow-lists only
   `requirements.txt` and `docker/`, so the build does not upload the multi-GB `target_*`
   folders. README and CLAUDE.md get a short "Running in Docker" section.
2. **Dockerfile, two stages.**
   - Build stage `maven:3.9-eclipse-temurin-11` (Java 11, as in minerva's CI): clone
     `https://github.com/geneontology/minerva.git --branch dev`, reset to the commit given
     by build arg `MINERVA_COMMIT`, run its `build-cli.sh`.
   - Runtime stage `python:3.10-slim-bookworm` plus `openjdk-17-jre-headless`, make, git,
     wget. The minerva checkout, including `.git` and `minerva-cli/bin/minerva-cli.jar`
     but not module `target/` folders or the Maven cache, is copied to `/opt/minerva`.
     Then the script's minerva checks pass unchanged: the branch is `dev` and the jar is
     newer than HEAD.
   - `pip install -r requirements.txt -c constraints.txt`.
   - `git config --system --add safe.directory '*'`, so git commands still work in the
     root-owned minerva checkout and in the mounted repos when the container runs as
     your user ID. Without it the script dies on its minerva check.
   - Image tag `gocam-unwinder-sae`, labelled with the minerva commit.
3. **Version pins:** `docker/constraints.txt` is the Mac env's `pip freeze` (minus the
   editable self-install), used as pip constraints, so rdflib 7.1.3, ontobio 2.9.12 and
   their dependencies match the versions that produced the current results.
4. **`docker/build_image.sh`** resolves minerva `dev` to a SHA with `git ls-remote` and
   passes it as `MINERVA_COMMIT`. Docker's cache reuses the minerva build until `dev`
   moves, and rebuilds it when it does. Optional `MINERVA_REF` picks another branch.
5. **`docker/run_sae.sh /path/to/models`** builds the image if it is missing, then runs
   `./export_sae_gpads.sh <models>` in the container:
   - `--user $(id -u):$(id -g)`, `HOME=/tmp`, `--init` (Ctrl-C reaches the script),
     `-t` only when attached to a terminal, so it also works under `nohup`.
   - The repo is mounted read-write at its own absolute path and used as the working
     directory. The models' git top-level (or the models dir, if not in git) is mounted
     read-only at its own absolute path. The provenance file therefore records real host
     paths and the noctua-models commit, and the "same inputs" resume check behaves as on
     the host.
   - `PYTHONPATH=<repo>/src` (needed for `from gocam_unwinder import remainders_report`),
     `MINERVA_CLI_DIR=/opt/minerva/minerva-cli`.
   - Forwards, only when set (the script tells unset from empty), `DATE`, `SAE_GROUPS`,
     `ALLOWED_EXTRA_GROUPS`, `MF_CAUSAL_EXEMPT_GROUPS`, `MINERVA_CLI_MEMORY`,
     `REFERENCE_ONLY_EVIDENCE`, `SKIP_LIST` (mounted read-only if outside the repo),
     `LEGO_JOURNAL`, `ALLOW_STALE_MINERVA`. `REBUILD_MINERVA` is refused with a pointer
     to `build_image.sh` (no Maven in the runtime image).

## Makefile: `non_std`

Since 996197b, `make non_std` without `REFERENCE_ONLY_EVIDENCE` is an alias for
`models_split`, so step 1 of `export_sae_gpads.sh` splits evidence and writes split models
(on 2026-12-14 it took about an hour and wrote 235 models). `non_std` was meant to be a
shortcut to the reports without the split/journal/GPAD pipeline.

Decided by you:
- `non_std` never builds `models_split`. `REFERENCE_ONLY_EVIDENCE` only adds
  `--reference-only-evidence` to the one `gocam_ttl.py` call; it no longer picks between
  two recipes.
- `non_std` is skipped when its reports are up to date, as the original `non_std` was.
  A same-day re-run of `export_sae_gpads.sh` therefore doesn't repeat the report pass.

My calls:
- The file target is `$(NON_STD_REPORT)`. `gocam_ttl.py` writes the remainders report
  only after a complete pass, so a pass that fails or is interrupted leaves it missing
  or out of date, and make reruns it.
- It depends on the three ontology/groups inputs and a marker,
  `$(TARGET_DIR)/.non_std_mode`. The marker is rewritten only when its content changes;
  the content is `reference_only_evidence` (normalized to 1/0), `models_dir` and `skip_list`.
  Switching any of those reruns the pass.
- Recipe: the same `gocam_ttl.py` arguments as today's reference-only recipe, plus
  `$(if $(REFERENCE_ONLY_EVIDENCE),--reference-only-evidence,)`. No `--split-evidence`,
  `--output-dir` or `--date-change-report`. It writes stats, criteria-failure and
  remainders reports, and tees the log to `$(NON_STD_LOG)`.
- Add `PYTHON ?= python3` and use `$(PYTHON)` in every recipe, so tests can use a fake
  interpreter. The default behavior is unchanged.
- Known limit (documented): `models_split` and `fix_nested_anatomy` also write these
  report file names. If one of them runs after `non_std REFERENCE_ONLY_EVIDENCE=1` on the
  same day, a later `non_std REFERENCE_ONLY_EVIDENCE=1` sees the reports as up to date.
- CLAUDE.md and the Makefile comments stop describing `non_std` as an alias.

## Verification

- On the Mac: build the image, then run `run_sae.sh` against a small models folder (a
  git repo of a few test models) with a throwaway `DATE`. Check Python 3.10 and Java in
  the container, that the provenance file records host paths and both commits, GPAD
  headers are `!gpad-version: 2.0`, outputs are owned by your user, no `models_split/`
  was created, and a same-day re-run skips the report pass. Remove the throwaway
  `target_<DATE>/` afterwards.
- The full-corpus run on the server is yours.

## Left to the builder

The exact apt package list, layer ordering, how the minerva `target/` folders are left
out of the copy, and the wording of the docs.
