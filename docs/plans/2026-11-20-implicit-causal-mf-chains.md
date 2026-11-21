# Implicit MF→chemical→MF Causal Chains Implementation Plan

> **For Claude:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Count implicit molecule-mediated causal chains (MF1 ─has_output→ M ←has_input─ MF2) as MF-causal→MF links in the `mf_causal_mf` check and in the `MF-causal->MF Edges` stats column.

**Architecture:** A new builder helper `find_mf_causal_links(annot)` returns every causal MF→MF *link* in an annotation: explicit RO:0002418-family edges (as today) plus implicit chains matched on a shared molecule **individual**. The `mf_causal_mf` check flags the union of the links' edge bnodes and stores the links on the annotation. `compute_model_stats` counts links instead of flagged bnodes.

**Tech Stack:** Python, rdflib, ontobio, pytest

**Spec:** `.specs/2026-11-20-implicit-causal-mf-chains.md` (read it alongside this plan)

**Affected Areas:** standard-annotation filtering (`mf_causal_mf` check), stats report (`MF-causal->MF Edges`), criteria-failure TSV (new rows come through automatically), CLAUDE.md

---

## Context

`6348a65d00001281` reports `MF-causal->MF Edges = 0`. Its activities are linked only through shared chemical individuals (fumarate hydratase ─has_primary_output→ malate ←has_primary_input─ malic enzyme, ×2). gocam-py treats these chains as causal (`IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`). This tool only recognizes RO:0002418-descendant edges. A corpus scan found 926 models / 10,864 chains, none inside a currently-standard annotation, so classification and split output do not change.

## Constraints

- Chain relation pairs = full cross product of upstream {`RO_0002234` has_output, `RO_0004008` has_primary_output} × downstream {`RO_0002233` has_input, `RO_0004009` has_primary_input, `RO_0012000` has_small_molecule_regulator, `RO_0012001` has_small_molecule_activator, `RO_0012002` has_small_molecule_inhibitor} (full OBO PURLs). These are hard-coded IRIs, not derived from RO.
- Molecule matching uses the shared **individual URI** (`edge.target_uri`), never the CHEBI class.
- Exclude self-loops (`MF1 == MF2`).
- MF test for both endpoints is `uri_is_molecular_function(edge.source_type)`, the same test the explicit check uses.
- Implicit detection is **not** RO-gated. Explicit detection stays gated on `self.causal_relations` being non-empty.
- Implicit links are deduplicated on `(MF1 individual, molecule individual, MF2 individual)`. An explicit link is one per edge bnode.
- The column header `MF-causal->MF Edges` and `CHECK_NAMES` stay unchanged.
- Per the user's instructions: no `git commit`, `git add` or unstaging. The user stages and commits manually.

## Out of Scope

- Changing the explicit causal relation set.
- Requiring `enabled_by` on either MF, or resolving `owl:complementOf` NOT-MFs.
- Remainders report, nested-anatomy fixer, evidence splitting.

## Review Focus

1. **Fan-out:** one producer edge feeding several consumers of the same molecule individual counts one link **per consumer**, while the shared output bnode is flagged once. Pinned by subgraph F in Task 1.
2. **One consumer, two downstream relations on the same molecule** (`has_input` + `has_small_molecule_inhibitor`) is still **one** link. Pinned by subgraph E in Task 1.
3. **Untyped / BNode-typed endpoints** (`source_type` None or an `owl:complementOf` bnode) must not crash and are not MFs. Covered by the corpus re-scan in Verification (2,612 real models).
4. **Explicit-only models report exactly what they reported before** (link count == old flagged-bnode count). Pinned by the `5b318d0900000481` regression in Task 2.
5. **`StandardAnnotation` objects that never went through the filter** (default state) must expose an empty `mf_causal_links`, not raise. Pinned in Task 1 (`StandardAnnotation().mf_causal_links == []`).

---

## Tasks

### Task 1: Link detection and the broadened `mf_causal_mf` check

**Files:**
- Create: `resources/test/6348a65d00001281.ttl`, copied verbatim from `/Users/ebertdu/go/noctua-models/models/6348a65d00001281.ttl` (rev `aa4ba62d352a`)
- Create: `resources/test/implicit_causal_chain_example.ttl` (synthetic, see table)
- Modify: `src/gocam_unwinder/gocam_ttl.py`: new `MfCausalLink` near `StandardAnnotationEdge` (~line 263); `StandardAnnotation.__init__` (~line 287); new class constants next to `CAUSALLY_UPSTREAM_OF_OR_WITHIN` (~line 926); new method next to `uri_is_causal_relation` (~line 1044); check at `filter_out_non_std_annotations` (~lines 1735-1745)
- Test: `tests/test_gocam_ttl.py`

**Interfaces:**
- Produces:
  - `@dataclass(frozen=True) class MfCausalLink` with fields `kind: str` (`"explicit"` | `"implicit"`), `source_uri: URIRef` (upstream MF individual), `target_uri: URIRef` (downstream MF individual), `via: URIRef` (explicit: relation URI; implicit: molecule individual URI), `bnode_ids: frozenset` (edge bnode-id strings composing the link: 1 for explicit; the output edge(s) + input edge(s) for implicit).
  - `GoCamGraphBuilder.IMPLICIT_CAUSAL_UPSTREAM_RELATIONS` and `IMPLICIT_CAUSAL_DOWNSTREAM_RELATIONS`: `frozenset[str]` of the IRIs in Constraints, with a comment citing gocam-py `src/gocam/utils.py` `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS` and noting that it is a full cross product.
  - `GoCamGraphBuilder.find_mf_causal_links(self, annot: StandardAnnotation) -> List[MfCausalLink]`, sorted by `(kind, str(source_uri), str(via), str(target_uri))`.
  - `StandardAnnotation.mf_causal_links: list`, defaulting to `[]` and set by the check.

**Synthetic fixture `implicit_causal_chain_example.ttl`.** Use the layout of `resources/test/enabler_not_gp_example.ttl` (`owl:Axiom` bnode per edge; evidence optional). Individuals live at `http://model.geneontology.org/implicit_causal_chain_example/<name>`. MFs are `GO_0004333` (producer) / `GO_0004471` (consumers); chemicals are `CHEBI_15589`. Each subgraph shares no individual with another:

| Subgraph | Edges | Expected |
|---|---|---|
| A activator | `a_mf1 ─RO_0002234→ a_chem`, `a_mf2 ─RO_0012001→ a_chem` | 1 implicit link, 2 bnodes flagged |
| B same class, different individuals | `b_mf1 ─RO_0002234→ b_chem1`, `b_mf2 ─RO_0002233→ b_chem2` | 0 links (two separate annotations) |
| C self-loop | `c_mf ─RO_0002233→ c_chem`, `c_mf ─RO_0002234→ c_chem` | 0 links |
| D explicit + implicit | `d_mf1 ─RO_0004008→ d_chem`, `d_mf2 ─RO_0004009→ d_chem`, `d_mf1 ─RO_0002629→ d_mf2` | 2 links (1 explicit, 1 implicit), 3 bnodes |
| E one consumer, two relations | `e_mf1 ─RO_0002234→ e_chem`, `e_mf2 ─RO_0002233→ e_chem`, `e_mf2 ─RO_0012002→ e_chem` | 1 implicit link, 3 bnodes |
| F fan-out | `f_mf1 ─RO_0002234→ f_chem`, `f_mf2 ─RO_0002233→ f_chem`, `f_mf3 ─RO_0002233→ f_chem` | 2 implicit links, 3 bnodes |

- [ ] **Step 1: Write the failing tests** (append to `tests/test_gocam_ttl.py` near `test_mf_causal_mf_filtering`)

```python
CHAIN_FIXTURE = "resources/test/implicit_causal_chain_example.ttl"
CHAIN_NS = "http://model.geneontology.org/implicit_causal_chain_example/"
PYRUVATE_MODEL = "resources/test/6348a65d00001281.ttl"
PYR_NS = "http://model.geneontology.org/6348a65d00001281/"
OBO = "http://purl.obolibrary.org/obo/"

def _annot_with(gocam, uri):
    for a in gocam.standard_annotations + gocam.non_standard_annotations:
        if rdflib.URIRef(uri) in a.individuals:
            return a
    raise AssertionError(f"no annotation contains {uri}")

def _edge_sigs(annot, bnode_ids):
    """{(source local name, relation local name, target local name)} for bnodes."""
    loc = lambda u: str(u).rsplit("/", 1)[-1]
    return {(loc(annot.edges[b].source_uri), loc(annot.edges[b].property_uri),
             loc(annot.edges[b].target_uri)) for b in bnode_ids}

def test_mf_causal_mf_flags_implicit_chains_real_model(builder):
    """6348a65d00001281: fumarate hydratase (1368) -has_primary_output-> malate
    (4299 / 4321) <-has_primary_input- malic enzyme NAD+ (1372) / NADP+ (1373)."""
    g = builder.parse_ttl(PYRUVATE_MODEL)
    annot = _annot_with(g, PYR_NS + "6348a65d00001368")
    assert _edge_sigs(annot, annot.failed_checks["mf_causal_mf"]) == {
        ("6348a65d00001368", "RO_0004008", "67b1629100004299"),
        ("6348a65d00001368", "RO_0004008", "67b1629100004321"),
        ("6348a65d00001372", "RO_0004009", "67b1629100004299"),
        ("6348a65d00001373", "RO_0004009", "67b1629100004321"),
    }  # pyruvate outputs (no consumer) and the oxaloacetate input (no producer) excluded
    assert {(str(l.source_uri), str(l.via), str(l.target_uri)) for l in annot.mf_causal_links} == {
        (PYR_NS + "6348a65d00001368", PYR_NS + "67b1629100004299", PYR_NS + "6348a65d00001372"),
        (PYR_NS + "6348a65d00001368", PYR_NS + "67b1629100004321", PYR_NS + "6348a65d00001373"),
    }
    assert all(l.kind == "implicit" for l in annot.mf_causal_links)

@pytest.mark.parametrize("member, n_links, n_bnodes, kinds", [
    ("a_mf1", 1, 2, ["implicit"]),
    ("d_mf1", 2, 3, ["explicit", "implicit"]),
    ("e_mf1", 1, 3, ["implicit"]),
    ("f_mf1", 2, 3, ["implicit", "implicit"]),
])
def test_find_mf_causal_links_synthetic(builder, member, n_links, n_bnodes, kinds):
    g = builder.parse_ttl(CHAIN_FIXTURE)
    annot = _annot_with(g, CHAIN_NS + member)
    assert len(annot.mf_causal_links) == n_links
    assert [l.kind for l in annot.mf_causal_links] == kinds
    assert len(annot.failed_checks["mf_causal_mf"]) == n_bnodes
    assert annot in g.non_standard_annotations

@pytest.mark.parametrize("member", ["b_mf1", "b_mf2", "c_mf"])
def test_find_mf_causal_links_no_link(builder, member):
    """Same CHEBI class on different individuals (B) and a self-loop (C) are not chains."""
    g = builder.parse_ttl(CHAIN_FIXTURE)
    annot = _annot_with(g, CHAIN_NS + member)
    assert annot.mf_causal_links == []
    assert "mf_causal_mf" not in annot.failed_checks

def test_implicit_chains_detected_without_ro(builder, monkeypatch):
    """Explicit detection is gated on RO (empty causal_relations); implicit is not."""
    monkeypatch.setattr(builder, "causal_relations", set())
    g = builder.parse_ttl(CHAIN_FIXTURE)
    annot = _annot_with(g, CHAIN_NS + "d_mf1")
    assert [l.kind for l in annot.mf_causal_links] == ["implicit"]
    assert _edge_sigs(annot, annot.failed_checks["mf_causal_mf"]) == {
        ("d_mf1", "RO_0004008", "d_chem"), ("d_mf2", "RO_0004009", "d_chem")}

def test_standard_annotation_default_mf_causal_links():
    from gocam_unwinder.gocam_ttl import StandardAnnotation
    assert StandardAnnotation().mf_causal_links == []
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `pytest tests/test_gocam_ttl.py -k "implicit_chains or mf_causal_links or default_mf_causal_links" -v`
Expected: FAIL (`AttributeError: ... 'mf_causal_links'`, and `KeyError: 'mf_causal_mf'` on the real model)

- [ ] **Step 3: Add `MfCausalLink`, the two relation constants, and `StandardAnnotation.mf_causal_links = []`** with the shapes in the Interfaces block.

- [ ] **Step 4: Implement `find_mf_causal_links(annot)`**
  - Explicit: when `self.causal_relations` is non-empty, emit one link per edge where `uri_is_causal_relation(edge.property_uri)` and both endpoint types pass `uri_is_molecular_function`. Use `via=edge.property_uri` and `bnode_ids=frozenset({edge.bnode_id})`.
  - Implicit: index the MF-sourced edges whose relation is upstream or downstream by `edge.target_uri` (the molecule individual). For each molecule, pair every upstream edge with every downstream edge whose `source_uri` differs. Accumulate into a dict keyed `(producer source_uri, molecule uri, consumer source_uri)` → union of bnode ids. Emit one `"implicit"` link per key.

- [ ] **Step 5: Replace the check body** (`if self.causal_relations: ...` block at ~1735-1745). Call `find_mf_causal_links`, store the result on `std_annot.mf_causal_links`, and, when it is non-empty, set `failed_checks["mf_causal_mf"]` to the union of all `bnode_ids`. Update the check's comment: explicit = RO-gated RO:0002418 family; implicit = gocam-py chains, not RO-gated.

- [ ] **Step 6: Run the tests to verify they pass**

Run: `pytest tests/test_gocam_ttl.py -k "implicit_chains or mf_causal_links or default_mf_causal_links or mf_causal_mf" -v`
Expected: PASS (new tests plus the existing `test_mf_causal_mf_filtering`)

---

### Task 2: Stats column counts links; criteria TSV; docs

**Files:**
- Modify: `src/gocam_unwinder/gocam_ttl.py`: `compute_model_stats` (~line 1636); `ModelStats.mf_causal_edge_count` comment (~line 218)
- Modify: `CLAUDE.md`
- Test: `tests/test_gocam_ttl.py`

**Interfaces:**
- Consumes: `StandardAnnotation.mf_causal_links` (Task 1).
- Produces: `ModelStats.mf_causal_edge_count` = `sum(len(a.mf_causal_links) for a in nonstd)`.

- [ ] **Step 1: Write the failing tests**

```python
def test_compute_model_stats_counts_implicit_causal_links(builder):
    g = builder.parse_ttl(PYRUVATE_MODEL)
    assert builder.compute_model_stats(g, "gomodel:6348a65d00001281").mf_causal_edge_count == 2
    g = builder.parse_ttl(CHAIN_FIXTURE)
    # A(1) + D(2: explicit + implicit) + E(1) + F(2)
    assert builder.compute_model_stats(g, "gomodel:chain").mf_causal_edge_count == 6

def test_compute_model_stats_explicit_only_count_unchanged(builder):
    """Regression: with no chains, links == flagged explicit bnodes (the old count)."""
    g = builder.parse_ttl("resources/test/5b318d0900000481.ttl")
    old = sum(len(a.failed_checks.get("mf_causal_mf", set())) for a in g.non_standard_annotations)
    assert old > 0
    assert builder.compute_model_stats(g, "gomodel:x").mf_causal_edge_count == old

def test_criteria_report_includes_implicit_chain_edges(builder):
    g = builder.parse_ttl(PYRUVATE_MODEL)
    out = io.StringIO()
    builder.print_non_standard_annotation_failed_checks(g, out)
    rows = [l.split("\t") for l in out.getvalue().splitlines() if "\tmf_causal_mf\t" in l]
    assert {r[4] for r in rows} == {"has primary output", "has primary input"}
    assert len(rows) == 4
```

- [ ] **Step 2: Run the tests to verify they fail**

Run: `pytest tests/test_gocam_ttl.py -k "implicit_causal_links or explicit_only_count or implicit_chain_edges" -v`
Expected: `test_compute_model_stats_counts_implicit_causal_links` FAILS (4 != 2, because the old code counts bnodes). The other two may already pass, which is fine: they are regression guards.

Note for the criteria test: the TSV dedups on resolved labels. If the two malate targets render as one label, then two output rows (same source label, relation and target label) collapse. In that case assert the deduplicated count the run shows and record why in a comment. Do not weaken the relation-set assertion.

- [ ] **Step 3: Change `compute_model_stats`** to count links (Interfaces). Change the field comment to `# "MF-causal->MF Edges" (causal LINK count: explicit edges + implicit chains)`.

- [ ] **Step 4: Run the tests to verify they pass**

Run: `pytest tests/test_gocam_ttl.py -k "implicit_causal_links or explicit_only_count or implicit_chain_edges" -v`
Expected: PASS

- [ ] **Step 5: Update CLAUDE.md**
  - Stats column bullet "MF-causal->MF Edges": count of causal MF→MF **links**, meaning explicit RO:0002418-family edges plus implicit MF→chemical→MF chains (shared molecule individual; gocam-py `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`).
  - Filter check #3 (`mf_causal_mf`): add the implicit-chain rule (relation table, individual matching, no self-loops, not RO-gated; both chain edges recorded).
  - Architecture: `find_mf_causal_links()`, `MfCausalLink`, the two constants, and `StandardAnnotation.mf_causal_links`.
  - Testing: the two fixtures and the new tests.

- [ ] **Step 6: Run the full suite for regressions**

Run: `pytest`
Expected: all tests pass

---

## Verification

```bash
pytest
# Single-model smoke test: column 7 should read 2
python src/gocam_unwinder/gocam_ttl.py -m resources/test/6348a65d00001281.ttl \
  -o target/go_current.json -r target/ro_current.owl --no-label-api \
  --report-file <scratchpad>/r.tsv && cut -f7 <scratchpad>/r.tsv
# Corpus re-scan (scratchpad scan_chains.py): still 0 chains in currently-standard annotations, no crash
```

**Expected final state:**
- [ ] All tests pass
- [ ] `6348a65d00001281` reports `MF-causal->MF Edges = 2`
- [ ] Explicit-only models report unchanged counts
- [ ] Corpus re-scan: 0 standard annotations contain a chain; no exceptions across 2,612 models

## Notes

- `print_non_standard_annotation_failed_checks` iterates `failed_checks[reason]` bnodes, so chain rows appear with no change there.
- `_edge_sigs` uses URI local names. Relation local names are `RO_0004008` etc.
