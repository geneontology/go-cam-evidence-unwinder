"""Tests for collect_sae_reports.sh: target_<DATE>/reports/ and its SUMMARY.txt.

The run folder is pointed into tmp_path with SAE_TARGET_DIR.
"""
import os
import re
import subprocess
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parent.parent
SCRIPT = REPO / "collect_sae_reports.sh"
DATE = "20990101"

_SCRUBBED = ("DATE", "SAE_TARGET_DIR", "MAKEFLAGS", "MFLAGS", "MAKELEVEL")


def _tsv(path, rows):
    path.write_text("".join("\t".join(r) + "\n" for r in rows))


class Run:
    def __init__(self, tmp):
        self.out = tmp / "out"
        self.out.mkdir()
        self.reports = self.out / "reports"
        self.env = {k: v for k, v in os.environ.items() if k not in _SCRUBBED}
        self.env.update(DATE=DATE, SAE_TARGET_DIR=str(self.out))

    def step1(self, finished=True):
        _tsv(self.out / f"noctua_models_graph_counts_{DATE}.tsv",
             [["Model ID", "Title"], ["gomodel:a", "A"], ["gomodel:b", "B"], ["gomodel:c", "C"],
              ["gomodel:d", "D"]])
        (self.out / f"sae_model_ids_{DATE}.txt").write_text("a\nb\nc\n")
        _tsv(self.out / f"sae_excluded_{DATE}.tsv", [["Model ID", "Reason"], ["d", "no_sae_group"]])
        (self.out / f"sae_gpad_missing_{DATE}.txt").write_text("")
        (self.out / f"sae_gpad_header_only_{DATE}.txt").write_text("c\n")
        (self.out / "gpad_sae").mkdir()
        for m in "abc":
            (self.out / "gpad_sae" / f"{m}.gpad").write_text("!gpad-version: 2.0\n")
        prov = ["date=" + DATE, "started=2099-01-01T01:00:00+0000", "models_dir=/data/noctua-models/models",
                "models_commit=abc123", "models_branch=master", "models_ttl_count=5",
                "minerva_branch=dev", "minerva_commit=def456", "unwinder_commit=0a1b2c"]
        if finished:
            prov.append("finished=2099-01-01T03:00:00+0000")
        (self.out / "sae_gpad_export_provenance.txt").write_text("\n".join(prov) + "\n")

    def step2(self):
        _tsv(self.out / f"gocamgen_results_{DATE}.tsv",
             [["Model ID", "Status", "Annotations", "Detail"], ["a", "converted", "2", ""],
              ["b", "failed", "1", "why"], ["c", "no_annotations", "0", ""]])
        (self.out / "gocamgen_provenance.txt").write_text(
            "ontobio_branch=gocamgen-annotation-editor-sae\nontobio_commit=fedcba\n"
            "finished=2099-01-01T04:00:00+0000\n")

    def run(self, **env):
        return subprocess.run([str(SCRIPT)], cwd=self.out.parent, env=dict(self.env, **env),
                              stdin=subprocess.DEVNULL, capture_output=True, text=True)

    def summary(self):
        return (self.reports / "SUMMARY.txt").read_text()

    def count(self, label):
        """The number SUMMARY.txt shows after a label."""
        m = re.search(re.escape(label) + r"\s+(\S+)", self.summary())
        assert m, f"{label!r} not in SUMMARY.txt:\n{self.summary()}"
        return m.group(1)


@pytest.fixture
def run(tmp_path):
    return Run(tmp_path)


def test_after_step_1_only(run):
    run.step1()
    r = run.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert (run.reports / f"sae_model_ids_{DATE}.txt").read_text() == "a\nb\nc\n"
    assert run.count("Models in the stats report:") == "4"
    assert run.count("Selected for re-ingest:") == "3"
    assert run.count("Not selected:") == "1"
    assert run.count("Selected, GPAD exported (gpad_sae/):") == "3"
    assert run.count("Selected, GPAD without annotations:") == "1"
    assert "Step 1, reports and GPAD export: finished 2099-01-01T03:00:00+0000" in run.summary()
    assert "Step 2, GPAD -> TTL (ontobio gocamgen): not run" in run.summary()
    assert "/data/noctua-models/models @ abc123 (master)" in run.summary()
    assert "ontobio:        (step 2 not run yet)" in run.summary()
    assert not (run.reports / f"gocamgen_results_{DATE}.tsv").exists()
    assert "reports/" in r.stdout


def test_after_step_2(run):
    run.step1()
    run.step2()
    r = run.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert run.count("converted (models_sae/, goes to noctua-models):") == "1"
    assert run.count("failed (not used):") == "1"
    assert run.count("no_annotations (not used):") == "1"
    assert run.count("incomplete (models_sae_incomplete/, not used):") == "0"
    assert "gocamgen-annotation-editor-sae @ fedcba" in run.summary()
    assert "Step 3, branch + commit in noctua-models: not run: ./commit_sae_models.sh" in run.summary()
    assert (run.reports / f"gocamgen_results_{DATE}.tsv").exists()
    # Every copied file is described.
    assert f"gocamgen_results_{DATE}.tsv\n      Step 2." in run.summary()


def test_unfinished_step_1_is_flagged(run):
    run.step1(finished=False)
    assert run.run().returncode == 0
    assert "Step 1, reports and GPAD export: NOT FINISHED" in run.summary()


def test_rerun_drops_copies_of_reports_that_are_gone_and_keeps_pr_body(run):
    run.step1()
    run.step2()
    assert run.run().returncode == 0
    (run.reports / "pr_body.md").write_text("PR text\n")
    (run.out / f"gocamgen_results_{DATE}.tsv").unlink()

    assert run.run().returncode == 0

    assert not (run.reports / f"gocamgen_results_{DATE}.tsv").exists()
    assert (run.reports / "pr_body.md").read_text() == "PR text\n"
    assert "pr_body.md" in run.summary()


def test_shows_round_trip_counts_and_commit(run):
    run.step1()
    run.step2()
    _tsv(run.out / f"gpad_roundtrip_diff_{DATE}.tsv",
         [["Model ID", "Status"], ["a", "identical"], ["x", "different"], ["y", "different"]])
    with open(run.out / "gocamgen_provenance.txt", "a") as f:
        f.write("committed_branch=sae-reingest-20990101\ncommitted_commit=77aa88\n")
    assert run.run().returncode == 0
    assert run.count("identical:") == "1"
    assert run.count("different:") == "2"
    assert "branch sae-reingest-20990101 @ 77aa88" in run.summary()


def test_fails_without_run_folder(run):
    r = run.run(DATE="20990102", SAE_TARGET_DIR=f"{run.out}/nope")
    assert r.returncode != 0
    assert "no run folder" in r.stderr
