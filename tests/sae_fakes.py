"""Shared fixtures for the issue #30 step-script tests: a finished export in a run
folder, a fake ontobio checkout, and a fake python that plays
`validate.py gpads2gocams`."""
import os
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
DATE = "20990101"

# Settings that would change what the scripts do if inherited from the caller's shell.
SCRUBBED = ("DATE", "SAE_TARGET_DIR", "ONTOBIO_DIR", "ONTOBIO_BRANCH", "JOBS", "PYTHON",
            "ALLOW_MODELS_MOVED", "GO_JSON", "RO_JSON", "BRANCH", "MAKEFLAGS", "MFLAGS",
            "MAKELEVEL", "MINERVA_CLI_DIR", "MINERVA_CLI_MEMORY", "FAKE_PLAN", "FAKE_EXIT",
            "FAKE_STRAY_TTL", "FAKE_ARGS_LOG", "FAKE_DEFAULT_STATUS", "PYTHONPATH",
            "MODEL_COMMENT", "MODEL_COMMENT_DATE")

# Stands in for `python3 <ontobio>/bin/validate.py gpads2gocams ...`. FAKE_PLAN is
# "id=status,id=status"; models not named there are converted.
FAKE_PYTHON = """#!{exe}
import json, os, sys
a = sys.argv[1:]
def after(flag):
    return a[a.index(flag) + 1]
if os.environ.get("FAKE_ARGS_LOG"):
    with open(os.environ["FAKE_ARGS_LOG"], "a") as f:
        f.write(json.dumps({{"argv": a, "PYTHONPATH": os.environ.get("PYTHONPATH", "")}}) + "\\n")
assert a[0].endswith("bin/validate.py") and a[1] == "gpads2gocams", a
plan = dict(p.split("=") for p in os.environ.get("FAKE_PLAN", "").split(",") if p)
print("Loading ontologies: fake")
print("WARNING a per-annotation warning that should stay out of the terminal")
rows = []
for name in sorted(os.listdir(after("--gpad_dir"))):
    if not name.endswith(".gpad"):
        continue
    model = name[:-5]
    status = plan.get(model, os.environ.get("FAKE_DEFAULT_STATUS", "converted"))
    if status == "converted":
        open(os.path.join(after("--target"), model + ".ttl"), "w").write("new " + model + "\\n")
    elif status == "incomplete":
        open(os.path.join(after("--incomplete_dir"), model + ".ttl"), "w").write("partial\\n")
    rows.append([model, status, "1", "" if status == "converted" else "why " + model])
if os.environ.get("FAKE_STRAY_TTL"):
    open(os.path.join(after("--target"), "stray.ttl"), "w").write("stray\\n")
with open(after("--report"), "w") as f:
    f.write("Model ID\\tStatus\\tAnnotations\\tDetail\\n")
    for r in rows:
        f.write("\\t".join(r) + "\\n")
print("{{0}}/{{0}} models in 1s: fake".format(len(rows)))
print("Done: fake")
sys.exit(int(os.environ.get("FAKE_EXIT", "0")))
"""

# What the step scripts look for in ontobio's bin/validate.py.
FAKE_VALIDATE_PY = '@click.option("--model_comment")\ndef gpads2gocams():\n    pass\n'

GIT_ENV = dict(GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.org",
               GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.org",
               GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_SYSTEM=os.devnull)


def exe(path, text):
    path.write_text(text)
    path.chmod(0o755)


def git(repo, *args, check=True):
    return subprocess.run(["git", "-C", str(repo), "-c", "commit.gpgsign=false", *args],
                          env=dict(os.environ, **GIT_ENV), check=check,
                          capture_output=True, text=True).stdout.strip()


def read_tsv(path):
    return [line.split("\t") for line in path.read_text().splitlines()]


class Run:
    """A run folder (SAE_TARGET_DIR) holding a finished export of MODELS, whose models
    dir is a git checkout at one commit, plus a fake ontobio checkout."""

    MODELS = ("m_a", "m_b", "m_c")
    UNSELECTED = "m_other"

    def __init__(self, tmp, finished=True):
        self.tmp = tmp
        self.out = tmp / "out"
        self.out.mkdir()
        self.noctua = tmp / "noctua-models"
        self.models = self.noctua / "models"
        self.models.mkdir(parents=True)
        for m in self.MODELS + (self.UNSELECTED,):
            (self.models / f"{m}.ttl").write_text(f"original {m}\n")
        (self.noctua / "README.md").write_text("readme\n")
        git(self.noctua, "init", "-q")
        git(self.noctua, "checkout", "-q", "-b", "master")
        git(self.noctua, "add", ".")
        git(self.noctua, "commit", "-q", "-m", "models")
        self.commit = git(self.noctua, "rev-parse", "HEAD")

        (self.out / "gpad_sae").mkdir()
        for m in self.MODELS:
            (self.out / "gpad_sae" / f"{m}.gpad").write_text("!gpad-version: 2.0\nline\n")
        (self.out / f"sae_model_ids_{DATE}.txt").write_text("".join(f"{m}\n" for m in self.MODELS))
        for name in ("go_current.json", "ro_current.json"):
            (self.out / name).write_text("{}")
        prov = [f"date={DATE}", "started=2099-01-01T01:00:00+0000",
                f"models_dir={self.models.resolve()}", f"models_commit={self.commit}",
                "models_branch=master", "models_ttl_count=4", "minerva_branch=dev",
                "minerva_commit=def456", "unwinder_commit=0a1b2c"]
        if finished:
            prov.append("finished=2099-01-01T03:00:00+0000")
        (self.out / "sae_gpad_export_provenance.txt").write_text("\n".join(prov) + "\n")

        self.ontobio = tmp / "ontobio"
        (self.ontobio / "bin").mkdir(parents=True)
        (self.ontobio / "bin" / "validate.py").write_text(FAKE_VALIDATE_PY)
        self.fakepy = tmp / "fakepy"
        exe(self.fakepy, FAKE_PYTHON.format(exe=sys.executable))
        self.args_log = tmp / "python_args.jsonl"

        self.env = {k: v for k, v in os.environ.items() if k not in SCRUBBED}
        self.env.update(GIT_ENV)
        self.env.update(DATE=DATE, SAE_TARGET_DIR=str(self.out), ONTOBIO_DIR=str(self.ontobio),
                        PYTHON=str(self.fakepy), FAKE_ARGS_LOG=str(self.args_log), JOBS="3")

    def script(self, name, *args, **env):
        return subprocess.run([str(REPO / name), *args], cwd=self.tmp, env=dict(self.env, **env),
                              stdin=subprocess.DEVNULL, capture_output=True, text=True)

    def gocamgen(self, **env):
        return self.script("gocamgen_sae_models.sh", **env)

    def names(self, folder):
        d = self.out / folder
        return sorted(p.name for p in d.iterdir()) if d.exists() else None
