# Dockerized SAE GPAD Export Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Run `export_sae_gpads.sh` inside Docker (Python 3.10 + Java + minerva-cli built from minerva `dev`) on a server whose only Python is 3.6, with `make non_std` restored to a report-only pass that never builds `models_split`.

**Architecture:** `make non_std` becomes a file target on the remainders report, rerun only when its inputs or mode change. The image holds only tools (Python deps, Java, make/git/wget, a built minerva checkout at `/opt/minerva`). `docker/run_sae.sh` mounts this repo and the models' git checkout at their own host paths and runs the unchanged `export_sae_gpads.sh` as the invoking user. `docker/build_image.sh` builds the image, rebuilding minerva only when its branch has moved.

**Tech Stack:** Docker (classic builder compatible), bash, pytest (subprocess tests with fake `docker`/`git` executables).

**Affected Areas:** `Makefile` (`non_std` and a `PYTHON` variable only), new `docker/` folder, root `.dockerignore`, new `tests/test_makefile_non_std.py` and `tests/test_docker_scripts.py`, README.md, CLAUDE.md. Nothing in `src/` or `export_sae_gpads.sh` changes.

**Spec:** `.specs/2026-12-15-sae-docker-design.md`

## Global Constraints

- Runtime base `python:3.10-slim-bookworm` + `openjdk-17-jre-headless`, `make`, `git`, `wget`, `ca-certificates`.
- minerva build stage `maven:3.9-eclipse-temurin-11`; source `https://github.com/geneontology/minerva.git`, default ref `dev`; built with its own `./build-cli.sh`.
- minerva checkout (with `.git`) at `/opt/minerva`; jar at `/opt/minerva/minerva-cli/bin/minerva-cli.jar`; no Maven and no module `target/` folders in the runtime image.
- No BuildKit-only Dockerfile syntax (`RUN --mount`, heredocs, `COPY --link`).
- Image tag `gocam-unwinder-sae`; labels `org.geneontology.minerva.ref` and `org.geneontology.minerva.commit`.
- `git config --system --add safe.directory '*'` in the image.
- Python deps: `pip install --no-cache-dir -r requirements.txt -c docker/constraints.txt`; constraints = the Mac env's `pip freeze --exclude-editable` (rdflib 7.1.3, ontobio 2.9.12).
- Container runs as `--user $(id -u):$(id -g)` with `HOME=/tmp`, `--init`, `--rm`; `-t` only when stdin and stdout are terminals.
- `export_sae_gpads.sh` is not modified. In the Makefile only `non_std` (and its comments) changes, plus `PYTHON ?= python3` used by every recipe that runs `python3`.
- `make non_std` never builds `$(MODELS_SPLIT)`, never passes `--split-evidence`, `--output-dir` or `--date-change-report`; `REFERENCE_ONLY_EVIDENCE` only adds `--reference-only-evidence`.
- Do not `git commit` or `git add` (user rule). Leave all changes unstaged.

## Review Focus

- Models dir inside this repo (e.g. `resources/test`): mounting the same path twice makes `docker run` fail with a duplicate mount point; expect a single repo mount. Test: `test_run_sae_models_inside_repo_single_mount` (Task 3).
- An absolute `SKIP_LIST` that does not exist: `docker -v` would silently create a directory on the host; expect an error before any `docker run`. Test: `test_run_sae_rejects_missing_skip_list` (Task 3).
- Models dir given as a relative path or through a symlink (`/var` → `/private/var` on macOS): the mount and the script argument must both be the `pwd -P` path, as the script itself resolves it. Test: `test_run_sae_docker_run_args` passes a relative path (Task 3).
- Host shell exporting `MINERVA_CLI_DIR` / `MINERVA_BRANCH` (e.g. from a profile): forwarding them would point the script at host paths or the wrong branch; they must not be forwarded. Test: `test_run_sae_forwards_set_settings_only` (Task 3).
- Image built with a non-default `MINERVA_REF`: the script checks `MINERVA_BRANCH` (default `dev`), so the image must set `ENV MINERVA_BRANCH=$MINERVA_REF`. Check: Task 2 Step 6 inspects the image env.
- A `non_std` pass that dies partway (or is Ctrl-C'd): the next `make non_std` must rerun it, not treat half-written stats as done. Test: `test_non_std_reruns_after_failed_pass` (Task 1).

---

## Tasks

### Task 1: `make non_std` as a standalone, skip-when-up-to-date report pass

**Files:**
- Modify: `Makefile` (configuration block: add `PYTHON ?= python3`; replace `python3` with `$(PYTHON)` in the `$(MODELS_SPLIT)`, `$(GPAD_DEV)`, `$(GPAD_PROD)`, `$(MODELS_NESTED_FIXED)` recipes; replace the whole `.PHONY: non_std` / `ifneq ($(REFERENCE_ONLY_EVIDENCE),)` … `endif` block and the comment above it), `CLAUDE.md` (the two `make non_std` lines under "Pipeline (Makefile)" and the `make non_std REFERENCE_ONLY_EVIDENCE=1` bullet under "Pipeline outputs")
- Test: `tests/test_makefile_non_std.py`

**Interfaces:**
- Produces: `NON_STD_MODE := $(TARGET_DIR)/.non_std_mode`, rebuilt every time (prerequisite `FORCE`, declared `.PHONY`) but rewritten only when its content differs (`cmp -s`). Content, three lines: `reference_only_evidence=<1|0>` (`$(if $(REFERENCE_ONLY_EVIDENCE),1,0)`), `models_dir=$(MODELS_DIR)`, `skip_list=$(SKIP_LIST)`. Its recipe creates `$(TARGET_DIR)`.
- Produces: file target `$(NON_STD_REPORT): $(GO_ONTOLOGY) $(RO_ONTOLOGY) $(GROUPS_YAML) $(NON_STD_MODE)`. The recipe is today's reference-only recipe with `$(PYTHON)`, `--reference-only-evidence` replaced by `$(if $(REFERENCE_ONLY_EVIDENCE),--reference-only-evidence,)`, and `--remainders-report $@`. `.PHONY: non_std`; `non_std: $(NON_STD_REPORT)` echoes where the three reports are.
- New comment above it: why it is a file target (remainders report written last = completion marker), what the marker covers, and the known limit (`models_split`/`fix_nested_anatomy` write the same report names; after one of them, `non_std REFERENCE_ONLY_EVIDENCE=1` the same day sees the reports as up to date).

Test setup (`tests/test_makefile_non_std.py`): fixture `mk(tmp_path)` creates `go.json`, `ro.owl`, `groups.yaml` and an empty `models/` dir in `tmp_path`, a fake interpreter `fakepy` (Python script, shebang `sys.executable`) that appends its argv as one JSON line to `calls.jsonl`, writes a line to the paths after `--report-file` and `--criteria-fail-report`, then exits 1 if `FAKE_FAIL=1`, else writes the path after `--remainders-report` and exits 0. It returns `make(**vars) -> CompletedProcess`, which runs `make -C <REPO> -s non_std PYTHON=<fakepy> DATE=20990101 TARGET_DIR=<tmp>/out GO_ONTOLOGY=… RO_ONTOLOGY=… GROUPS_YAML=… MODELS_DIR=<tmp>/models` plus `NAME=value` for each kwarg (env passed: `os.environ` minus `REFERENCE_ONLY_EVIDENCE`, `SKIP_LIST`, `FAKE_FAIL` unless given via `env=`), and `calls() -> list[list[str]]`.

- [ ] **Step 1: Write the failing tests**

```python
def test_non_std_runs_report_only_pass(mk, tmp_path):
    r = mk.make(); assert r.returncode == 0, r.stderr
    [argv] = mk.calls()
    assert argv[1].endswith("src/gocam_unwinder/gocam_ttl.py")
    assert {"--report-file", "--criteria-fail-report", "--remainders-report"} <= set(argv)
    assert not {"--split-evidence", "--output-dir", "--date-change-report", "--reference-only-evidence"} & set(argv)
    assert not (tmp_path / "out" / "models_split").exists()
    assert (tmp_path / "out" / "remainders_report_20990101.log").exists()

def test_non_std_skips_when_up_to_date(mk):
    mk.make(); mk.make()
    assert len(mk.calls()) == 1

def test_non_std_reruns_when_reference_only_toggled(mk):
    mk.make(); mk.make(REFERENCE_ONLY_EVIDENCE="1"); mk.make(REFERENCE_ONLY_EVIDENCE="1"); mk.make()
    flags = ["--reference-only-evidence" in c for c in mk.calls()]
    assert flags == [False, True, False]

def test_non_std_reruns_when_skip_list_changes(mk, tmp_path):
    a, b = tmp_path / "a.txt", tmp_path / "b.txt"; a.write_text(""); b.write_text("")
    mk.make(SKIP_LIST=str(a)); mk.make(SKIP_LIST=str(b))
    assert len(mk.calls()) == 2

def test_non_std_reruns_after_failed_pass(mk):
    assert mk.make(env={"FAKE_FAIL": "1"}).returncode != 0   # pipefail surfaces the failure through tee
    assert mk.make().returncode == 0
    assert len(mk.calls()) == 2
```

- [ ] **Step 2: Run to verify they fail**

Run: `pytest tests/test_makefile_non_std.py -v`
Expected: FAIL. Today's alias runs `$(MODELS_SPLIT)` with plain `python3` (no fake), so it tries to run the real unwinder on an empty models dir. Assertions on `calls()` and on `models_split` not existing fail.

- [ ] **Step 3: Implement the Makefile changes** per the Interfaces block.

- [ ] **Step 4: Run to verify they pass**

Run: `pytest tests/test_makefile_non_std.py -v`
Expected: 5 PASS (on macOS `/usr/bin/make` 3.81; also `make --version` to note which make ran).

- [ ] **Step 5: Check the other targets are unchanged**

Run: `for t in models_split fix_nested_anatomy gpad_export_full pipeline; do make -n -s $t DATE=20990101 MODELS_DIR=/m | grep -c 'non_std_mode'; done` and `make -n -s models_split DATE=20990101 MODELS_DIR=/m | grep -- --split-evidence`
Expected: `0` four times (no other target touches the marker); the second command prints the `--split-evidence` line (models_split still splits).

- [ ] **Step 6: Update CLAUDE.md** — the `make non_std` line becomes "report-only pass (stats, criteria failures, remainders; no splitting); skipped when up to date", the `REFERENCE_ONLY_EVIDENCE=1` line says it adds `--reference-only-evidence` to that same pass, and the "Pipeline outputs" bullet drops "stops aliasing `models_split`" / "phony … always runs" and states the marker and the known limit.

---

### Task 2: Image and `docker/build_image.sh`

**Files:**
- Create: `docker/Dockerfile`, `docker/build_image.sh` (executable), `docker/constraints.txt`, `.dockerignore`
- Test: `tests/test_docker_scripts.py`

**Interfaces:**
- Produces: `docker/build_image.sh [extra docker build args...]`. Env: `DOCKER` (default `docker`), `SAE_IMAGE` (default `gocam-unwinder-sae`), `MINERVA_REF` (default `dev`). Runs exactly `git ls-remote https://github.com/geneontology/minerva.git refs/heads/$MINERVA_REF`, takes the first field of the first line as the SHA (empty → `ERROR: minerva ref '<ref>' not found` on stderr, exit 1, no docker call), then `$DOCKER build -f <repo>/docker/Dockerfile -t $SAE_IMAGE --build-arg MINERVA_REF=<ref> --build-arg MINERVA_COMMIT=<sha> "$@" <repo>`. `<repo>` is the repo root from `cd "$(dirname "$0")/.." && pwd -P`; the script works from any cwd.
- Produces: image `gocam-unwinder-sae` with `ENV MINERVA_CLI_DIR=/opt/minerva/minerva-cli` and `ENV MINERVA_BRANCH=<MINERVA_REF>`. These live in the image rather than in `run_sae.sh` (the spec put `MINERVA_CLI_DIR` in the wrapper) because both describe the image's own minerva checkout.
- Produces (test helpers in `tests/test_docker_scripts.py`, used by Task 3): `REPO` (resolved repo root `Path`); `BUILD = REPO / "docker" / "build_image.sh"`; `RUN_SAE = REPO / "docker" / "run_sae.sh"`; `run_sae(args, cwd, env) -> subprocess.CompletedProcess` (runs `RUN_SAE` with `stdin=DEVNULL`, `capture_output=True`, `text=True`); `flag_values(argv, flag) -> list[str]` (the value after each occurrence of `flag`); fixture `fake_docker` → object with `.env` (a copy of `os.environ` with `DOCKER` set to the fake and every name in `FORWARDED` plus `REBUILD_MINERVA`, `MINERVA_CLI_DIR`, `MINERVA_BRANCH`, `MINERVA_REF`, `SAE_IMAGE` removed) and `.calls() -> list[list[str]]`; the fake logs each argv as one JSON line and exits 1 for `image inspect` when `FAKE_IMAGE_MISSING=1`, else 0. Fixture `fake_git` → prepends a dir with a fake `git` to `.env["PATH"]`; it logs argv, prints `$FAKE_LS_REMOTE` (default `f"{SHA}\trefs/heads/dev"`) for `ls-remote`, and exits 128 for anything else. Fakes are Python scripts whose shebang is `sys.executable`. `SHA = "0123456789abcdef0123456789abcdef01234567"`. Run scripts with `stdin=subprocess.DEVNULL`.

- [ ] **Step 1: Write the failing tests**

```python
def test_build_image_passes_resolved_minerva_commit(tmp_path, fake_docker, fake_git):
    r = subprocess.run([str(BUILD), "--no-cache"], cwd=tmp_path, env=fake_docker.env,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    argv = fake_docker.calls()[-1]
    repo = str(REPO)
    assert argv[0] == "build" and argv[-1] == repo and "--no-cache" in argv
    assert flag_values(argv, "-f") == [f"{repo}/docker/Dockerfile"]
    assert flag_values(argv, "-t") == ["gocam-unwinder-sae"]
    assert set(flag_values(argv, "--build-arg")) == {"MINERVA_REF=dev", f"MINERVA_COMMIT={SHA}"}
    assert fake_git.calls() == [["ls-remote", "https://github.com/geneontology/minerva.git", "refs/heads/dev"]]

def test_build_image_honours_minerva_ref(...):   # MINERVA_REF=master, FAKE_LS_REMOTE=f"{SHA}\trefs/heads/master"
    # ls-remote asked for refs/heads/master; build args contain MINERVA_REF=master

def test_build_image_fails_when_ref_unknown(...):  # MINERVA_REF=nope, FAKE_LS_REMOTE=""
    assert r.returncode != 0 and "nope" in r.stderr
    assert fake_docker.calls() == []
```

- [ ] **Step 2: Run to verify they fail**

Run: `pytest tests/test_docker_scripts.py -v`
Expected: 3 FAIL (`docker/build_image.sh` missing → returncode 126/127, or `PermissionError`/`FileNotFoundError` from `subprocess.run`).

- [ ] **Step 3: Write `docker/constraints.txt` and `.dockerignore`**

`env/bin/pip freeze --exclude-editable > docker/constraints.txt`, then check it contains `rdflib==7.1.3` and `ontobio==2.9.12` and no `-e` line. `.dockerignore`: `*`, then `!requirements.txt`, `!docker/Dockerfile`, `!docker/constraints.txt`.

- [ ] **Step 4: Write `docker/build_image.sh`** per the Interfaces block (`set -euo pipefail`; header comment with usage and the env vars).

- [ ] **Step 5: Run the tests; expect 3 PASS.**

Run: `pytest tests/test_docker_scripts.py -v`

- [ ] **Step 6: Write `docker/Dockerfile`, build it, verify**

Two stages per Global Constraints. Build stage: `ARG MINERVA_REF=dev` and `ARG MINERVA_COMMIT`; fail if empty (`test -n "$MINERVA_COMMIT"`); install git; `git clone --branch "$MINERVA_REF" https://github.com/geneontology/minerva.git /opt/minerva`, `git reset --hard "$MINERVA_COMMIT"`, `./build-cli.sh`, then delete every `target/` folder under `/opt/minerva`. Runtime stage: apt packages (`mkdir -p /usr/share/man/man1` first; the JRE postinst needs it on slim images), then `COPY requirements.txt docker/constraints.txt` + pip install (**before** the minerva copy, so a minerva update does not reinstall Python deps), then `COPY --from=<build stage> /opt/minerva /opt/minerva`, the `safe.directory` config, re-declared ARGs, `LABEL`s, and the two `ENV`s. No `ENTRYPOINT`.

Run: `docker/build_image.sh` → exits 0. Then:

```bash
SHA=$(git ls-remote https://github.com/geneontology/minerva.git refs/heads/dev | cut -f1)
docker run --rm --user 4242:4242 -e HOME=/tmp gocam-unwinder-sae bash -c '
  python3 --version; java -version 2>&1 | head -1
  python3 -c "import rdflib, ontobio, yaml, requests; print(rdflib.__version__)"
  pip show ontobio | grep ^Version
  git -C /opt/minerva rev-parse --abbrev-ref HEAD; git -C /opt/minerva rev-parse HEAD
  git -C /opt/minerva status --porcelain --untracked-files=no | wc -l
  test $(stat -c %Y /opt/minerva/minerva-cli/bin/minerva-cli.jar) -ge $(git -C /opt/minerva log -1 --format=%ct) && echo jar-newer
  for c in make wget awk tar comm find stat; do command -v $c >/dev/null || echo MISSING $c; done
  command -v mvn || echo no-mvn; find /opt/minerva -type d -name target | wc -l
  echo $MINERVA_CLI_DIR $MINERVA_BRANCH'
docker image inspect -f '{{index .Config.Labels "org.geneontology.minerva.commit"}}' gocam-unwinder-sae
```

Expected: `Python 3.10.x`; `openjdk version "17…`; `7.1.3`; `Version: 2.9.12`; `dev`; `$SHA`; `0`; `jar-newer`; no `MISSING`; `no-mvn`; `0`; `/opt/minerva/minerva-cli dev`; label = `$SHA`. Re-running `docker/build_image.sh` reuses the cache for the minerva build (output shows `Using cache`/`CACHED` for it).

---

### Task 3: `docker/run_sae.sh`

**Files:**
- Create: `docker/run_sae.sh` (executable)
- Test: `tests/test_docker_scripts.py`

**Interfaces:**
- Consumes: `docker/build_image.sh`, image ENV, test helpers (Task 2).
- Produces: `docker/run_sae.sh MODELS_DIR`. Env: `DOCKER`, `SAE_IMAGE` as in Task 2. Every error is `ERROR: …` on stderr, exit 1, and no `docker run`. Steps, in order:
  1. Exactly one argument (else usage error mentioning `usage`); it must be a directory (else `not found`). `REBUILD_MINERVA` non-empty → error naming `docker/build_image.sh`.
  2. `MODELS=$(cd "$1" && pwd -P)`. Mount root `MOUNT` = `git -C "$MODELS" rev-parse --show-toplevel` (resolved with `pwd -P`) if `git` exists and that succeeds, else `MODELS`.
  3. `FORWARDED=(DATE SAE_GROUPS ALLOWED_EXTRA_GROUPS MF_CAUSAL_EXEMPT_GROUPS MINERVA_CLI_MEMORY REFERENCE_ONLY_EVIDENCE SKIP_LIST LEGO_JOURNAL ALLOW_STALE_MINERVA)`: each one that is set (`${!v+x}`, empty included) becomes `-e NAME=value`. `MINERVA_CLI_DIR` and `MINERVA_BRANCH` are never forwarded.
  4. `SKIP_LIST` absolute: must be an existing file, else error; if outside the repo, add `-v $SKIP_LIST:$SKIP_LIST:ro`. `LEGO_JOURNAL` absolute and outside the repo: its parent dir must exist, else error; add `-v <parent>:<parent>` (read-write: minerva creates the journal). Relative values are relative to the repo root, as on the host, and need no mount.
  5. If `$DOCKER image inspect "$SAE_IMAGE" >/dev/null 2>&1` fails, run `<repo>/docker/build_image.sh` (same env).
  6. `exec $DOCKER run --rm --init [-t] --user $(id -u):$(id -g) -e HOME=/tmp -e PYTHONPATH=<repo>/src <forwarded -e…> -v <repo>:<repo> -w <repo> [-v <MOUNT>:<MOUNT>:ro unless MOUNT is the repo or inside it] <extra -v…> "$SAE_IMAGE" ./export_sae_gpads.sh "$MODELS"`.
- Header comment: usage, the forwarded env vars, that a first server run builds `target/blazegraph-lego.jnl` (copying an existing one into `target/` avoids that), and that `MINERVA_CLI_MEMORY` (default 12G) must fit in the server's RAM.

- [ ] **Step 1: Write the failing tests** (each runs with `stdin=subprocess.DEVNULL`; `cwd=tmp_path` unless stated; paths compared via `os.path.realpath`)

```python
def test_run_sae_docker_run_args(tmp_path, fake_docker):
    noctua = tmp_path / "noctua"; models = noctua / "models"; models.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(noctua)], check=True)
    r = run_sae(["noctua/models"], cwd=tmp_path, env=fake_docker.env)   # relative arg
    assert r.returncode == 0, r.stderr
    argv = fake_docker.calls()[-1]
    repo, nr, mr = str(REPO), os.path.realpath(noctua), os.path.realpath(models)
    assert argv[0] == "run" and {"--rm", "--init"} <= set(argv) and "-t" not in argv
    assert flag_values(argv, "--user") == [f"{os.getuid()}:{os.getgid()}"]
    assert flag_values(argv, "-w") == [repo]
    assert sorted(flag_values(argv, "-v")) == sorted([f"{repo}:{repo}", f"{nr}:{nr}:ro"])
    assert {"HOME=/tmp", f"PYTHONPATH={repo}/src"} <= set(flag_values(argv, "-e"))
    assert argv[-3:] == ["gocam-unwinder-sae", "./export_sae_gpads.sh", mr]
```

Other tests (assertions in comments):
- `test_run_sae_mounts_models_dir_when_not_git` — plain `tmp_path/models` → `-v` values are `{repo}:{repo}` and `{mr}:{mr}:ro`.
- `test_run_sae_models_inside_repo_single_mount` — arg `str(REPO / "resources" / "test")` → `flag_values(argv, "-v") == [f"{repo}:{repo}"]`; last arg is that dir.
- `test_run_sae_forwards_set_settings_only` — env adds `DATE=20991231`, `SAE_GROUPS=""`, `MINERVA_CLI_DIR=/host/minerva`, `MINERVA_BRANCH=main` → `-e` values include `DATE=20991231` and `SAE_GROUPS=`; none starts with `ALLOWED_EXTRA_GROUPS`, `MINERVA_CLI_DIR` or `MINERVA_BRANCH`.
- `test_run_sae_mounts_skip_list_outside_repo` — `SKIP_LIST=<tmp>/skip.txt` (exists) → `-v` includes `{p}:{p}:ro` and `-e` includes `SKIP_LIST={p}`.
- `test_run_sae_rejects_missing_skip_list` — `SKIP_LIST=<tmp>/absent.txt` → returncode ≠ 0, `"absent.txt" in r.stderr`, no `run` call, and `<tmp>/absent.txt` does not exist afterwards.
- `test_run_sae_mounts_lego_journal_parent` — `LEGO_JOURNAL=<tmp>/lego/blazegraph-lego.jnl` (parent exists, file doesn't) → `-v` includes `{parent}:{parent}` (no `:ro`).
- `test_run_sae_requires_models_dir` — no args → ≠ 0, `"usage" in r.stderr.lower()`, `fake_docker.calls() == []`.
- `test_run_sae_rejects_missing_models_dir` — `<tmp>/nope` → ≠ 0, `"not found" in r.stderr`, no calls.
- `test_run_sae_refuses_rebuild_minerva` — `REBUILD_MINERVA=1` → ≠ 0, `"build_image.sh" in r.stderr`, no calls.
- `test_run_sae_builds_missing_image` — `FAKE_IMAGE_MISSING=1`, `fake_git`, plain models dir → `[c[0] for c in calls] == ["image", "build", "run"]`.

- [ ] **Step 2: Run to verify they fail**

Run: `pytest tests/test_docker_scripts.py -v -k run_sae`
Expected: 11 FAIL (script missing).

- [ ] **Step 3: Write `docker/run_sae.sh`** per the Interfaces block (`set -euo pipefail`).

- [ ] **Step 4: Run the tests**

Run: `pytest tests/test_docker_scripts.py -v`
Expected: 14 PASS.

---

### Task 4: Docs and end-to-end smoke run on the Mac

**Files:**
- Modify: `README.md` (new "Running the SAE GPAD export in Docker" section), `CLAUDE.md` (Pipeline section: the two commands next to `./export_sae_gpads.sh`; Testing: one entry each for `tests/test_makefile_non_std.py` and `tests/test_docker_scripts.py`)

- [ ] **Step 1: Write the docs.** Cover: `docker/build_image.sh` (+ `MINERVA_REF`, re-run to pick up new minerva commits); `docker/run_sae.sh /path/to/noctua-models/models` with the forwarded env vars; output ownership; first-run lego journal note; `MINERVA_CLI_MEMORY`; `REBUILD_MINERVA` not supported in Docker; a same-day re-run skips the report pass (Task 1).

- [ ] **Step 2: Make a small real git checkout of models (no commits)**

```bash
S=/private/tmp/claude-502/s/446969270139/scratchpad/smoke
git clone -q --no-checkout /Users/ebertdu/go/noctua-models $S/noctua-models
git -C $S/noctua-models sparse-checkout set --no-cone \
  models/MGI_MGI_1100089.ttl models/MGI_MGI_2182965.ttl models/SGD_S000004491.ttl models/5c4605cc00000891.ttl
git -C $S/noctua-models checkout -q
ls $S/noctua-models/models   # expect the 4 files (substitute others present in noctua-models if any is missing)
```

- [ ] **Step 3: Smoke run**

Run: `DATE=dockersmoke MINERVA_CLI_MEMORY=8G docker/run_sae.sh $S/noctua-models/models 2>&1 | tee $S/run1.log`
Expected: exit 0; log ends with the `=== Summary ===` block; `Selected N models` with N ≥ 1.

- [ ] **Step 4: Check outputs**

```bash
T=target_dockersmoke
grep -E '^(models_dir|models_commit|minerva_branch|minerva_commit|unwinder_commit)=' $T/sae_gpad_export_provenance.txt
head -qn1 $T/gpad_export_full/*.gpad | sort -u
find $T ! -user "$(id -un)" | head
test -e $T/models_split && echo HAS-MODELS-SPLIT
stat -f %m $T/remainders_report_dockersmoke.tsv > $S/remainders.mtime
git diff --stat -- export_sae_gpads.sh src/
```

Expected: `models_dir=$S/noctua-models/models` (real path), `models_commit=` = `git -C $S/noctua-models rev-parse HEAD`, `minerva_branch=dev`, `minerva_commit=` = image label, `unwinder_commit=` = `git rev-parse HEAD`; only `!gpad-version: 2.0`; no files owned by anyone else; no `HAS-MODELS-SPLIT`; empty diff.

- [ ] **Step 5: Resume check.** Re-run Step 3's command (`run2.log`). Expected: `Resuming the earlier run in target_dockersmoke (same inputs)`, exit 0, and `stat -f %m target_dockersmoke/remainders_report_dockersmoke.tsv` equals `$S/remainders.mtime` (step 1 was skipped).

- [ ] **Step 6: Full test suite.** Run: `pytest -q`. Expected: all pass (existing + 19 new).

- [ ] **Step 7: Clean up.** `rm -rf target_dockersmoke $S`.

---

## Verification

- `pytest -q` passes; `docker/build_image.sh` succeeds; Task 1 Step 5, Task 2 Step 6 and Task 4 Steps 3–5 give their expected output.
- `git status --short` shows only the new files and the Makefile/README.md/CLAUDE.md edits; nothing is staged.

## Notes

- The Mac Docker VM has 12.5 GB of memory, hence `MINERVA_CLI_MEMORY=8G` in the smoke run; the server default stays 12G.
- The Mac is arm64 and the server is probably x86_64: build the image on the server with `docker/build_image.sh`; don't copy the Mac image.
- If `./build-cli.sh` fails on a dependency Maven Central can't serve, report it; don't patch minerva's pom.
- The smoke run reads and may write the 1 GB `target/blazegraph-lego.jnl` through the repo mount, the same way host runs do.
