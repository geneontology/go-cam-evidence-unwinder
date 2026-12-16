"""Tests for `make non_std`: a standalone report-only pass that never builds
models_split and is skipped when its reports are up to date.

`make` runs against the real Makefile with PYTHON pointed at a fake interpreter
that logs its argv and writes the report files the Makefile asks for, so no
ontology is loaded and nothing is written outside tmp_path.
"""
import json
import os
import subprocess
import sys
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
DATE = "20990101"

# Logs its full argv (argv[0] is this script, argv[1] the .py the Makefile runs),
# writes the stats and criteria reports, then fails if FAKE_FAIL=1 -- before the
# remainders report, which gocam_ttl.py also writes last.
FAKEPY = """#!{exe}
import json, os, sys
with open({log!r}, "a") as f:
    f.write(json.dumps(sys.argv) + "\\n")
def path_after(flag):
    return sys.argv[sys.argv.index(flag) + 1] if flag in sys.argv else None
for flag in ("--report-file", "--criteria-fail-report", "--title-changes-report"):
    if path_after(flag):
        with open(path_after(flag), "w") as f:
            f.write("report\\n")
if os.environ.get("FAKE_FAIL") == "1":
    sys.exit(1)
if path_after("--remainders-report"):
    with open(path_after("--remainders-report"), "w") as f:
        f.write("remainders\\n")
"""

# Env vars that would change what make does if inherited from the caller.
_SCRUBBED = ("REFERENCE_ONLY_EVIDENCE", "SKIP_LIST", "FAKE_FAIL",
             "MAKEFLAGS", "MFLAGS", "MAKELEVEL")


class Mk:
    def __init__(self, tmp_path):
        self.tmp = tmp_path
        self.out = tmp_path / "out"
        self.log = tmp_path / "calls.jsonl"
        self.inputs = {}
        for var, name in (("GO_ONTOLOGY", "go.json"), ("RO_ONTOLOGY", "ro.owl"),
                          ("GROUPS_YAML", "groups.yaml")):
            p = tmp_path / name
            p.write_text("")
            old = p.stat().st_mtime - 1000
            os.utime(p, (old, old))
            self.inputs[var] = str(p)
        (tmp_path / "models").mkdir()
        self.fakepy = tmp_path / "fakepy"
        self.fakepy.write_text(FAKEPY.format(exe=sys.executable, log=str(self.log)))
        self.fakepy.chmod(0o755)

    def make(self, env=None, **make_vars):
        cmd = ["make", "-C", str(REPO), "-s", "non_std",
               f"PYTHON={self.fakepy}", f"DATE={DATE}", f"TARGET_DIR={self.out}",
               f"MODELS_DIR={self.tmp / 'models'}"]
        cmd += [f"{k}={v}" for k, v in self.inputs.items()]
        cmd += [f"{k}={v}" for k, v in make_vars.items()]
        run_env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
        run_env.update(env or {})
        result = subprocess.run(cmd, env=run_env, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True)
        self._age_outputs()
        return result

    def _age_outputs(self):
        # Stand-in for time passing between runs: shift every output 10 s into
        # the past (keeping their order), so a marker rewritten by the next run is
        # strictly newer even where make compares whole-second timestamps.
        if not self.out.exists():
            return
        for p in self.out.rglob("*"):
            t = p.stat().st_mtime - 10
            os.utime(p, (t, t))

    def calls(self):
        if not self.log.exists():
            return []
        return [json.loads(line) for line in self.log.read_text().splitlines()]


@pytest.fixture
def mk(tmp_path):
    return Mk(tmp_path)


def test_non_std_runs_report_only_pass(mk, tmp_path):
    r = mk.make()
    assert r.returncode == 0, r.stderr
    [argv] = mk.calls()
    assert argv[1].endswith("src/gocam_unwinder/gocam_ttl.py")
    assert {"--report-file", "--criteria-fail-report", "--remainders-report"} <= set(argv)
    assert not {"--split-evidence", "--output-dir", "--date-change-report",
                "--reference-only-evidence"} & set(argv)
    assert not (tmp_path / "out" / "models_split").exists()
    assert (tmp_path / "out" / f"remainders_report_{DATE}.log").exists()
    assert argv[argv.index("--title-changes-report") + 1] == str(tmp_path / "out" / "title_changes.tsv")


def test_non_std_reruns_for_folder_without_title_changes(mk, tmp_path):
    # A target folder written before the title-changes report existed has a marker
    # without it; the pass must rerun so title_changes.tsv gets written.
    assert mk.make().returncode == 0
    marker = tmp_path / "out" / ".non_std_mode"
    old = [l for l in marker.read_text().splitlines() if not l.startswith("title_changes=")]
    marker.write_text("\n".join(old) + "\n")
    t = marker.stat().st_mtime - 10
    os.utime(marker, (t, t))
    (tmp_path / "out" / "title_changes.tsv").unlink()
    r = mk.make()
    assert r.returncode == 0, r.stderr
    assert len(mk.calls()) == 2
    assert (tmp_path / "out" / "title_changes.tsv").exists()


def test_non_std_skips_when_up_to_date(mk):
    assert mk.make().returncode == 0
    assert mk.make().returncode == 0
    assert len(mk.calls()) == 1


def test_non_std_reruns_when_reference_only_toggled(mk):
    for make_vars in ({}, {"REFERENCE_ONLY_EVIDENCE": "1"},
                      {"REFERENCE_ONLY_EVIDENCE": "1"}, {}):
        r = mk.make(**make_vars)
        assert r.returncode == 0, r.stderr
    flags = ["--reference-only-evidence" in c for c in mk.calls()]
    assert flags == [False, True, False]


def test_non_std_reruns_when_skip_list_changes(mk, tmp_path):
    a, b = tmp_path / "a.txt", tmp_path / "b.txt"
    a.write_text("")
    b.write_text("")
    assert mk.make(SKIP_LIST=str(a)).returncode == 0
    assert mk.make(SKIP_LIST=str(b)).returncode == 0
    assert len(mk.calls()) == 2


def test_non_std_reruns_after_failed_pass(mk):
    # pipefail must surface the interpreter's failure through `| tee`.
    assert mk.make(env={"FAKE_FAIL": "1"}).returncode != 0
    r = mk.make()
    assert r.returncode == 0, r.stderr
    assert len(mk.calls()) == 2


def test_python_env_var_does_not_change_recipes():
    # An exported PYTHON (e.g. for node-gyp) must not change what any recipe runs;
    # only `make PYTHON=...` on the command line overrides it.
    env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
    env["PYTHON"] = "python2.7"
    r = subprocess.run(["make", "-C", str(REPO), "-s", "print-PYTHON"], env=env,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == "python3"
