# Spec: count implicit MF→chemical→MF causal chains as MF-causal→MF

Date: 2026-11-20
Size: small change (one check, one stats field, docs, tests)

## Intent / why

The `MF-causal->MF Edges` column of the model stats report (`--report-file`) reads
**0** for `6348a65d00001281` ("pyruvate metabolic process 1 (Mouse)"), which is
wrong. That model has no explicit RO causal edges, but its activities are causally
connected through shared chemicals:

```
fumarate hydratase (GO:0004333) ─has_primary_output→ malate#4299 ←has_primary_input─ malic enzyme NAD+  (GO:0004471)
fumarate hydratase (GO:0004333) ─has_primary_output→ malate#4321 ←has_primary_input─ malic enzyme NADP+ (GO:0004473)
```

GO-CAM has long accepted these molecule-mediated chains as causal connections
between activities (gocam-py `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`,
`src/gocam/utils.py:57-79`, applied in `model_to_digraph`). This tool still defines
"causal" only as "a relation under `causally_upstream_of_or_within` (RO:0002418)".
That covers explicit edges only, so pathway-like models made of chains are
under-reported.

## Goals

- The `mf_causal_mf` check also detects implicit MF→chemical→MF chains.
- `MF-causal->MF Edges` counts **causal links**: explicit causal MF→MF edges
  plus one per implicit chain. Expected value for `6348a65d00001281`: **2**.
- The `fail:mf_causal_mf` column and the criteria-failure TSV report the chain
  edges, because they come from the same check.

## Non-goals

- No change to which relations count as *explicit* causal (still the RO:0002418
  descendant set).
- No new check key, `CHECK_NAMES` entry or report column.
- No changes to splitting, the nested-anatomy fixer, or the remainders report
  bucketing.

## Anti-goals

- Linking activities that merely use the same *kind* of chemical. Matching on the
  CHEBI class would connect unrelated producers and consumers of common metabolites
  (ATP, water, pyruvate) and inflate the count. Only a shared molecule
  **individual** forms a chain, which is how Noctua curators draw a chain and how
  gocam-py matches (`MoleculeAssociation.molecule` is the molecule node, not its
  class).
- The report column and `fail:mf_causal_mf` disagreeing about whether a model
  has MF-causal→MF connections.

## Approaches considered

1. **Extend the `mf_causal_mf` check (chosen).** Implicit chains are detected
   inside the existing check, so the stats column, `fail:mf_causal_mf` and the
   criteria TSV all follow from one source. A corpus scan (2026-11-20, 2,612
   non-deleted models using `has_output`/`has_primary_output`) found **926 models /
   10,864 chains, and 0 chains inside a currently-standard annotation**. Every
   chain annotation already fails another check, so classification and split
   output are unchanged.
2. **Report-only:** keep the check as is and add chain counts only to the column.
   Rejected: the column and `fail:mf_causal_mf` would then disagree.
3. **Separate check key** (e.g. `mf_implicit_causal_mf`). Rejected: adds an extended
   report column and a `CHECK_NAMES` entry with no benefit, since the user treats
   these chains as the same kind of causal connection.

**Counting unit (user decision):** count causal *links*, not flagged RDF edges.
Each chain is two RDF edges (output edge + input edge). Counting the flagged bnodes
would make this model read 4 and would weight a chain twice as much as an explicit
causal edge.

## Design

### Chain definition (mirrors gocam-py `IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`)

A chain is a triple `(MF1 individual, molecule individual, MF2 individual)` within
one annotation such that:

- `MF1 ─P1→ M` and `MF2 ─P2→ M` are both edges in the annotation, with the
  **same** molecule individual `M` as target;
- `P1` ∈ upstream set, `P2` ∈ downstream set (directional: producer → consumer);
- `MF1 ≠ MF2` (no self-loops: an MF with both input and output on the same
  individual is not a chain);
- both `MF1`'s and `MF2`'s types are molecular functions.

| Upstream (on MF1) | Downstream (on MF2) |
|---|---|
| `has_output` RO:0002234 | `has_input` RO:0002233 |
| `has_primary_output` RO:0004008 | `has_primary_input` RO:0004009 |
| | `has_small_molecule_regulator` RO:0012000 |
| | `has_small_molecule_activator` RO:0012001 |
| | `has_small_molecule_inhibitor` RO:0012002 |

All 2 × 5 = 10 combinations count. These are exactly the pairs in gocam-py's
`IMPLICIT_CAUSAL_ASSOCIATION_CHAINS`. Hard-code the IRIs as a module or class
constant with a comment pointing at the gocam-py source. Don't derive them from RO
subproperties.

Chains are found per annotation. That covers every chain: both edges of a chain
share the molecule individual, so `extract_standard_annotations()` always puts them
in the same annotation.

Distinct triples are deduplicated:
- An MF2 that consumes `M` through two downstream relations (e.g. `has_input` and
  `has_small_molecule_activator`) still makes one chain.
- One producer feeding three consumers makes three chains.
- Two MFs linked through two different molecule individuals make two chains.

### Changes

1. **Link detection** (`GoCamGraphBuilder`): add a helper that returns the
   annotation's MF-causal links, both kinds:
   - *explicit*: each edge where `uri_is_causal_relation(property)` and both
     endpoint types are MFs (today's logic, still gated on RO being loaded,
     i.e. `self.causal_relations` non-empty);
   - *implicit*: each chain triple above. **Not** gated on RO, because the relation
     IRIs are fixed.

   Each link must expose the edge bnode IDs it consists of: one for an explicit
   link, two (output edge + input edge) for an implicit one.

2. **`mf_causal_mf` check** (`filter_out_non_std_annotations`, currently
   `gocam_ttl.py:1735-1745`): flag the union of all links' bnode IDs under
   `failed_checks["mf_causal_mf"]`. For `6348a65d00001281` that is 4 bnodes: the 2
   fumarate-hydratase output edges and the 2 malic-enzyme input edges. The 3
   pyruvate output edges (no consumer) and the oxaloacetate input edge (no
   producer) are **not** flagged.

3. **Store the link count per annotation.** Add an attribute on
   `StandardAnnotation` (e.g. `mf_causal_links`, set by the check; default empty)
   so the stats code can count links rather than bnodes.

4. **`compute_model_stats`** (`gocam_ttl.py:1636`): set `mf_causal_edge_count` to
   the total number of links across non-standard annotations, replacing
   `len(failed_checks["mf_causal_mf"])`. Any annotation with a link fails
   `mf_causal_mf`, so summing over non-standard annotations stays complete.
   Rename the `ModelStats` field comment from "EDGE count" to "causal LINK count".
   Keep the column header `MF-causal->MF Edges` unchanged so downstream consumers of
   the TSV don't break.

5. **Docs (CLAUDE.md):**
   - Update check #3 (`mf_causal_mf`) to describe implicit chains and the RO gating
     split.
   - Update the `MF-causal->MF Edges` column description to "count of causal MF→MF
     links (explicit RO:0002418-family edges + implicit MF→chemical→MF chains)".
   - Add `uri_is_causal_relation`'s companion helper to the Architecture section.
   - Add the new fixture(s) and tests to the Testing section.

### Expected side effects (correct, call out in the PR)

- `MF-causal->MF Edges` rises for about 926 corpus models, and `fail:mf_causal_mf`
  rises for chain annotations not already flagged by an explicit causal edge (501
  chain annotations were already flagged).
- The criteria-failure TSV gains `mf_causal_mf` rows for chain edges.
- `Fixable (Non-Standard)` may drop for a few models. A chain annotation that
  previously failed only nesting-attributable checks now also fails `mf_causal_mf`,
  which is not in `NESTING_ATTRIBUTABLE_CHECKS`. That is correct: de-nesting cannot
  make a multi-activity pathway standard.
- Standard/non-standard classification and split output: unchanged (0 standard
  annotations contain a chain, per the scan above).

## Tests

No existing fixture in `resources/test/` contains a chain (scanned), so no existing
expectations change. Add:

- **Fixture `resources/test/6348a65d00001281.ttl`**, copied from
  `noctua-models/models/` (rev `aa4ba62d352a`).
  - The annotation's `failed_checks["mf_causal_mf"]` is exactly the 4 chain bnodes
    listed above.
  - `compute_model_stats(...).mf_causal_edge_count == 2`.
  - The criteria TSV has `mf_causal_mf` rows for `has primary output` /
    `has primary input` edges.
- **Synthetic fixture(s)** covering:
  - a `has_output` → `has_small_molecule_activator` chain counts (non-input
    downstream relation);
  - producer and consumer on **different individuals of the same CHEBI class** →
    no link;
  - one MF with input and output on the same molecule individual → no link
    (self-loop);
  - an annotation with one explicit causal MF→MF edge **and** one chain → count 2.
- **Without RO** (`GoCamGraphBuilder(ontology)` only): implicit chains are still
  flagged. Explicit causal edges are not, as today.
- **Regression:** `test_mf_causal_mf_filtering` (5b318d0900000481) and
  `test_compute_model_stats_failure_counts` (SYNGO_5371, `mf_causal_mf == 0`) pass
  unchanged.
- Re-run the corpus scan script after implementing to confirm the
  0-standard-annotations-affected result still holds against the current corpus.

## My calls (flag if you disagree)

- **No `enabled_by` requirement** on either MF. gocam-py only links *enabled*
  activities. This tool's explicit check has never required `enabled_by`, and the
  implicit half matches the explicit half.
- **MF test** reuses `uri_is_molecular_function` (same as the explicit check). It
  does not resolve `owl:complementOf` NOT-qualified MFs.
- **Explicit + implicit between the same MF pair count separately.** Two links,
  not one: gocam-py's digraph would merge them into a single pair edge, but each is
  a distinct curated assertion.
- **Implicit detection runs without RO**, while explicit detection stays RO-gated.

## Left to the builder

- Name and shape of the link record and helper (namedtuple, dataclass or plain
  tuple).
- Where the chain-relation IRI constant lives (module level next to `CHECK_NAMES`,
  or a `GoCamGraphBuilder` class constant next to `CAUSALLY_UPSTREAM_OF_OR_WITHIN`).
- Exact synthetic-fixture layout (one file with several subgraphs, or several
  files).
