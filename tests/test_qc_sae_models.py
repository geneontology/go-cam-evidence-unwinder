"""Tests for qc_sae_models.sh (issue #30, QC step): noctua-models' QC queries
(sparql/*.rq) run over the regenerated models of a run folder, with the real
model_qc.py and small real TTLs (see qc_fakes.py)."""
import shutil
import sys

import pytest

from qc_fakes import DISCONNECTED, QUERIES, REIFIED, model_ttl
from sae_fakes import DATE, Run, read_tsv


def make_run(tmp_path, queries=True, **gocamgen_env):
    """A run folder after the GPAD -> TTL step, its models_sae/ holding real TTLs."""
    run = Run(tmp_path)
    r = run.gocamgen(**gocamgen_env)
    assert r.returncode == 0, r.stdout + r.stderr
    for name in run.names("models_sae"):
        (run.out / "models_sae" / name).write_text(model_ttl(name[:-4]))
    if queries:
        shutil.copytree(QUERIES, run.noctua / "sparql")
    run.env["PYTHON"] = sys.executable          # the fake python was for gocamgen
    return run


@pytest.fixture
def run(tmp_path):
    return make_run(tmp_path)


def qc(run, **env):
    return run.script("qc_sae_models.sh", **env)


def report(run):
    return read_tsv(run.out / f"models_sae_qc_{DATE}.tsv")


def details(run):
    return read_tsv(run.out / f"models_sae_qc_rows_{DATE}.tsv")


def test_clean_models(run):
    r = qc(run)
    assert r.returncode == 0, r.stdout + r.stderr
    assert report(run) == [["Model ID", "Status", DISCONNECTED, REIFIED]] + \
        [[m, "clean", "0", "0"] for m in Run.MODELS]
    assert details(run) == [["Model ID", "Query", "Result"]]
    assert "3 clean, 0 rows, 0 error" in r.stdout
    assert str(run.noctua.resolve() / "sparql") in r.stdout       # where the queries came from
    assert (run.out / "reports" / f"models_sae_qc_{DATE}.tsv").exists()
    assert "QC queries" in (run.out / "reports" / "SUMMARY.txt").read_text()


def test_models_with_result_rows_are_reported_and_do_not_fail_the_step(run):
    (run.out / "models_sae" / "m_b.ttl").write_text(model_ttl("m_b", disconnected=1, reified_twice=True))
    r = qc(run)
    assert r.returncode == 0, r.stdout + r.stderr
    assert report(run)[1:] == [["m_a", "clean", "0", "0"], ["m_b", "rows", "1", "1"], ["m_c", "clean", "0", "0"]]
    assert [row[:2] for row in details(run)[1:]] == [["m_b", DISCONNECTED], ["m_b", REIFIED]]
    assert "2 clean, 1 rows, 0 error" in r.stdout
    assert f"models_sae_qc_rows_{DATE}.tsv" in r.stdout          # where to look


def test_checks_the_converted_models_only(tmp_path):
    run = make_run(tmp_path, FAKE_PLAN="m_a=no_annotations")
    r = qc(run)
    assert r.returncode == 0, r.stdout + r.stderr
    assert [row[0] for row in report(run)[1:]] == ["m_b", "m_c"]


def test_queries_folder_can_be_set(run, tmp_path):
    other = tmp_path / "my-queries"
    other.mkdir()
    shutil.copy(QUERIES / REIFIED, other / REIFIED)
    r = qc(run, QC_QUERIES_DIR=str(other))
    assert r.returncode == 0, r.stdout + r.stderr
    assert report(run)[0] == ["Model ID", "Status", REIFIED]


def test_fails_without_queries(tmp_path):
    run = make_run(tmp_path, queries=False)
    r = qc(run)
    assert r.returncode != 0
    assert "sparql" in r.stderr and "QC_QUERIES_DIR" in r.stderr
    assert not (run.out / f"models_sae_qc_{DATE}.tsv").exists()


def test_needs_the_gocamgen_step(tmp_path):
    run = Run(tmp_path)
    r = qc(run)
    assert r.returncode != 0
    assert "gocamgen_sae_models.sh" in r.stderr


def test_refuses_bad_jobs(run):
    r = qc(run, JOBS="many")
    assert r.returncode != 0
    assert "JOBS" in r.stderr


def test_rejects_arguments(run):
    r = run.script("qc_sae_models.sh", "extra")
    assert r.returncode != 0
    assert "usage" in r.stderr
