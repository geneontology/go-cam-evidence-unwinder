"""Tests for docker/build_image.sh and docker/run_sae.sh.

Both scripts call `docker` (and build_image.sh calls `git ls-remote`). The tests
point DOCKER at a fake that logs its argv, and prepend a fake `git` to PATH where
needed, so no Docker daemon or network is used.
"""
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
BUILD = REPO / "docker" / "build_image.sh"
RUN_SAE = REPO / "docker" / "run_sae.sh"
SHA = "0123456789abcdef0123456789abcdef01234567"

# Settings run_sae.sh forwards into the container when set.
FORWARDED = ("DATE", "SAE_GROUPS", "ALLOWED_EXTRA_GROUPS", "MF_CAUSAL_EXEMPT_GROUPS",
             "MINERVA_CLI_MEMORY", "REFERENCE_ONLY_EVIDENCE", "SKIP_LIST",
             "LEGO_JOURNAL", "ALLOW_STALE_MINERVA", "SAE_PARALLEL")
# Removed from the test env so the caller's shell can't leak into a test.
_SCRUBBED = FORWARDED + ("REBUILD_MINERVA", "MINERVA_CLI_DIR", "MINERVA_BRANCH",
                         "MINERVA_REF", "SAE_IMAGE", "FAKE_IMAGE_MISSING",
                         "FAKE_LS_REMOTE", "FAKE_TOPLEVEL", "SUDO_UID", "SUDO_GID",
                         "DOCKER_NETWORK")

FAKE_DOCKER = """#!{exe}
import json, os, sys
with open({log!r}, "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\\n")
if sys.argv[1:3] == ["image", "inspect"] and os.environ.get("FAKE_IMAGE_MISSING") == "1":
    sys.exit(1)
"""

# Behaves like git 1.8.3 (CentOS 7): no `-C`. `rev-parse --show-toplevel` prints
# $FAKE_TOPLEVEL if set (else fails, as outside a repo).
FAKE_GIT = """#!{exe}
import json, os, sys
with open({log!r}, "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\\n")
if sys.argv[1:2] == ["-C"]:
    sys.exit(129)
if sys.argv[1:] == ["rev-parse", "--show-toplevel"] and os.environ.get("FAKE_TOPLEVEL"):
    print(os.environ["FAKE_TOPLEVEL"])
    sys.exit(0)
if sys.argv[1:2] != ["ls-remote"]:
    sys.exit(128)
out = os.environ.get("FAKE_LS_REMOTE", {default!r})
if out:
    print(out)
"""


def _write_exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


def _read_calls(log):
    if not log.exists():
        return []
    return [json.loads(line) for line in log.read_text().splitlines()]


def flag_values(argv, flag):
    """The value after each occurrence of `flag` in argv."""
    return [argv[i + 1] for i, a in enumerate(argv[:-1]) if a == flag]


def run_sae(args, cwd, env, stdin=subprocess.DEVNULL):
    return subprocess.run([str(RUN_SAE), *args], cwd=cwd, env=env,
                          stdin=stdin, capture_output=True, text=True)


class _Fake:
    def __init__(self, log, env):
        self.log = log
        self.env = env

    def calls(self):
        return _read_calls(self.log)


@pytest.fixture
def fake_docker(tmp_path):
    bindir = tmp_path / "fake-docker"
    bindir.mkdir()
    log = tmp_path / "docker.jsonl"
    _write_exe(bindir / "docker", FAKE_DOCKER.format(exe=sys.executable, log=str(log)))
    env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
    env["DOCKER"] = str(bindir / "docker")
    return _Fake(log, env)


@pytest.fixture
def fake_git(tmp_path, fake_docker):
    bindir = tmp_path / "fake-git"
    bindir.mkdir()
    log = tmp_path / "git.jsonl"
    _write_exe(bindir / "git", FAKE_GIT.format(exe=sys.executable, log=str(log),
                                               default=f"{SHA}\trefs/heads/dev"))
    fake_docker.env["PATH"] = f"{bindir}{os.pathsep}{fake_docker.env['PATH']}"
    return _Fake(log, fake_docker.env)


def _build(args, cwd, env):
    return subprocess.run([str(BUILD), *args], cwd=cwd, env=env,
                          stdin=subprocess.DEVNULL, capture_output=True, text=True)


# ------------------------------------------------------------ build_image.sh

def test_build_image_passes_resolved_minerva_commit(tmp_path, fake_docker, fake_git):
    r = _build(["--no-cache"], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    argv = fake_docker.calls()[-1]
    repo = str(REPO)
    assert argv[0] == "build" and argv[-1] == repo and "--no-cache" in argv
    assert flag_values(argv, "-f") == [f"{repo}/docker/Dockerfile"]
    assert flag_values(argv, "-t") == ["gocam-unwinder-sae"]
    assert set(flag_values(argv, "--build-arg")) == {"MINERVA_REF=dev", f"MINERVA_COMMIT={SHA}"}
    assert fake_git.calls() == [["ls-remote", "https://github.com/geneontology/minerva.git",
                                 "refs/heads/dev"]]


def test_build_image_honours_minerva_ref(tmp_path, fake_docker, fake_git):
    env = dict(fake_docker.env, MINERVA_REF="master",
               FAKE_LS_REMOTE=f"{SHA}\trefs/heads/master")
    r = _build([], cwd=tmp_path, env=env)
    assert r.returncode == 0, r.stderr
    assert fake_git.calls() == [["ls-remote", "https://github.com/geneontology/minerva.git",
                                 "refs/heads/master"]]
    argv = fake_docker.calls()[-1]
    assert set(flag_values(argv, "--build-arg")) == {"MINERVA_REF=master",
                                                     f"MINERVA_COMMIT={SHA}"}


def test_build_image_fails_when_ref_unknown(tmp_path, fake_docker, fake_git):
    env = dict(fake_docker.env, MINERVA_REF="nope", FAKE_LS_REMOTE="")
    r = _build([], cwd=tmp_path, env=env)
    assert r.returncode != 0
    assert "nope" in r.stderr
    assert fake_docker.calls() == []


def test_build_image_network_setting(tmp_path, fake_docker, fake_git):
    # Hosts whose containers can't reach the network on Docker's bridge (e.g. a
    # firewall that drops forwarded traffic) build with DOCKER_NETWORK=host.
    r = _build([], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    assert flag_values(fake_docker.calls()[-1], "--network") == []
    r = _build([], cwd=tmp_path, env=dict(fake_docker.env, DOCKER_NETWORK="host"))
    assert r.returncode == 0, r.stderr
    assert flag_values(fake_docker.calls()[-1], "--network") == ["host"]


# ------------------------------------------------------------ run_sae.sh

def _models_in_git_repo(tmp_path):
    noctua = tmp_path / "noctua"
    models = noctua / "models"
    models.mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(noctua)], check=True)
    return noctua, models


def _last_run(fake_docker):
    runs = [c for c in fake_docker.calls() if c[:1] == ["run"]]
    assert runs, f"no docker run call: {fake_docker.calls()}"
    return runs[-1]


def test_run_sae_docker_run_args(tmp_path, fake_docker):
    noctua, models = _models_in_git_repo(tmp_path)
    r = run_sae(["noctua/models"], cwd=tmp_path, env=fake_docker.env)  # relative arg
    assert r.returncode == 0, r.stderr
    argv = fake_docker.calls()[-1]
    repo, nr, mr = str(REPO), os.path.realpath(noctua), os.path.realpath(models)
    assert argv[0] == "run" and {"--rm", "--init"} <= set(argv) and "-t" not in argv
    assert flag_values(argv, "--user") == [f"{os.getuid()}:{os.getgid()}"]
    assert flag_values(argv, "-w") == [repo]
    assert sorted(flag_values(argv, "-v")) == sorted([f"{repo}:{repo}", f"{nr}:{nr}:ro"])
    assert {"HOME=/tmp", f"PYTHONPATH={repo}/src"} <= set(flag_values(argv, "-e"))
    assert argv[-3:] == ["gocam-unwinder-sae", "./export_sae_gpads.sh", mr]


def test_run_sae_mounts_models_dir_when_not_git(tmp_path, fake_docker):
    models = tmp_path / "models"
    models.mkdir()
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    repo, mr = str(REPO), os.path.realpath(models)
    assert sorted(flag_values(_last_run(fake_docker), "-v")) == sorted(
        [f"{repo}:{repo}", f"{mr}:{mr}:ro"])


def test_run_sae_models_inside_repo_single_mount(tmp_path, fake_docker):
    models = REPO / "resources" / "test"
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    argv = _last_run(fake_docker)
    assert flag_values(argv, "-v") == [f"{REPO}:{REPO}"]
    assert argv[-1] == os.path.realpath(models)


def test_run_sae_forwards_set_settings_only(tmp_path, fake_docker):
    _, models = _models_in_git_repo(tmp_path)
    env = dict(fake_docker.env, DATE="20991231", SAE_GROUPS="", SAE_PARALLEL="0",
               MINERVA_CLI_DIR="/host/minerva", MINERVA_BRANCH="main")
    r = run_sae([str(models)], cwd=tmp_path, env=env)
    assert r.returncode == 0, r.stderr
    e = flag_values(_last_run(fake_docker), "-e")
    assert "DATE=20991231" in e and "SAE_GROUPS=" in e and "SAE_PARALLEL=0" in e
    assert not any(v.startswith(("ALLOWED_EXTRA_GROUPS", "MINERVA_CLI_DIR", "MINERVA_BRANCH"))
                   for v in e)


def test_run_sae_mounts_skip_list_outside_repo(tmp_path, fake_docker):
    _, models = _models_in_git_repo(tmp_path)
    skip = tmp_path / "skip.txt"
    skip.write_text("x.ttl\n")
    r = run_sae([str(models)], cwd=tmp_path, env=dict(fake_docker.env, SKIP_LIST=str(skip)))
    assert r.returncode == 0, r.stderr
    argv = _last_run(fake_docker)
    assert f"{skip}:{skip}:ro" in flag_values(argv, "-v")
    assert f"SKIP_LIST={skip}" in flag_values(argv, "-e")


def test_run_sae_rejects_missing_skip_list(tmp_path, fake_docker):
    _, models = _models_in_git_repo(tmp_path)
    absent = tmp_path / "absent.txt"
    r = run_sae([str(models)], cwd=tmp_path, env=dict(fake_docker.env, SKIP_LIST=str(absent)))
    assert r.returncode != 0
    assert "absent.txt" in r.stderr
    assert not [c for c in fake_docker.calls() if c[:1] == ["run"]]
    assert not absent.exists()


def test_run_sae_does_not_forward_lego_journal(tmp_path, fake_docker):
    # The Makefile sets LEGO_JOURNAL with `:=`, so make ignores it from the
    # environment; forwarding or mounting it would only mislead (and /x.jnl would
    # mount / read-write).
    noctua, models = _models_in_git_repo(tmp_path)
    (tmp_path / "lego").mkdir()
    journal = tmp_path / "lego" / "blazegraph-lego.jnl"
    r = run_sae([str(models)], cwd=tmp_path,
                env=dict(fake_docker.env, LEGO_JOURNAL=str(journal)))
    assert r.returncode == 0, r.stderr
    argv = _last_run(fake_docker)
    nr = os.path.realpath(noctua)
    assert sorted(flag_values(argv, "-v")) == sorted([f"{REPO}:{REPO}", f"{nr}:{nr}:ro"])
    assert not any(v.startswith("LEGO_JOURNAL") for v in flag_values(argv, "-e"))


def test_run_sae_without_terminal_survives_hangup(tmp_path, fake_docker):
    # nohup / no terminal: docker's signal proxy would re-enable SIGHUP and kill
    # the container when the session drops, so it is turned off.
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    assert "--sig-proxy=false" in _last_run(fake_docker)


def test_run_sae_with_terminal_keeps_signal_proxy(tmp_path, fake_docker):
    # At a terminal, Ctrl-C must reach the container: keep docker's signal proxy.
    import pty
    _, models = _models_in_git_repo(tmp_path)
    master, slave = pty.openpty()
    try:
        r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env, stdin=slave)
    finally:
        os.close(slave)
        os.close(master)
    assert r.returncode == 0, r.stderr
    assert "--sig-proxy=false" not in _last_run(fake_docker)


def test_run_sae_signals_reach_whole_pipeline(tmp_path, fake_docker):
    # docker-init (tini) signals only its child (the script's bash); make, python
    # and java would keep running after Ctrl-C or `docker stop` without this.
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    assert "TINI_KILL_PROCESS_GROUP=1" in flag_values(_last_run(fake_docker), "-e")


def test_run_sae_container_is_found_by_label(tmp_path, fake_docker):
    # The stop command in the docs finds the container by this label. An image filter
    # (`ancestor=`) misses a container whose image was rebuilt after it started.
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    assert flag_values(_last_run(fake_docker), "--label") == ["gocam-unwinder-sae"]


def test_run_sae_finds_git_top_level_without_git_dash_c(tmp_path, fake_docker, fake_git):
    noctua = tmp_path / "noctua"
    models = noctua / "models"
    models.mkdir(parents=True)
    r = run_sae([str(models)], cwd=tmp_path,
                env=dict(fake_git.env, FAKE_TOPLEVEL=str(noctua)))
    assert r.returncode == 0, r.stderr
    nr = os.path.realpath(noctua)
    assert f"{nr}:{nr}:ro" in flag_values(_last_run(fake_docker), "-v")


def test_run_sae_defaults_date_on_host(tmp_path, fake_docker):
    # The container's clock is UTC; the host's date decides target_<DATE>/.
    import datetime
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    today = datetime.date.today().strftime("%Y%m%d")
    assert f"DATE={today}" in flag_values(_last_run(fake_docker), "-e")


def test_run_sae_under_sudo_runs_as_invoking_user(tmp_path, fake_docker):
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path,
                env=dict(fake_docker.env, SUDO_UID="4321", SUDO_GID="8765"))
    assert r.returncode == 0, r.stderr
    assert flag_values(_last_run(fake_docker), "--user") == ["4321:8765"]


def test_run_sae_requires_models_dir(tmp_path, fake_docker):
    r = run_sae([], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode != 0
    assert "usage" in r.stderr.lower()
    assert fake_docker.calls() == []


def test_run_sae_rejects_missing_models_dir(tmp_path, fake_docker):
    r = run_sae([str(tmp_path / "nope")], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode != 0
    assert "not found" in r.stderr
    assert fake_docker.calls() == []


def test_run_sae_refuses_rebuild_minerva(tmp_path, fake_docker):
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path, env=dict(fake_docker.env, REBUILD_MINERVA="1"))
    assert r.returncode != 0
    assert "build_image.sh" in r.stderr
    assert fake_docker.calls() == []


def test_run_sae_builds_missing_image(tmp_path, fake_docker, fake_git):
    models = tmp_path / "models"
    models.mkdir()
    r = run_sae([str(models)], cwd=tmp_path, env=dict(fake_docker.env, FAKE_IMAGE_MISSING="1"))
    assert r.returncode == 0, r.stderr
    assert [c[0] for c in fake_docker.calls()] == ["image", "build", "run"]


def test_run_sae_network_setting(tmp_path, fake_docker):
    _, models = _models_in_git_repo(tmp_path)
    r = run_sae([str(models)], cwd=tmp_path, env=fake_docker.env)
    assert r.returncode == 0, r.stderr
    assert flag_values(_last_run(fake_docker), "--network") == []
    r = run_sae([str(models)], cwd=tmp_path, env=dict(fake_docker.env, DOCKER_NETWORK="host"))
    assert r.returncode == 0, r.stderr
    argv = _last_run(fake_docker)
    assert flag_values(argv, "--network") == ["host"]
    assert not any(v.startswith("DOCKER_NETWORK") for v in flag_values(argv, "-e"))


def test_run_sae_builds_missing_image_on_same_network(tmp_path, fake_docker, fake_git):
    models = tmp_path / "models"
    models.mkdir()
    r = run_sae([str(models)], cwd=tmp_path,
                env=dict(fake_docker.env, FAKE_IMAGE_MISSING="1", DOCKER_NETWORK="host"))
    assert r.returncode == 0, r.stderr
    build, run = [c for c in fake_docker.calls() if c[0] in ("build", "run")]
    assert flag_values(build, "--network") == ["host"]
    assert flag_values(run, "--network") == ["host"]
