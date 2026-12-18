"""Tests for export_sae_gpads.sh, run end to end against the real Makefile.

Nothing heavy runs and nothing is written outside tmp_path:
  * MAKEFLAGS points the Makefile's paths (TARGET_DIR, the ontology inputs, the lego
    journal) into tmp_path and PYTHON at a fake that writes the reports from fixtures.
    GNU make treats variables in MAKEFLAGS like command-line ones, so they reach every
    make call the script makes.
  * MINERVA_CLI_DIR is a fake minerva checkout on `dev` whose bin/minerva-cli.sh
    writes an empty journal and one GPAD 2.0 file per model.
  * A fake `java` on PATH satisfies the script's check.
"""
import os
import subprocess
import sys
import time
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "export_sae_gpads.sh"
DATE = "20990101"

STATS_HEADER = ["Model ID", "Title", "Standard Annotations", "Non-Standard Annotations",
                "MF-causal->MF Edges", "Model State", "Groups"]
STATS_ROWS = [
    ["gomodel:m_sel1", "Selected one", "3", "0", "0", "production", "MGI"],
    ["gomodel:m_sel2", "Paper PMID:1", "1", "1", "0", "production", "ZFIN|GO Central"],
    ["gomodel:m_exc", "Excluded", "1", "0", "0", "production", "FlyBase"],
]
TITLE_CHANGES = [
    ["Model ID", "Title", "Original Title", "Change"],
    ["gomodel:m_sel2", "Paper PMID:1", r"Paper\nPMID:1", "flattened"],
    ["gomodel:m_exc", "Excluded", "Excluded", "kept"],
    ["gomodel:m_exc", "Excluded", "Other title", "dropped"],
]

# Stands in for python3 running gocam_ttl.py: copies the fixture reports to the paths
# the Makefile passes. The remainders report is written last, as gocam_ttl.py does.
FAKEPY = """#!{exe}
import os, shutil, sys
def path_after(flag):
    return sys.argv[sys.argv.index(flag) + 1] if flag in sys.argv else None
if os.environ.get("FAKE_REPORT_FAIL"):
    sys.exit("fake gocam_ttl.py: boom")
if os.environ.get("FAKE_REPORT_HANG"):          # write our pid there, then run "for an hour"
    import time
    with open(os.environ["FAKE_REPORT_HANG"], "w") as f:
        f.write(str(os.getpid()))
    time.sleep(60)
shutil.copy(os.environ["FAKE_STATS"], path_after("--report-file"))
open(path_after("--criteria-fail-report"), "w").close()
if os.environ.get("FAKE_TITLE_CHANGES") and path_after("--title-changes-report"):
    shutil.copy(os.environ["FAKE_TITLE_CHANGES"], path_after("--title-changes-report"))
if path_after("--skipped-models-report"):
    with open(path_after("--skipped-models-report"), "w") as f:
        f.write("Model ID\\tReason\\tDetail\\ngomodel:SYNGO_9\\tskip_prefix\\tSYNGO\\n")
open(path_after("--remainders-report"), "w").close()
"""

FAKE_MINERVA = """#!{exe}
import os, sys
a = sys.argv[1:]
def after(flag):
    return a[a.index(flag) + 1]
if os.environ.get("FAKE_MINERVA_FAIL_AFTER"):   # fail once that file exists
    import time
    for _ in range(100):
        if os.path.exists(os.environ["FAKE_MINERVA_FAIL_AFTER"]):
            break
        time.sleep(0.1)
    sys.exit("fake minerva: boom")
if "--import-owl-models" in a:
    open(after("-j"), "w").close()
elif "--lego-to-gpad-sparql" in a:
    for name in os.listdir(os.environ["FAKE_MODELS_DIR"]):
        if name.endswith(".ttl"):
            with open(os.path.join(after("--gpad-output"), name[:-4] + ".gpad"), "w") as f:
                f.write("!gpad-version: 2.0\\nMGI\\tMGI:1\\tenables\\tGO:0003674\\n")
"""

# Settings that would change what the script or make does if inherited.
_SCRUBBED = ("DATE", "SAE_GROUPS", "ALLOWED_EXTRA_GROUPS", "MF_CAUSAL_EXEMPT_GROUPS",
             "MINERVA_CLI_DIR", "MINERVA_BRANCH", "MINERVA_CLI_MEMORY", "REBUILD_MINERVA",
             "ALLOW_STALE_MINERVA", "REFERENCE_ONLY_EVIDENCE", "SKIP_LIST", "LEGO_JOURNAL",
             "MAKEFLAGS", "MFLAGS", "MAKELEVEL", "FAKE_TITLE_CHANGES", "FAKE_REPORT_FAIL",
             "FAKE_REPORT_HANG", "FAKE_MINERVA_FAIL_AFTER",
             "SAE_PARALLEL")


def _exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


def _tsv(path, rows):
    path.write_text("".join("\t".join(r) + "\n" for r in rows))


def _read_tsv(path):
    return [line.split("\t") for line in path.read_text().splitlines()]


class Sae:
    def __init__(self, tmp):
        self.out = tmp / "out"
        models = tmp / "models"
        models.mkdir()
        for row in STATS_ROWS:
            (models / (row[0].split(":")[1] + ".ttl")).write_text("")

        inputs = {}
        for var, name in (("GO_ONTOLOGY", "go.json"), ("RO_ONTOLOGY", "ro.owl"),
                          ("RO_JSON", "ro.json"),
                          ("GROUPS_YAML", "groups.yaml"), ("LEGO_JOURNAL", "lego.jnl")):
            (tmp / name).write_text("")
            inputs[var] = str(tmp / name)

        fakepy = tmp / "fakepy"
        _exe(fakepy, FAKEPY.format(exe=sys.executable))
        _tsv(tmp / "stats.tsv", [STATS_HEADER] + STATS_ROWS)
        _tsv(tmp / "title_changes.tsv", TITLE_CHANGES)

        minerva = tmp / "minerva"
        cli = minerva / "minerva-cli"
        (cli / "bin").mkdir(parents=True)
        _exe(cli / "bin" / "minerva-cli.sh", FAKE_MINERVA.format(exe=sys.executable))
        git_env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.org",
                       GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.org")
        for cmd in (["init", "-q"], ["checkout", "-q", "-b", "dev"],
                    ["add", "minerva-cli/bin/minerva-cli.sh"],
                    ["-c", "commit.gpgsign=false", "commit", "-q", "-m", "fake"]):
            subprocess.run(["git", "-C", str(minerva), *cmd], env=git_env, check=True)
        jar = cli / "bin" / "minerva-cli.jar"
        jar.write_text("")
        later = time.time() + 100            # newer than the commit
        os.utime(jar, (later, later))

        bindir = tmp / "bin"
        bindir.mkdir()
        _exe(bindir / "java", "#!/bin/sh\nexit 0\n")

        self.env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
        self.env.update(
            DATE=DATE, MINERVA_CLI_DIR=str(cli), PATH=f"{bindir}{os.pathsep}{os.environ['PATH']}",
            MAKEFLAGS=" ".join([f"TARGET_DIR={self.out}", f"PYTHON={fakepy}"]
                               + [f"{k}={v}" for k, v in inputs.items()]),
            FAKE_STATS=str(tmp / "stats.tsv"), FAKE_TITLE_CHANGES=str(tmp / "title_changes.tsv"),
            FAKE_MODELS_DIR=str(models))
        self.models = models

    def run(self, **env):
        return subprocess.run([str(SCRIPT), str(self.models)], cwd=self.out.parent,
                              env=dict(self.env, **env), stdin=subprocess.DEVNULL,
                              capture_output=True, text=True)


@pytest.fixture
def sae(tmp_path):
    return Sae(tmp_path)


def test_writes_title_lookup_for_selected_models(sae):
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    # IDs without the gomodel: prefix, matching the <id>.gpad files in gpad_sae/.
    assert _read_tsv(sae.out / "sae_model_titles.tsv") == [
        ["Model ID", "Title"], ["m_sel1", "Selected one"], ["m_sel2", "Paper PMID:1"]]
    assert sorted(p.name for p in (sae.out / "gpad_sae").iterdir()) == ["m_sel1.gpad",
                                                                       "m_sel2.gpad"]


def test_writes_title_changes_for_selected_models(sae):
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert _read_tsv(sae.out / "sae_model_title_changes.tsv") == [
        ["Model ID", "Title", "Original Title", "Change"],
        ["m_sel2", "Paper PMID:1", r"Paper\nPMID:1", "flattened"]]
    assert (sae.out / "title_changes.tsv").exists()      # the full-corpus log stays
    assert "sae_model_title_changes.tsv" in r.stdout


def test_selection_reads_the_causal_column_not_mf_mf_edges(sae, tmp_path):
    """The stats report also has "MF->MF Edges" (every MF -> MF link, any relation).
    The selection keeps using "MF-causal->MF Edges": a model with 0 causal links is
    selected whatever its MF->MF count, one with causal links is excluded."""
    header = STATS_HEADER[:5] + ["MF->MF Edges"] + STATS_HEADER[5:]
    _tsv(tmp_path / "stats.tsv", [
        header,
        ["gomodel:m_sel1", "Selected one", "3", "0", "0", "5", "production", "MGI"],
        ["gomodel:m_sel2", "Paper PMID:1", "1", "1", "0", "0", "production", "ZFIN|GO Central"],
        ["gomodel:m_exc", "Excluded", "1", "0", "2", "2", "production", "MGI"],
    ])
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert (sae.out / f"sae_model_ids_{DATE}.txt").read_text().split() == ["m_sel1", "m_sel2"]
    assert _read_tsv(sae.out / f"sae_excluded_{DATE}.tsv")[1:] == [
        ["m_exc", "Excluded", "MGI", "production", "2", "mf_causal_nonzero"]]


def test_fails_without_title_changes_report(sae):
    r = sae.run(FAKE_TITLE_CHANGES="")
    assert r.returncode != 0
    assert "title_changes.tsv" in r.stderr


def test_report_pass_runs_in_background_by_default(sae):
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert (sae.out / "non_std_pass.log").exists()
    assert "in the background" in r.stdout
    assert (sae.out / f"noctua_models_graph_counts_{DATE}.tsv").exists()


def test_sae_parallel_0_runs_steps_in_turn(sae):
    r = sae.run(SAE_PARALLEL="0")
    assert r.returncode == 0, r.stdout + r.stderr
    assert not (sae.out / "non_std_pass.log").exists()
    assert sorted(p.name for p in (sae.out / "gpad_sae").iterdir()) == ["m_sel1.gpad",
                                                                       "m_sel2.gpad"]


@pytest.mark.parametrize("parallel", ["1", "0"])
def test_failed_report_pass_fails_the_run(sae, parallel):
    r = sae.run(FAKE_REPORT_FAIL="1", SAE_PARALLEL=parallel)
    assert r.returncode != 0
    assert not (sae.out / "gpad_sae").exists()
    if parallel == "1":
        # Says where the background pass's output went, and shows its last lines.
        assert "non_std_pass.log" in r.stderr
        assert "fake gocam_ttl.py: boom" in r.stderr


def test_background_report_pass_is_stopped_when_the_run_fails(sae, tmp_path):
    """A failed export must not leave the (hour-long) report pass running."""
    import signal
    import time

    pidfile = tmp_path / "report.pid"
    r = sae.run(FAKE_REPORT_HANG=str(pidfile), FAKE_MINERVA_FAIL_AFTER=str(pidfile))
    assert r.returncode != 0
    pid = int(pidfile.read_text())
    try:
        for _ in range(30):
            try:
                os.kill(pid, 0)
            except ProcessLookupError:
                break
            time.sleep(0.1)
        else:
            pytest.fail("the report pass is still running after the script exited")
    finally:
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass


def test_run_ends_with_reports_folder_and_next_step(sae):
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    summary = (sae.out / "reports" / "SUMMARY.txt").read_text()
    assert "Selected for re-ingest:" in summary
    assert (sae.out / "reports" / f"sae_models_{DATE}.tsv").exists()
    assert "gocamgen_sae_models.sh" in r.stdout


def test_run_logs_every_filter(sae):
    """The filters of the whole run -- the report pass's skips and the selection's
    rules, with counts -- are in reports/FILTERS.txt and printed at the end."""
    (sae.models / "SYNGO_9.ttl").write_text("")
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    filters = (sae.out / "reports" / "FILTERS.txt").read_text()
    assert "file name starts with SYNGO" in filters and "group_not_allowed" in filters
    assert "FlyBase" in filters                      # m_exc's group, the one not allowed
    assert filters.strip() in r.stdout
    prov = (sae.out / "sae_gpad_export_provenance.txt").read_text().splitlines()
    assert "skip_prefixes=SYNGO R-HSA YeastPathways" in prov
    assert (sae.out / "reports" / f"report_pass_skipped_{DATE}.tsv").exists()


def _reference_only(sae):
    prov = (sae.out / "sae_gpad_export_provenance.txt").read_text().splitlines()
    marker = (sae.out / ".non_std_mode").read_text().splitlines()
    [in_prov] = [l for l in prov if l.startswith("reference_only_evidence=")]
    [in_marker] = [l for l in marker if l.startswith("reference_only_evidence=")]
    return in_prov, in_marker


def test_reference_only_evidence_is_on_by_default(sae):
    r = sae.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert _reference_only(sae) == ("reference_only_evidence=1", "reference_only_evidence=1")
    assert "Evidence compared by reference only: yes" in r.stdout


@pytest.mark.parametrize("value", ["0", ""])
def test_reference_only_evidence_can_be_switched_off(sae, value):
    r = sae.run(REFERENCE_ONLY_EVIDENCE=value)
    assert r.returncode == 0, r.stdout + r.stderr
    assert _reference_only(sae) == ("reference_only_evidence=0", "reference_only_evidence=0")
    assert "Evidence compared by reference only: no" in r.stdout
