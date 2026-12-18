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

    def filters(self):
        return (self.reports / "FILTERS.txt").read_text()

    def filter_count(self, label):
        """The number FILTERS.txt shows at the end of the line starting with label."""
        m = re.search(r"^\s*(?:= )?" + re.escape(label) + r".*?\s(\S+)$", self.filters(), re.M)
        assert m, f"{label!r} not in FILTERS.txt:\n{self.filters()}"
        return m.group(1)

    def full_step1(self):
        """A step 1 with every filter at work: 12 model files, 5 skipped by the
        report pass, 7 in the stats report, 4 not selected, 3 selected."""
        self.step1()
        _tsv(self.out / f"noctua_models_graph_counts_{DATE}.tsv",
             [["Model ID", "Title"]] + [[f"gomodel:{m}", m.upper()] for m in "abcdefg"])
        _tsv(self.out / f"report_pass_skipped_{DATE}.tsv",
             [["Model ID", "Reason", "Detail"],
              ["gomodel:SYNGO_1", "skip_prefix", "SYNGO"], ["gomodel:SYNGO_2", "skip_prefix", "SYNGO"],
              ["gomodel:R-HSA-1", "skip_prefix", "R-HSA"],
              ["gomodel:x", "skip_list", "/data/true_gocams.txt"],
              ["gomodel:y", "modelstate_delete", ""]])
        _tsv(self.out / f"sae_models_{DATE}.tsv",
             [["Model ID", "Title", "Groups", "Model State", "MF-causal->MF Edges",
               "Standard Annotations", "Non-Standard Annotations", "Selection"],
              ["a", "A", "MGI", "production", "0", "1", "0", "mf_causal_zero"],
              ["b", "B", "MGI", "production", "0", "1", "0", "mf_causal_zero"],
              ["c", "C", "ZFIN|GO Central", "production", "3", "1", "1", "mf_causal_exempt_group"]])
        _tsv(self.out / f"sae_excluded_{DATE}.tsv",
             [["Model ID", "Title", "Groups", "Model State", "MF-causal->MF Edges", "Reason"],
              ["d", "D", "FlyBase|MGI", "production", "0", "group_not_allowed:FlyBase"],
              ["e", "E", "FlyBase|UniProt", "production", "0", "group_not_allowed:FlyBase|UniProt"],
              ["f", "F", "GO Central", "production", "0", "no_sae_group"],
              ["g", "G", "MGI", "production", "2", "mf_causal_nonzero"]])
        with open(self.out / "sae_gpad_export_provenance.txt", "a") as f:
            f.write("models_ttl_count=12\nskip_prefixes=SYNGO R-HSA YeastPathways\n"
                    "skip_list=/data/true_gocams.txt\nsae_groups=MGI,SGD,WB,Xenbase,ZFIN\n"
                    "allowed_extra_groups=GO Central\nmf_causal_exempt_groups=ZFIN\n")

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
    assert ("QC queries of noctua-models (sparql/*.rq) on the regenerated models: "
            "not run (./qc_sae_models.sh, or docker/run_qc.sh)") in run.summary()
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


def test_shows_qc_query_counts(run):
    run.step1()
    run.step2()
    _tsv(run.out / f"models_sae_qc_{DATE}.tsv",
         [["Model ID", "Status", "check-a.rq", "check-b.rq"], ["a", "clean", "0", "0"],
          ["b", "rows", "2", "0"], ["c", "rows", "1", "3"], ["d", "error", "", ""], ["e", "clean", "0", "0"]])
    _tsv(run.out / f"models_sae_qc_rows_{DATE}.tsv", [["Model ID", "Query", "Result"]])
    assert run.run().returncode == 0
    assert "QC queries of noctua-models (sparql/*.rq) on the regenerated models: done" in run.summary()
    assert run.count("clean (no result rows):") == "2"
    assert run.count("rows (noctua-models would open an issue):") == "2"
    assert run.count("error (could not be checked):") == "1"
    assert run.count("check-a.rq") == "2"                  # models with rows, per query
    assert run.count("check-b.rq") == "1"
    assert f"models_sae_qc_rows_{DATE}.tsv\n      QC check." in run.summary()


def test_fails_without_run_folder(run):
    r = run.run(DATE="20990102", SAE_TARGET_DIR=f"{run.out}/nope")
    assert r.returncode != 0
    assert "no run folder" in r.stderr


# ---------------------------------------------------------------- FILTERS.txt
# Every filter of the run in order, with how many models each one stopped.

def test_filters_lists_the_report_pass_skips(run):
    run.full_step1()
    r = run.run()
    assert r.returncode == 0, r.stdout + r.stderr
    assert run.filter_count("Model files (.ttl) in noctua-models") == "12"
    assert run.filter_count("file name starts with SYNGO") == "2"
    assert run.filter_count("file name starts with R-HSA") == "1"
    assert run.filter_count("file name starts with YeastPathways") == "0"    # a rule that stopped nothing
    assert run.filter_count("in SKIP_LIST (/data/true_gocams.txt)") == "1"
    assert run.filter_count('modelstate "delete"') == "1"
    assert run.filter_count("models in the stats report") == "7"
    assert f"report_pass_skipped_{DATE}.tsv" in run.filters()
    assert "unaccounted" not in run.filters()
    assert (run.reports / f"report_pass_skipped_{DATE}.tsv").exists()


def test_filters_lists_the_selection_rules_with_their_settings(run):
    run.full_step1()
    assert run.run().returncode == 0
    text = run.filters()
    # Each group list is spelled out with its members and what it is for.
    assert """    SAE_GROUPS: MGI, SGD, WB, Xenbase, ZFIN
        the groups whose models are re-ingested; a model needs at least one of them
    ALLOWED_EXTRA_GROUPS: GO Central
        may be on a model next to an SAE group; a model with only these is not selected
    MF_CAUSAL_EXEMPT_GROUPS: ZFIN
        a model whose SAE groups are all in this list is selected whatever its MF-causal->MF count
    Any other group on a model excludes it.
""" in text
    assert run.filter_count("a group outside SAE_GROUPS and ALLOWED_EXTRA_GROUPS (group_not_allowed)") == "2"
    # ... broken down by the group that is not allowed (a model can have several)
    assert run.filter_count("FlyBase") == "2"
    assert run.filter_count("UniProt") == "1"
    assert run.filter_count("no SAE group, e.g. only GO Central (no_sae_group)") == "1"
    assert run.filter_count("MF-causal->MF links and no exemption (mf_causal_nonzero)") == "1"
    assert run.filter_count("no group on the model (no_groups)") == "0"
    assert run.filter_count("selected for re-ingest") == "3"
    assert run.filter_count("0 MF-causal->MF links (mf_causal_zero)") == "2"
    assert run.filter_count("exempt group, any MF-causal->MF count (mf_causal_exempt_group)") == "1"
    # ... and the selected models by the groups on them
    assert run.filter_count("ZFIN|GO Central") == "1"
    assert f"sae_excluded_{DATE}.tsv" in text


def test_filters_follows_the_selected_models_through_steps_2_and_3(run):
    run.full_step1()
    run.step2()
    with open(run.out / "gocamgen_provenance.txt", "a") as f:
        f.write("committed_branch=sae-reingest-20990101\ncommitted_commit=77aa88\ncommitted_files=1\n")
    assert run.run().returncode == 0
    assert run.filter_count("no GPAD exported by minerva") == "0"
    assert run.filter_count("GPADs handed to step 2 (gpad_sae/)") == "3"
    assert run.filter_count("GPAD without annotations (no_annotations)") == "1"
    assert run.filter_count("conversion failed (failed)") == "1"
    assert run.filter_count("translated only in part (incomplete)") == "0"
    assert run.filter_count("regenerated models (models_sae/)") == "1"
    assert run.filter_count("model files changed in the commit") == "1"
    assert f"gocamgen_failures_{DATE}.tsv" in run.filters()


def test_filters_says_which_steps_have_not_run(run):
    run.full_step1()
    assert run.run().returncode == 0
    assert "GPAD -> TTL (ontobio gocamgen): not run yet" in run.filters()
    assert "Commit to noctua-models: not run yet" in run.filters()


def test_filters_flags_model_files_it_cannot_account_for(run):
    run.full_step1()
    with open(run.out / "sae_gpad_export_provenance.txt", "a") as f:
        f.write("models_ttl_count=14\n")
    assert run.run().returncode == 0
    assert "2 model files unaccounted for" in run.filters()


def test_filters_without_skipped_models_report_says_so(run):
    """A run folder whose report pass predates report_pass_skipped_<DATE>.tsv."""
    run.full_step1()
    (run.out / f"report_pass_skipped_{DATE}.tsv").unlink()
    assert run.run().returncode == 0
    assert "5 model files are not in the stats report; this run did not record why" in run.filters()


def test_summary_points_to_the_filters_file(run):
    run.full_step1()
    assert run.run().returncode == 0
    assert "FILTERS.txt" in run.summary()


def test_filters_shows_an_empty_group_list_as_none(run):
    run.full_step1()
    with open(run.out / "sae_gpad_export_provenance.txt", "a") as f:
        f.write("allowed_extra_groups=\nmf_causal_exempt_groups=\n")
    assert run.run().returncode == 0
    assert "    ALLOWED_EXTRA_GROUPS: (none)\n" in run.filters()
    assert "    MF_CAUSAL_EXEMPT_GROUPS: (none)\n" in run.filters()
