"""Tests for the Docker wrappers of the later issue #30 steps (docker/run_gocamgen.sh,
run_roundtrip.sh, run_pipeline.sh) and docker/check_setup.sh.

The wrappers look for run folders next to themselves, so each test works on a copy
of the scripts in tmp_path. `docker` is a fake that logs its argv; no daemon is used.
"""
import datetime
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
DATE = "20990101"

_SCRUBBED = ("DATE", "SAE_TARGET_DIR", "ONTOBIO_DIR", "ONTOBIO_BRANCH", "JOBS", "ALLOW_MODELS_MOVED",
             "MINERVA_CLI_MEMORY", "SAE_IMAGE", "DOCKER", "DOCKER_NETWORK", "SUDO_UID", "SUDO_GID",
             "REBUILD_MINERVA", "SKIP_LIST", "SAE_GROUPS", "ALLOWED_EXTRA_GROUPS",
             "MF_CAUSAL_EXEMPT_GROUPS", "REFERENCE_ONLY_EVIDENCE", "ALLOW_STALE_MINERVA",
             "FAKE_IMAGE_MISSING", "FAKE_RUN_FAIL", "FAKE_DAEMON_DOWN", "FAKE_NO_DNS",
             "MODEL_COMMENT", "MODEL_COMMENT_DATE", "QC_QUERIES_DIR")

# `docker run` fails when its command (argv after the image) contains $FAKE_RUN_FAIL.
FAKE_DOCKER = """#!{exe}
import json, os, sys
a = sys.argv[1:]
with open({log!r}, "a") as f:
    f.write(json.dumps(a) + "\\n")
if a[:1] == ["version"]:
    if os.environ.get("FAKE_DAEMON_DOWN"):
        sys.exit(1)
    print("27.3.1")
if a[:2] == ["image", "inspect"] and os.environ.get("FAKE_IMAGE_MISSING") == "1":
    sys.exit(1)
if a[:1] == ["run"] and "getent" in a and os.environ.get("FAKE_NO_DNS"):
    sys.exit(2)
fail = os.environ.get("FAKE_RUN_FAIL")
if a[:1] == ["run"] and fail and any(fail in x for x in a):
    sys.exit(3)
"""


def flag_values(argv, flag):
    return [argv[i + 1] for i, a in enumerate(argv[:-1]) if a == flag]


class Setup:
    """tmp/work/{go-cam-evidence-unwinder (scripts only), ontobio, noctua-models}."""

    def __init__(self, tmp):
        self.work = tmp / "work"
        self.repo = self.work / "go-cam-evidence-unwinder"
        (self.repo / "docker").mkdir(parents=True)
        for name in ("run_sae.sh", "run_gocamgen.sh", "run_roundtrip.sh", "run_qc.sh", "run_pipeline.sh",
                     "check_setup.sh", "common.sh", "build_image.sh"):
            shutil.copy(REPO / "docker" / name, self.repo / "docker" / name)
        shutil.copy(REPO / "sae_common.sh", self.repo / "sae_common.sh")

        self.ontobio = self.work / "ontobio"
        (self.ontobio / "bin").mkdir(parents=True)
        (self.ontobio / "bin" / "validate.py").write_text(
            '@click.option("--model_comment")\ndef gpads2gocams():\n    pass\n')

        self.noctua = self.work / "noctua-models"
        self.models = self.noctua / "models"
        self.models.mkdir(parents=True)
        (self.models / "m_a.ttl").write_text("x\n")
        subprocess.run(["git", "init", "-q", str(self.noctua)], check=True)

        bindir = tmp / "fake-docker"
        bindir.mkdir()
        self.log = tmp / "docker.jsonl"
        docker = bindir / "docker"
        docker.write_text(FAKE_DOCKER.format(exe=sys.executable, log=str(self.log)))
        docker.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
        self.env["DOCKER"] = str(docker)

    def real(self, path):
        return os.path.realpath(path)

    def export_done(self, date=DATE, finished=True, mtime=None):
        target = self.repo / f"target_{date}"
        target.mkdir(exist_ok=True)
        prov = target / "sae_gpad_export_provenance.txt"
        prov.write_text(f"date={date}\nmodels_dir={self.real(self.models)}\nmodels_commit=abc\n"
                        + ("finished=2099-01-01T03:00:00+0000\n" if finished else ""))
        if mtime:
            os.utime(prov, (mtime, mtime))
        return target

    def gocamgen_done(self, date=DATE):
        target = self.export_done(date)
        (target / "gocamgen_provenance.txt").write_text("finished=2099-01-01T04:00:00+0000\n")
        return target

    def run(self, script, *args, **env):
        return subprocess.run([str(self.repo / "docker" / script), *args], cwd=self.work,
                              env=dict(self.env, **env), stdin=subprocess.DEVNULL,
                              capture_output=True, text=True)

    def calls(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]

    def runs(self):
        return [c for c in self.calls() if c[:1] == ["run"]]


@pytest.fixture
def setup(tmp_path):
    return Setup(tmp_path)


# ------------------------------------------------------------ run_gocamgen.sh

def test_run_gocamgen_docker_run_args(setup):
    setup.export_done()
    r = setup.run("run_gocamgen.sh", DATE=DATE)
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    repo, noctua, ontobio = (setup.real(p) for p in (setup.repo, setup.noctua, setup.ontobio))
    assert {"--rm", "--init", "--sig-proxy=false"} <= set(argv) and "-t" not in argv
    assert flag_values(argv, "--user") == [f"{os.getuid()}:{os.getgid()}"]
    assert flag_values(argv, "-w") == [repo]
    # The models' git checkout and ontobio are read-only; only this repo is writable.
    assert sorted(flag_values(argv, "-v")) == sorted(
        [f"{repo}:{repo}", f"{noctua}:{noctua}:ro", f"{ontobio}:{ontobio}:ro"])
    env = set(flag_values(argv, "-e"))
    assert {"HOME=/tmp", f"PYTHONPATH={repo}/src", "TINI_KILL_PROCESS_GROUP=1", f"DATE={DATE}",
            f"ONTOBIO_DIR={ontobio}"} <= env
    assert not any(e.startswith(("JOBS=", "ALLOW_MODELS_MOVED=")) for e in env)
    assert argv[-2:] == ["gocam-unwinder-sae", "./gocamgen_sae_models.sh"]


def test_run_gocamgen_forwards_settings_and_network(setup):
    setup.export_done()
    other = setup.work / "elsewhere" / "ontobio"
    shutil.copytree(setup.ontobio, other)
    r = setup.run("run_gocamgen.sh", DATE=DATE, JOBS="4", ALLOW_MODELS_MOVED="1", ONTOBIO_DIR=str(other),
                  DOCKER_NETWORK="host", SAE_IMAGE="my-image")
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    env = set(flag_values(argv, "-e"))
    assert {"JOBS=4", "ALLOW_MODELS_MOVED=1", f"ONTOBIO_DIR={setup.real(other)}"} <= env
    assert not any(e.startswith("DOCKER_NETWORK=") for e in env)
    assert flag_values(argv, "--network") == ["host"]
    assert f"{setup.real(other)}:{setup.real(other)}:ro" in flag_values(argv, "-v")
    assert argv[-2] == "my-image"


def test_run_gocamgen_passes_the_hosts_date_for_the_model_comment(setup):
    """The container's clock is UTC: the date in the models' comment is the host's."""
    setup.export_done()
    before = datetime.date.today()
    r = setup.run("run_gocamgen.sh", DATE=DATE)
    after = datetime.date.today()
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    env = flag_values(argv, "-e")
    (comment_date,) = [e for e in env if e.startswith("MODEL_COMMENT_DATE=")]
    assert comment_date in {f"MODEL_COMMENT_DATE={d.isoformat()}" for d in (before, after)}
    assert not any(e.startswith("MODEL_COMMENT=") for e in env)


def test_run_gocamgen_forwards_model_comment_settings(setup):
    setup.export_done()
    r = setup.run("run_gocamgen.sh", DATE=DATE, MODEL_COMMENT_DATE="2026-12-21", MODEL_COMMENT="")
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    env = flag_values(argv, "-e")
    assert "MODEL_COMMENT_DATE=2026-12-21" in env and "MODEL_COMMENT=" in env


def test_run_gocamgen_defaults_to_newest_finished_export(setup):
    setup.export_done("20990101", mtime=1000)
    setup.export_done("20990102", mtime=2000)
    setup.export_done("20990103", finished=False, mtime=3000)
    r = setup.run("run_gocamgen.sh")
    assert r.returncode == 0, r.stderr
    assert "DATE=20990102" in r.stdout
    assert "DATE=20990102" in flag_values(setup.runs()[0], "-e")


def test_run_gocamgen_without_export_makes_no_docker_call(setup):
    r = setup.run("run_gocamgen.sh")
    assert r.returncode != 0
    assert "docker/run_sae.sh" in r.stderr
    assert setup.calls() == []


def test_run_gocamgen_without_ontobio_makes_no_docker_call(setup):
    setup.export_done()
    shutil.rmtree(setup.ontobio)
    r = setup.run("run_gocamgen.sh", DATE=DATE)
    assert r.returncode != 0
    assert "git clone" in r.stderr and "ontobio" in r.stderr
    assert setup.calls() == []


def test_run_gocamgen_under_sudo_runs_as_invoking_user(setup):
    setup.export_done()
    r = setup.run("run_gocamgen.sh", DATE=DATE, SUDO_UID="1234", SUDO_GID="5678")
    assert r.returncode == 0, r.stderr
    assert flag_values(setup.runs()[0], "--user") == ["1234:5678"]


def test_run_gocamgen_rejects_arguments(setup):
    setup.export_done()
    r = setup.run("run_gocamgen.sh", "some/dir", DATE=DATE)
    assert r.returncode != 0
    assert "usage" in r.stderr
    assert setup.calls() == []


@pytest.mark.parametrize("script,ready", [("run_gocamgen.sh", "export_done"),
                                          ("run_roundtrip.sh", "gocamgen_done"),
                                          ("run_qc.sh", "gocamgen_done")])
def test_step_containers_are_found_by_label(setup, script, ready):
    # Same label as run_sae.sh, so one documented command stops whichever step is running.
    getattr(setup, ready)()
    r = setup.run(script, DATE=DATE)
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    assert flag_values(argv, "--label") == ["gocam-unwinder-sae"]


@pytest.mark.parametrize("doc", ["docs/sae-pipeline.md", "README.md", "CLAUDE.md"])
def test_docs_name_the_qc_step(doc):
    assert "docker/run_qc.sh" in (REPO / doc).read_text()


@pytest.mark.parametrize("doc", ["docs/sae-pipeline.md", "README.md", "docker/run_sae.sh"])
def test_docs_stop_the_run_by_label(doc):
    text = (REPO / doc).read_text()
    assert "--filter label=gocam-unwinder-sae" in text
    assert "ancestor=" not in text


# ------------------------------------------------------------ run_roundtrip.sh

def test_run_roundtrip_docker_run_args(setup):
    setup.gocamgen_done()
    r = setup.run("run_roundtrip.sh", DATE=DATE, MINERVA_CLI_MEMORY="8G")
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    repo = setup.real(setup.repo)
    assert flag_values(argv, "-v") == [f"{repo}:{repo}"]
    assert {f"DATE={DATE}", "MINERVA_CLI_MEMORY=8G"} <= set(flag_values(argv, "-e"))
    assert argv[-2:] == ["gocam-unwinder-sae", "./roundtrip_sae_models.sh"]


def test_run_roundtrip_needs_gocamgen_step(setup):
    setup.export_done()
    r = setup.run("run_roundtrip.sh", DATE=DATE)
    assert r.returncode != 0
    assert "run_gocamgen.sh" in r.stderr
    assert setup.calls() == []


# ------------------------------------------------------------ run_qc.sh

def test_run_qc_docker_run_args(setup):
    setup.gocamgen_done()
    r = setup.run("run_qc.sh", DATE=DATE, JOBS="6")
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    repo, noctua = setup.real(setup.repo), setup.real(setup.noctua)
    # The queries are in the models' checkout (sparql/), mounted read-only.
    assert sorted(flag_values(argv, "-v")) == sorted([f"{repo}:{repo}", f"{noctua}:{noctua}:ro"])
    assert {f"DATE={DATE}", "JOBS=6"} <= set(flag_values(argv, "-e"))
    assert not any(e.startswith("QC_QUERIES_DIR=") for e in flag_values(argv, "-e"))
    assert argv[-2:] == ["gocam-unwinder-sae", "./qc_sae_models.sh"]


def test_run_qc_mounts_a_queries_folder_given_by_setting(setup, tmp_path):
    setup.gocamgen_done()
    queries = tmp_path / "my-queries"
    queries.mkdir()
    r = setup.run("run_qc.sh", DATE=DATE, QC_QUERIES_DIR=str(queries))
    assert r.returncode == 0, r.stderr
    (argv,) = setup.runs()
    real = setup.real(queries)
    assert f"{real}:{real}:ro" in flag_values(argv, "-v")
    assert f"QC_QUERIES_DIR={real}" in flag_values(argv, "-e")


def test_run_qc_rejects_a_missing_queries_folder(setup, tmp_path):
    setup.gocamgen_done()
    r = setup.run("run_qc.sh", DATE=DATE, QC_QUERIES_DIR=str(tmp_path / "nope"))
    assert r.returncode != 0
    assert "QC_QUERIES_DIR" in r.stderr
    assert setup.runs() == []


def test_run_qc_needs_gocamgen_step(setup):
    setup.export_done()
    r = setup.run("run_qc.sh", DATE=DATE)
    assert r.returncode != 0
    assert "run_gocamgen.sh" in r.stderr
    assert setup.calls() == []


# ------------------------------------------------------------ run_pipeline.sh

def test_run_pipeline_runs_the_steps_and_the_qc_queries_with_one_date(setup):
    setup.gocamgen_done()                # what the (fake) first two steps would have written
    r = setup.run("run_pipeline.sh", str(setup.models), DATE=DATE)
    assert r.returncode == 0, r.stdout + r.stderr
    first, second, third = setup.runs()
    assert first[-2] == "./export_sae_gpads.sh" and second[-1] == "./gocamgen_sae_models.sh"
    assert third[-1] == "./qc_sae_models.sh"
    assert all(f"DATE={DATE}" in flag_values(argv, "-e") for argv in (first, second, third))
    assert "finished in" in r.stdout


def test_run_pipeline_stops_when_the_conversion_fails(setup):
    setup.gocamgen_done()
    r = setup.run("run_pipeline.sh", str(setup.models), DATE=DATE, FAKE_RUN_FAIL="gocamgen_sae_models")
    assert r.returncode != 0
    assert [c[-1] for c in setup.runs()][1:] == ["./gocamgen_sae_models.sh"]
    assert "finished in" not in r.stdout


def test_run_pipeline_stops_when_first_step_fails(setup):
    setup.export_done()
    r = setup.run("run_pipeline.sh", str(setup.models), DATE=DATE, FAKE_RUN_FAIL="export_sae_gpads")
    assert r.returncode != 0
    assert [c[-2] for c in setup.runs()] == ["./export_sae_gpads.sh"]
    assert "finished in" not in r.stdout


def test_run_pipeline_requires_models_dir(setup):
    r = setup.run("run_pipeline.sh")
    assert r.returncode != 0
    assert "usage" in r.stderr
    assert setup.calls() == []


# ------------------------------------------------------------ check_setup.sh

def test_check_setup_ready(setup):
    r = setup.run("check_setup.sh")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "FAIL" not in r.stdout
    assert "OK    noctua-models: 1 models" in r.stdout
    assert "OK    docker 27.3.1" in r.stdout
    assert "OK    containers can resolve" in r.stdout
    assert "docker/run_pipeline.sh" in r.stdout
    # Looks, but runs nothing of the pipeline.
    assert all("getent" in c for c in setup.runs())


def test_check_setup_fails_on_missing_sibling_checkouts(setup):
    shutil.rmtree(setup.ontobio)
    shutil.rmtree(setup.noctua)
    r = setup.run("check_setup.sh")
    assert r.returncode == 1
    assert "FAIL  no ontobio checkout" in r.stdout and "FAIL  no models dir" in r.stdout
    assert "2 check(s) FAILED" in r.stdout


def test_check_setup_fails_on_wrong_ontobio_branch(setup):
    (setup.ontobio / "bin" / "validate.py").write_text("def gpad2gocams():\n    pass\n")
    r = setup.run("check_setup.sh")
    assert r.returncode == 1
    assert "has no gpads2gocams command" in r.stdout


def test_check_setup_fails_on_ontobio_without_model_comment_option(setup):
    (setup.ontobio / "bin" / "validate.py").write_text("def gpads2gocams():\n    pass\n")
    r = setup.run("check_setup.sh")
    assert r.returncode == 1
    assert "--model_comment" in r.stdout and "pull" in r.stdout


def test_check_setup_fails_when_docker_daemon_down(setup):
    r = setup.run("check_setup.sh", FAKE_DAEMON_DOWN="1")
    assert r.returncode == 1
    assert "daemon cannot be reached" in r.stdout
    assert setup.runs() == []


def test_check_setup_fails_without_container_dns_and_suggests_host_network(setup):
    r = setup.run("check_setup.sh", FAKE_NO_DNS="1")
    assert r.returncode == 1
    assert "DOCKER_NETWORK=host" in r.stdout


def test_check_setup_missing_image_is_a_warning(setup):
    r = setup.run("check_setup.sh", FAKE_IMAGE_MISSING="1")
    assert r.returncode == 0, r.stdout
    assert "WARN  image gocam-unwinder-sae is not built yet" in r.stdout
    assert setup.runs() == []


def test_check_setup_takes_models_path(setup):
    other = setup.work / "other-models"
    other.mkdir()
    (other / "a.ttl").write_text("x\n")
    (other / "b.ttl").write_text("x\n")
    shutil.rmtree(setup.noctua)
    r = setup.run("check_setup.sh", str(other))
    assert r.returncode == 0, r.stdout
    assert "OK    noctua-models: 2 models" in r.stdout
    assert "is not in a git checkout" in r.stdout
