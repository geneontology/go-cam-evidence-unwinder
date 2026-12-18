"""Tests for gocamgen_sae_models.sh (issue #30, GPAD -> TTL step), with a fake python
standing in for ontobio's `validate.py gpads2gocams` (see sae_fakes.py)."""
import datetime
import json

import pytest

from sae_fakes import DATE, Run, git, read_tsv


@pytest.fixture
def run(tmp_path):
    return Run(tmp_path)


def test_converts_and_writes_outputs(run):
    r = run.gocamgen(FAKE_PLAN="m_b=failed,m_c=incomplete")
    assert r.returncode == 0, r.stdout + r.stderr
    assert run.names("models_sae") == ["m_a.ttl"]
    assert run.names("models_sae_incomplete") == ["m_c.ttl"]
    assert run.names("models_sae.tmp") is None
    assert read_tsv(run.out / f"gocamgen_failures_{DATE}.tsv") == [
        ["Model ID", "Status", "Annotations", "Detail"],
        ["m_b", "failed", "1", "why m_b"], ["m_c", "incomplete", "1", "why m_c"]]
    assert len(read_tsv(run.out / f"gocamgen_results_{DATE}.tsv")) == 4
    prov = (run.out / "gocamgen_provenance.txt").read_text()
    for line in ("converted=1", "incomplete=1", "failed=1", "no_annotations=0", "gpads=3", "jobs=3",
                 f"models_commit={run.commit}", f"ontobio_dir={run.ontobio.resolve()}"):
        assert line in prov.splitlines()
    assert "finished=" in prov
    assert "converted (models_sae/, goes to noctua-models):" in (run.out / "reports" / "SUMMARY.txt").read_text()
    # Says what to run next, for this DATE.
    assert f"DATE={DATE}" in r.stdout and "commit_sae_models.sh" in r.stdout
    # The log ends with every filter so far, this step's included.
    assert (run.out / "reports" / "FILTERS.txt").read_text().strip() in r.stdout
    assert "Filter 4. GPAD -> TTL (ontobio gocamgen)." in r.stdout


def test_passes_run_paths_to_ontobio(run):
    assert run.gocamgen().returncode == 0
    call = json.loads(run.args_log.read_text().splitlines()[0])
    argv = call["argv"]

    def after(flag):
        return argv[argv.index(flag) + 1]

    assert argv[0] == f"{run.ontobio.resolve()}/bin/validate.py"
    assert after("--gpad_dir") == f"{run.out}/gpad_sae"
    assert after("--model_annotations_dir") == str(run.models.resolve())
    assert after("--target") == f"{run.out}/models_sae.tmp"
    assert after("--incomplete_dir") == f"{run.out}/models_sae_incomplete"
    assert after("--report") == f"{run.out}/gocamgen_results_{DATE}.tsv"
    assert after("--jobs") == "3"
    assert [argv[i + 1] for i, a in enumerate(argv) if a == "-o"] == [
        f"{run.out}/go_current.json", f"{run.out}/ro_current.json"]
    # The checkout's ontobio wins over an installed one.
    assert call["PYTHONPATH"].split(":")[0] == str(run.ontobio.resolve())


DEFAULT_COMMENT = "Model derived from GPAD output as part of standard annotation/GO-CAM splitting. {}."


def _model_comment_args(run):
    """Values of --model_comment in the one call made to ontobio ([] if the flag is absent)."""
    (line,) = run.args_log.read_text().splitlines()
    argv = json.loads(line)["argv"]
    return [argv[i + 1] for i, a in enumerate(argv) if a == "--model_comment"]


def test_adds_a_dated_comment_to_every_model(run):
    r = run.gocamgen(MODEL_COMMENT_DATE="2026-12-21")
    assert r.returncode == 0, r.stdout + r.stderr
    comment = DEFAULT_COMMENT.format("2026-12-21")
    assert _model_comment_args(run) == [comment]
    assert f"model_comment={comment}" in (run.out / "gocamgen_provenance.txt").read_text().splitlines()
    assert comment in r.stdout


def test_model_comment_date_defaults_to_today(run):
    before = datetime.date.today()
    assert run.gocamgen().returncode == 0
    after = datetime.date.today()
    assert _model_comment_args(run)[0] in {DEFAULT_COMMENT.format(d.isoformat()) for d in (before, after)}


def test_model_comment_text_can_be_replaced(run):
    assert run.gocamgen(MODEL_COMMENT="Re-ingested for the annotation editor").returncode == 0
    assert _model_comment_args(run) == ["Re-ingested for the annotation editor"]


def test_empty_model_comment_adds_none(run):
    # ... and then an ontobio without the option is fine too
    (run.ontobio / "bin" / "validate.py").write_text("def gpads2gocams():\n    pass\n")
    r = run.gocamgen(MODEL_COMMENT="")
    assert r.returncode == 0, r.stdout + r.stderr
    assert _model_comment_args(run) == []
    assert "model_comment=" in (run.out / "gocamgen_provenance.txt").read_text().splitlines()


@pytest.mark.parametrize("bad", ["21/12/2026", "20261221", "2026-12-21\nx"])
def test_refuses_bad_model_comment_date(run, bad):
    r = run.gocamgen(MODEL_COMMENT_DATE=bad)
    assert r.returncode != 0
    assert "MODEL_COMMENT_DATE" in r.stderr
    assert not run.args_log.exists()


def test_refuses_multi_line_model_comment(run):
    r = run.gocamgen(MODEL_COMMENT="one\ntwo")
    assert r.returncode != 0
    assert "MODEL_COMMENT" in r.stderr
    assert not run.args_log.exists()


def test_refuses_ontobio_without_model_comment_option(run):
    (run.ontobio / "bin" / "validate.py").write_text("def gpads2gocams():\n    pass\n")
    r = run.gocamgen()
    assert r.returncode != 0
    assert "--model_comment" in r.stderr and "pull" in r.stderr
    assert not run.args_log.exists()


def test_terminal_gets_progress_not_warnings_and_log_gets_all(run):
    r = run.gocamgen()
    assert "3/3 models" in r.stdout and "Done: fake" in r.stdout
    assert "per-annotation warning" not in r.stdout
    assert "per-annotation warning" in (run.out / "gocamgen.log").read_text()


def test_refuses_unfinished_export(tmp_path):
    run = Run(tmp_path, finished=False)
    r = run.gocamgen()
    assert r.returncode != 0
    assert "did not finish" in r.stderr
    assert not run.args_log.exists()
    assert run.names("models_sae") is None


def test_refuses_when_noctua_models_moved(run):
    (run.models / "m_a.ttl").write_text("changed upstream\n")
    git(run.noctua, "commit", "-q", "-am", "moved")
    r = run.gocamgen()
    assert r.returncode != 0
    assert "ALLOW_MODELS_MOVED" in r.stderr
    assert not run.args_log.exists()

    r = run.gocamgen(ALLOW_MODELS_MOVED="1")
    assert r.returncode == 0, r.stdout + r.stderr
    assert run.names("models_sae") == ["m_a.ttl", "m_b.ttl", "m_c.ttl"]


def test_refuses_ontobio_without_batch_command(run):
    (run.ontobio / "bin" / "validate.py").write_text("def gpad2gocams():\n    pass\n")
    r = run.gocamgen()
    assert r.returncode != 0
    assert "gpads2gocams" in r.stderr and "gocamgen-annotation-editor-sae" in r.stderr


def test_missing_ontobio_says_how_to_get_it(run):
    r = run.gocamgen(ONTOBIO_DIR=str(run.tmp / "nope"))
    assert r.returncode != 0
    assert "git clone" in r.stderr


def test_ttls_not_matching_results_keep_previous_models_sae(run):
    assert run.gocamgen().returncode == 0
    r = run.gocamgen(FAKE_STRAY_TTL="1")
    assert r.returncode != 0
    assert "do not match" in r.stderr
    # The earlier, checked output is still there; the unchecked one is kept aside.
    assert run.names("models_sae") == ["m_a.ttl", "m_b.ttl", "m_c.ttl"]
    assert "stray.ttl" in run.names("models_sae.tmp")


def test_failed_conversion_does_not_update_models_sae(run):
    r = run.gocamgen(FAKE_EXIT="1", FAKE_PLAN="m_a=failed,m_b=failed,m_c=failed")
    assert r.returncode != 0
    assert "gocamgen.log" in r.stderr
    assert run.names("models_sae") is None
    assert not (run.out / "gocamgen_provenance.txt").exists()


def test_rerun_replaces_models_sae(run):
    assert run.gocamgen().returncode == 0
    r = run.gocamgen(FAKE_PLAN="m_a=no_annotations")
    assert r.returncode == 0, r.stdout + r.stderr
    assert run.names("models_sae") == ["m_b.ttl", "m_c.ttl"]


def test_rerun_removes_the_qc_reports_of_the_models_it_replaces(run):
    assert run.gocamgen().returncode == 0
    stale = [run.out / f"models_sae_qc_{DATE}.tsv", run.out / f"models_sae_qc_rows_{DATE}.tsv"]
    for path in stale:
        path.write_text("about the previous models_sae\n")
        (run.out / "reports" / path.name).write_text("copy\n")
    assert run.gocamgen().returncode == 0
    assert not any(path.exists() for path in stale)
    assert not any((run.out / "reports" / path.name).exists() for path in stale)


def test_default_date_is_newest_finished_run(tmp_path):
    """Without DATE, the newest target_*/ whose export finished is used."""
    import os
    import shutil
    import subprocess
    from sae_fakes import REPO

    run = Run(tmp_path)
    # A copy of the scripts whose repo dir is tmp, so target_*/ folders live there.
    repo = tmp_path / "repo"
    repo.mkdir()
    for name in ("gocamgen_sae_models.sh", "sae_common.sh", "collect_sae_reports.sh"):
        shutil.copy(REPO / name, repo / name)
    old, new, unfinished = repo / "target_20990101", repo / "target_20990102", repo / "target_20990103"
    for d in (old, new, unfinished):
        shutil.copytree(run.out, d)
    prov = "sae_gpad_export_provenance.txt"
    (unfinished / prov).write_text((unfinished / prov).read_text().replace("finished=", "x="))
    os.utime(old / prov, (1000, 1000))
    os.utime(new / prov, (2000, 2000))
    os.utime(unfinished / prov, (3000, 3000))
    env = {k: v for k, v in run.env.items() if k not in ("DATE", "SAE_TARGET_DIR")}

    r = subprocess.run([str(repo / "gocamgen_sae_models.sh")], cwd=tmp_path, env=env,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True)

    assert r.returncode == 0, r.stdout + r.stderr
    assert "DATE=20990102" in r.stdout
    assert (new / "models_sae").is_dir() and not (old / "models_sae").exists()
    assert (new / "gocamgen_results_20990102.tsv").exists()


def test_many_distinct_failure_reasons_do_not_break_the_summary(run):
    """The "most common reasons" list is cut to 5 lines; cutting a long list must not fail the step."""
    for i in range(4000):
        (run.out / "gpad_sae" / f"x_{i:05d}.gpad").write_text("!gpad-version: 2.0\nline\n")
    r = run.gocamgen(FAKE_DEFAULT_STATUS="failed", FAKE_PLAN="m_a=converted")
    assert r.returncode == 0, r.stderr[-2000:]
    assert run.names("models_sae") == ["m_a.ttl"]
    assert "commit_sae_models.sh" in r.stdout


def test_records_which_export_it_converted(run):
    assert run.gocamgen().returncode == 0
    prov = (run.out / "gocamgen_provenance.txt").read_text().splitlines()
    assert "export_finished=2099-01-01T03:00:00+0000" in prov


def test_missing_ontology_is_downloaded_into_the_run_folder(tmp_path):
    """Without SAE_TARGET_DIR (the operator's case) the paths are target_<DATE>/ in the repo."""
    import os
    import shutil
    import subprocess
    from sae_fakes import REPO, exe

    run = Run(tmp_path)
    repo = tmp_path / "repo"
    repo.mkdir()
    for name in ("gocamgen_sae_models.sh", "sae_common.sh", "collect_sae_reports.sh", "Makefile"):
        shutil.copy(REPO / name, repo / name)
    target = repo / f"target_{DATE}"
    shutil.copytree(run.out, target)
    (target / "ro_current.json").unlink()
    bindir = tmp_path / "bin"
    bindir.mkdir()
    exe(bindir / "wget", "#!/bin/sh\nwhile [ $# -gt 1 ]; do [ \"$1\" = -O ] && out=$2; shift; done\necho '{}' > \"$out\"\n")
    env = {k: v for k, v in run.env.items() if k != "SAE_TARGET_DIR"}
    env["PATH"] = f"{bindir}{os.pathsep}{env['PATH']}"

    r = subprocess.run([str(repo / "gocamgen_sae_models.sh")], cwd=tmp_path, env=env,
                       stdin=subprocess.DEVNULL, capture_output=True, text=True)

    assert r.returncode == 0, r.stdout + r.stderr
    assert (target / "ro_current.json").read_text() == "{}\n"
    assert (target / "models_sae").is_dir()
