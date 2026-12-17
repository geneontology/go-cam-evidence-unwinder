# Per-run ontologies in target_YYYYMMDD/ — design

**Why:** reports were built with whatever GO/RO happened to sit in the shared `target/`.
A host whose `target/` was freshly populated got GO 2025-06-01 (the old
`target/go_current.json` rule was pinned) with RO 2026-09, so its 20261215
MF-causal->MF counts differed from this machine's for 317 models (e.g.
696022cd00002259: 0 instead of 5). Each dated run folder should hold the
ontologies its reports were built from.

**Goal:** `GO_ONTOLOGY`, `RO_ONTOLOGY`, `GROUPS_YAML` live in `$(TARGET_DIR)` and are
downloaded on the first run of that date; same-day re-runs reuse them.

**Non-goals:** moving or refreshing `target/blazegraph-lego.jnl` (stays shared — too
large to copy per run, though it can go stale the same way); the tests' pinned
`target/go_20250601.json`; `run_unwinder.sh` (old script, hard-coded `target/` paths);
deleting the now-unused `target/go_current.json`, `ro_current.owl`, `groups.yaml`.

**Approaches:** (1) per-run downloads into `$(TARGET_DIR)` — picked by the user;
(2) keep `target/` and refresh it when older than N days — still one copy shared by
all runs, so a report can't be tied to its ontologies; (3) keep `target/` and record
versions in provenance — records the mismatch instead of preventing it.

**Decisions:**
- File names unchanged: `go_current.json`, `ro_current.owl`, `groups.yaml`.
- Rules are on `$(TARGET_DIR)/<name>`, not on the variables, so overriding
  `GO_ONTOLOGY=...` on the command line never downloads into an arbitrary path
  (a missing override is an error).
- Download to `$@.tmp`, then rename, so a failed `wget` leaves no file make would
  treat as up to date (matters more now that every new date downloads).
- `DATE=<old date>` against a folder from before this change downloads today's
  ontologies into it; accepted.
- GO JSON is 82 MB per folder (~2.5 GB/month of daily runs); accepted.
