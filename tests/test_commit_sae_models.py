"""Tests for commit_sae_models.sh (issue #30): branch + commit of the regenerated
models in a noctua-models checkout. Real git, in tmp_path repos (see sae_fakes.py)."""
import pytest

from sae_fakes import DATE, Run, git

BRANCH = f"sae-reingest-{DATE}"


class Committed(Run):
    """A run whose GPAD -> TTL step finished: m_a and m_b converted, m_c failed."""

    def __init__(self, tmp, **gocamgen_env):
        super().__init__(tmp)
        r = self.gocamgen(FAKE_PLAN="m_c=failed", **gocamgen_env)
        assert r.returncode == 0, r.stdout + r.stderr

    def commit_step(self, *args, **env):
        return self.script("commit_sae_models.sh", *args, **env)

    def state(self):
        """What a refused run must leave unchanged."""
        return (git(self.noctua, "rev-parse", "HEAD"),
                git(self.noctua, "rev-parse", "--abbrev-ref", "HEAD"),
                git(self.noctua, "branch", "--list"),
                git(self.noctua, "status", "--porcelain"),
                {p.name: p.read_text() for p in self.models.iterdir()})


@pytest.fixture
def run(tmp_path):
    return Committed(tmp_path)


def test_commits_converted_models_on_new_branch(run):
    r = run.commit_step()
    assert r.returncode == 0, r.stdout + r.stderr

    assert git(run.noctua, "rev-parse", "--abbrev-ref", "HEAD") == BRANCH
    assert git(run.noctua, "rev-parse", "HEAD~1") == run.commit            # exactly one commit
    assert git(run.noctua, "rev-parse", "master") == run.commit            # master untouched
    assert git(run.noctua, "status", "--porcelain") == ""
    changed = git(run.noctua, "diff", "--name-only", "master", BRANCH).splitlines()
    assert changed == ["models/m_a.ttl", "models/m_b.ttl"]
    assert (run.models / "m_a.ttl").read_text() == "new m_a\n"
    assert (run.models / "m_c.ttl").read_text() == "original m_c\n"        # failed: kept
    assert (run.models / "m_other.ttl").read_text() == "original m_other\n"

    message = git(run.noctua, "log", "-1", "--format=%B")
    assert message.splitlines()[0] == "Regenerate 2 standard-annotation (SAE) models from GPAD"
    assert "geneontology/go-cam-evidence-unwinder#30" in message
    assert f"noctua-models:            {run.commit}" in message
    assert "conversion failed:                  1" in message

    new_commit = git(run.noctua, "rev-parse", "HEAD")
    prov = (run.out / "gocamgen_provenance.txt").read_text().splitlines()
    assert f"committed_branch={BRANCH}" in prov and f"committed_commit={new_commit}" in prov
    assert "Regenerated (replaced here):          2" in (run.out / "reports" / "pr_body.md").read_text()
    assert f"branch {BRANCH} @ {new_commit}" in (run.out / "reports" / "SUMMARY.txt").read_text()
    # Tells the operator how to publish; does not do it.
    assert f"push -u origin {BRANCH}" in r.stdout and "gh pr create --base master" in r.stdout
    assert "Nothing was pushed" in r.stdout


def test_commit_message_and_pr_body_quote_the_model_comment(tmp_path):
    comment = "Model derived from GPAD output as part of standard annotation/GO-CAM splitting. 2026-12-21."
    run = Committed(tmp_path, MODEL_COMMENT_DATE="2026-12-21")
    r = run.commit_step()
    assert r.returncode == 0, r.stdout + r.stderr
    quoted = f'Each regenerated model also has this comment added:\n"{comment}"'
    assert quoted in git(run.noctua, "log", "-1", "--format=%B")
    assert quoted in (run.out / "reports" / "pr_body.md").read_text()


def test_commit_message_without_model_comment_does_not_mention_one(tmp_path):
    run = Committed(tmp_path, MODEL_COMMENT="")
    r = run.commit_step()
    assert r.returncode == 0, r.stdout + r.stderr
    assert "comment added" not in git(run.noctua, "log", "-1", "--format=%B")


def test_dry_run_changes_nothing(run):
    before = run.state()
    r = run.commit_step("--dry-run")
    assert r.returncode == 0, r.stdout + r.stderr
    assert "Regenerate 2 standard-annotation (SAE) models from GPAD" in r.stdout
    assert run.state() == before
    assert "committed_branch" not in (run.out / "gocamgen_provenance.txt").read_text()


def test_refuses_when_noctua_models_moved(run):
    (run.models / "m_other.ttl").write_text("changed upstream\n")
    git(run.noctua, "commit", "-q", "-am", "moved")
    before = run.state()

    r = run.commit_step()

    assert r.returncode != 0
    assert "ALLOW_MODELS_MOVED" in r.stderr
    # Names the commit to go back to (the branch name would be a no-op after a pull).
    assert f"checkout {run.commit}" in r.stderr
    assert run.state() == before


@pytest.mark.parametrize("change", ["modified", "untracked", "staged"])
def test_refuses_uncommitted_changes_under_models(run, change):
    if change == "untracked":
        (run.models / "new_model.ttl").write_text("x\n")
    else:
        (run.models / "m_other.ttl").write_text("local edit\n")
        if change == "staged":
            git(run.noctua, "add", "models/m_other.ttl")
    before = run.state()

    r = run.commit_step()

    assert r.returncode != 0
    assert "uncommitted or untracked" in r.stderr
    assert run.state() == before


def test_changes_outside_models_are_left_alone(run):
    (run.noctua / "README.md").write_text("local note\n")
    r = run.commit_step()
    assert r.returncode == 0, r.stdout + r.stderr
    assert git(run.noctua, "status", "--porcelain") == "M README.md"
    assert git(run.noctua, "diff", "--name-only", "master", BRANCH).splitlines() == [
        "models/m_a.ttl", "models/m_b.ttl"]


def test_refuses_existing_branch(run):
    git(run.noctua, "branch", BRANCH)
    before = run.state()
    r = run.commit_step()
    assert r.returncode != 0
    assert "already exists" in r.stderr
    assert run.state() == before

    r = run.commit_step(BRANCH="another-name")
    assert r.returncode == 0, r.stdout + r.stderr
    assert git(run.noctua, "rev-parse", "--abbrev-ref", "HEAD") == "another-name"


def test_refuses_ttl_without_existing_model(run):
    (run.out / "models_sae" / "brand_new.ttl").write_text("x\n")
    before = run.state()
    r = run.commit_step()
    assert r.returncode != 0
    assert "brand_new.ttl" in r.stderr and "only replaces existing models" in r.stderr
    assert run.state() == before


def test_refuses_second_commit_of_same_run(run):
    assert run.commit_step().returncode == 0
    git(run.noctua, "checkout", "-q", "master")
    r = run.commit_step(BRANCH="again")
    assert r.returncode != 0
    assert "already committed" in r.stderr and BRANCH in r.stderr


def test_refuses_before_gocamgen_finished(tmp_path):
    run = Run(tmp_path)                      # export only
    r = run.script("commit_sae_models.sh")
    assert r.returncode != 0
    assert "gocamgen_sae_models.sh" in r.stderr


def test_failed_commit_puts_checkout_back(run):
    # A pre-commit hook that rejects the commit: the script must undo its changes.
    hook = run.noctua / ".git" / "hooks" / "pre-commit"
    hook.parent.mkdir(exist_ok=True)
    hook.write_text("#!/bin/sh\necho 'hook says no' >&2\nexit 1\n")
    hook.chmod(0o755)
    before = run.state()

    r = run.commit_step()

    assert r.returncode != 0
    assert run.state() == before
    assert "committed_branch" not in (run.out / "gocamgen_provenance.txt").read_text()


def test_nothing_to_commit_when_models_identical(run):
    for m in ("m_a", "m_b"):
        (run.out / "models_sae" / f"{m}.ttl").write_text(f"original {m}\n")
    before = run.state()
    r = run.commit_step()
    assert r.returncode != 0
    assert "nothing to commit" in r.stderr
    assert run.state() == before


def test_rejects_unknown_argument(run):
    r = run.commit_step("--push")
    assert r.returncode != 0
    assert "usage" in r.stderr


def test_refuses_changes_staged_outside_models(run):
    """`git commit` takes the whole index: a file staged elsewhere must not ride along."""
    (run.noctua / "README.md").write_text("local note\n")
    git(run.noctua, "add", "README.md")
    before = run.state()

    r = run.commit_step()

    assert r.returncode != 0
    assert "staged" in r.stderr and "README.md" in r.stderr
    assert run.state() == before


def test_refuses_when_export_was_rerun_after_gocamgen(run):
    """models_sae/ from an earlier export of the same DATE must not be committed."""
    prov = run.out / "sae_gpad_export_provenance.txt"
    prov.write_text(prov.read_text().replace("finished=2099-01-01T03:00:00", "finished=2099-01-01T09:00:00"))
    before = run.state()

    r = run.commit_step()

    assert r.returncode != 0
    assert "gocamgen_sae_models.sh" in r.stderr and "again" in r.stderr
    assert run.state() == before


def test_export_from_detached_head_targets_master(run):
    prov = run.out / "sae_gpad_export_provenance.txt"
    prov.write_text(prov.read_text().replace("models_branch=master", "models_branch=HEAD"))
    r = run.commit_step()
    assert r.returncode == 0, r.stdout + r.stderr
    assert "gh pr create --base master" in r.stdout
