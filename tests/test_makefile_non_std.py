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
for flag in ("--report-file", "--criteria-fail-report", "--title-changes-report",
             "--skipped-models-report"):
    if path_after(flag):
        with open(path_after(flag), "w") as f:
            f.write("report\\n")
if os.environ.get("FAKE_FAIL") == "1":
    sys.exit(1)
if path_after("--remainders-report"):
    with open(path_after("--remainders-report"), "w") as f:
        f.write("remainders\\n")
"""

# Stands in for wget in the ontology download rules: logs [url, -O path], writes
# the -O file, and with FAKE_WGET_FAIL=1 leaves a partial file and fails (as wget
# does when a download breaks off).
FAKEWGET = """#!{exe}
import json, os, sys
args = sys.argv[1:]
out = args[args.index("-O") + 1]
url = next(a for a in args if a.startswith("http"))
with open({log!r}, "a") as f:
    f.write(json.dumps([url, out]) + "\\n")
fail = os.environ.get("FAKE_WGET_FAIL") == "1"
with open(out, "w") as f:
    f.write("partial" if fail else "downloaded")
sys.exit(4 if fail else 0)
"""

GO_URL = "https://current.geneontology.org/ontology/go.json"
RO_URL = "http://purl.obolibrary.org/obo/ro.owl"
GROUPS_URL = "https://raw.githubusercontent.com/geneontology/go-site/master/metadata/groups.yaml"

# Env vars that would change what make does if inherited from the caller.
_SCRUBBED = ("REFERENCE_ONLY_EVIDENCE", "SKIP_LIST", "FAKE_FAIL", "FAKE_WGET_FAIL",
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
        self.bin = tmp_path / "bin"
        self.bin.mkdir()
        self.wget_log = tmp_path / "wget.jsonl"
        fakewget = self.bin / "wget"
        fakewget.write_text(FAKEWGET.format(exe=sys.executable, log=str(self.wget_log)))
        fakewget.chmod(0o755)

    def make(self, env=None, ontologies=True, **make_vars):
        """ontologies=False leaves GO_ONTOLOGY/RO_ONTOLOGY/GROUPS_YAML at their
        Makefile defaults, so make downloads them with the fake wget."""
        cmd = ["make", "-C", str(REPO), "-s", "non_std",
               f"PYTHON={self.fakepy}", f"DATE={DATE}", f"TARGET_DIR={self.out}",
               f"MODELS_DIR={self.tmp / 'models'}"]
        if ontologies:
            cmd += [f"{k}={v}" for k, v in self.inputs.items()]
        cmd += [f"{k}={v}" for k, v in make_vars.items()]
        run_env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
        run_env["PATH"] = f"{self.bin}{os.pathsep}{run_env.get('PATH', '')}"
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

    def downloads(self):
        if not self.wget_log.exists():
            return []
        return [json.loads(line) for line in self.wget_log.read_text().splitlines()]


@pytest.fixture
def mk(tmp_path):
    return Mk(tmp_path)


def test_non_std_runs_report_only_pass(mk, tmp_path):
    r = mk.make()
    assert r.returncode == 0, r.stderr
    [argv] = mk.calls()
    assert argv[1].endswith("src/gocam_unwinder/gocam_ttl.py")
    assert {"--report-file", "--criteria-fail-report", "--remainders-report"} <= set(argv)
    assert not {"--split-evidence", "--output-dir", "--date-change-report"} & set(argv)
    assert "--reference-only-evidence" in argv       # on unless switched off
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


def test_non_std_writes_the_skipped_models_report(mk, tmp_path):
    r = mk.make()
    assert r.returncode == 0, r.stderr
    [argv] = mk.calls()
    assert argv[argv.index("--skipped-models-report") + 1] == str(
        tmp_path / "out" / f"report_pass_skipped_{DATE}.tsv")
    # The file-name prefixes the pass skips, also readable from the Makefile.
    assert [argv[i + 1] for i, a in enumerate(argv) if a == "--skip-prefix"] == [
        "SYNGO", "R-HSA", "YeastPathways"]
    printed = subprocess.run(["make", "-C", str(REPO), "-s", "--no-print-directory", "print-SKIP_PREFIXES"],
                             capture_output=True, text=True, check=True).stdout.strip()
    assert printed == "SYNGO R-HSA YeastPathways"


def test_non_std_reruns_for_folder_without_skipped_models_report(mk, tmp_path):
    # A folder whose report pass ran before the skipped-models report existed: the
    # pass must rerun so the file gets written.
    assert mk.make().returncode == 0
    marker = tmp_path / "out" / ".non_std_mode"
    old = [l for l in marker.read_text().splitlines()
           if not l.startswith(("skipped_models=", "skip_prefixes="))]
    assert len(old) < len(marker.read_text().splitlines())
    marker.write_text("\n".join(old) + "\n")
    t = marker.stat().st_mtime - 10
    os.utime(marker, (t, t))
    (tmp_path / "out" / f"report_pass_skipped_{DATE}.tsv").unlink()
    r = mk.make()
    assert r.returncode == 0, r.stderr
    assert len(mk.calls()) == 2
    assert (tmp_path / "out" / f"report_pass_skipped_{DATE}.tsv").exists()


def test_non_std_skips_when_up_to_date(mk):
    assert mk.make().returncode == 0
    assert mk.make().returncode == 0
    assert len(mk.calls()) == 1


def test_non_std_reruns_when_reference_only_toggled(mk):
    # On is the default, so an explicit 1 after a default run changes nothing.
    for make_vars in ({}, {"REFERENCE_ONLY_EVIDENCE": "1"}, {"REFERENCE_ONLY_EVIDENCE": "0"},
                      {"REFERENCE_ONLY_EVIDENCE": "0"}, {}):
        r = mk.make(**make_vars)
        assert r.returncode == 0, r.stderr
    flags = ["--reference-only-evidence" in c for c in mk.calls()]
    assert flags == [True, False, True]


@pytest.mark.parametrize("how", ["make_var", "env"])
@pytest.mark.parametrize("value", ["0", ""])
def test_reference_only_is_switched_off_with_0_or_empty(mk, tmp_path, how, value):
    r = (mk.make(REFERENCE_ONLY_EVIDENCE=value) if how == "make_var"
         else mk.make(env={"REFERENCE_ONLY_EVIDENCE": value}))
    assert r.returncode == 0, r.stderr
    [argv] = mk.calls()
    assert "--reference-only-evidence" not in argv
    marker = (tmp_path / "out" / ".non_std_mode").read_text().splitlines()
    assert "reference_only_evidence=0" in marker


def test_reference_only_mode_is_printable(mk):
    # 1 or 0, whatever spelling switched it; export_sae_gpads.sh records this value.
    def printed(*args, **env):
        run_env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
        run_env.update(env)
        return subprocess.run(["make", "-C", str(REPO), "-s", "--no-print-directory",
                               "print-REFERENCE_ONLY", *args], env=run_env,
                              capture_output=True, text=True, check=True).stdout.strip()
    assert printed() == "1"
    assert printed("REFERENCE_ONLY_EVIDENCE=1") == "1"
    assert printed("REFERENCE_ONLY_EVIDENCE=0") == "0"
    assert printed("REFERENCE_ONLY_EVIDENCE=") == "0"
    assert printed(REFERENCE_ONLY_EVIDENCE="0") == "0"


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


def test_non_std_downloads_ontologies_into_target_dir(mk, tmp_path):
    # Each dated run folder gets its own GO, RO and groups.yaml, so its reports sit
    # next to the exact ontologies they were built from.
    out = tmp_path / "out"
    r = mk.make(ontologies=False)
    assert r.returncode == 0, r.stderr
    assert sorted(url for url, _ in mk.downloads()) == sorted([GO_URL, RO_URL, GROUPS_URL])
    for name in ("go_current.json", "ro_current.owl", "groups.yaml"):
        assert (out / name).read_text() == "downloaded"
    assert not list(out.glob("*.tmp"))
    [argv] = mk.calls()
    assert argv[argv.index("-o") + 1] == str(out / "go_current.json")
    assert argv[argv.index("-r") + 1] == str(out / "ro_current.owl")
    assert argv[argv.index("--groups-yaml") + 1] == str(out / "groups.yaml")
    # A same-day re-run reuses the folder's copies (and skips the up-to-date pass).
    assert mk.make(ontologies=False).returncode == 0
    assert len(mk.downloads()) == 3
    assert len(mk.calls()) == 1


def test_failed_download_leaves_no_ontology_file(mk, tmp_path):
    # A broken-off download must not leave a file make treats as up to date.
    r = mk.make(env={"FAKE_WGET_FAIL": "1"}, ontologies=False)
    assert r.returncode != 0
    assert not (tmp_path / "out" / "go_current.json").exists()
    assert mk.calls() == []
    r = mk.make(ontologies=False)
    assert r.returncode == 0, r.stderr
    assert (tmp_path / "out" / "go_current.json").read_text() == "downloaded"
    assert len(mk.calls()) == 1


def test_lego_journal_stays_in_target():
    # Only the small inputs move into the dated folder; the large ontology journal
    # stays shared in target/.
    env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}

    def var(name):
        r = subprocess.run(["make", "-C", str(REPO), "-s", f"print-{name}", f"DATE={DATE}"],
                           env=env, stdin=subprocess.DEVNULL, capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
        return r.stdout.strip()

    assert var("LEGO_JOURNAL") == "target/blazegraph-lego.jnl"
    assert var("GO_ONTOLOGY") == f"target_{DATE}/go_current.json"
    assert var("RO_ONTOLOGY") == f"target_{DATE}/ro_current.owl"
    assert var("GROUPS_YAML") == f"target_{DATE}/groups.yaml"


def test_python_env_var_does_not_change_recipes():
    # An exported PYTHON (e.g. for node-gyp) must not change what any recipe runs;
    # only `make PYTHON=...` on the command line overrides it.
    env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
    env["PYTHON"] = "python2.7"
    r = subprocess.run(["make", "-C", str(REPO), "-s", "print-PYTHON"], env=env,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == "python3"
