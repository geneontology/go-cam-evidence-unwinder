#!/usr/bin/env python3
"""Remainders report: bucket non-standard / nested-extension GO-CAM annotations.

Bucketing logic centralized here so it is reachable from gocam_ttl.py's
single-parse main() (the centralized CLI entry point). The per-model entry
point is collect_model_remainders(); gocam_ttl.main() calls it inside its
existing model loop, so the corpus is parsed only once.
"""

import rdflib

from gocam_unwinder.gocam_ttl import find_nested_extensions


REMAINDERS_HEADER = ["Model ID", "Title", "Bucket", "Source", "Predicate",
                     "Target", "Fixable", "ECO Codes", "Groups"]

# Order buckets appear in the end-of-run summary.
_SUMMARY_BUCKETS = (
    "nested_mf_extensions", "nested_bp_extensions", "nested_cc_extensions",
    "multi_mf_same_bp", "multi_bp_same_mf", "extension_eco_differs",
    "unclassified",
)


def classify_multiple_mf_bp(annot):
    """Sub-classify a multiple_mf_bp failure.

    Returns "same_bp", "same_mf", or None (ambiguous).
    """
    flagged_bnodes = annot.failed_checks.get("multiple_mf_bp", set())
    if not flagged_bnodes:
        return None

    source_types = set()
    target_uris = set()
    for bnode_id in flagged_bnodes:
        edge = annot.edges[bnode_id]
        source_types.add(edge.source_type)
        target_uris.add(edge.target_uri)

    if len(target_uris) == 1 and len(source_types) > 1:
        return "same_bp"
    if len(source_types) == 1 and len(target_uris) > 1:
        return "same_mf"
    # Also check by type rather than individual URI
    target_types = {annot.edges[b].target_type for b in flagged_bnodes}
    if len(target_types) == 1 and len(source_types) > 1:
        return "same_bp"
    source_uris = {annot.edges[b].source_uri for b in flagged_bnodes}
    if len(source_uris) == 1 and len(target_types) > 1:
        return "same_mf"

    return None


def has_differing_eco_types(annot, gocam):
    """True if edges in the annotation have evidence with different ECO types."""
    eco_sets_per_edge = []
    for edge in annot.edges.values():
        eco_types = set()
        for ev_uri in edge.evidence_uris:
            for rdf_type in gocam.g.objects(ev_uri, rdflib.RDF.type):
                if rdf_type != rdflib.OWL.NamedIndividual:
                    eco_types.add(rdf_type)
        eco_sets_per_edge.append(eco_types)

    if len(eco_sets_per_edge) < 2:
        return False
    first = eco_sets_per_edge[0]
    return any(s != first for s in eco_sets_per_edge[1:])


def get_eco_types_for_annot(annot, gocam):
    """Return the set of ECO type URIs across all evidence in an annotation."""
    eco_types = set()
    for edge in annot.edges.values():
        for ev_uri in edge.evidence_uris:
            for rdf_type in gocam.g.objects(ev_uri, rdflib.RDF.type):
                if rdf_type != rdflib.OWL.NamedIndividual:
                    eco_types.add(rdf_type)
    return eco_types


def collect_model_remainders(builder, gocam):
    """Build the remainders TSV rows for one already-parsed model.

    Returns (rows, bucket_hits):
      - rows: list of 9-tuples matching REMAINDERS_HEADER (one per bucketed edge)
      - bucket_hits: list of (bucket_name, model_id) at annotation granularity,
        for the end-of-run summary.

    Implements the same bucketing logic previously in the standalone triage script: the same
    nested-extension / multiple_mf_bp / extension_eco_differs bucketing, the same
    Fixable column (sourced from plan_nested_anatomy_fixes so it cannot diverge
    from --fix-nested-anatomy), and the same "unclassified" catch-all for
    non-standard annotations that fall in no other bucket.
    """
    rows = []
    bucket_hits = []

    groups = "|".join(gocam.groups) if gocam.groups else ""

    # Edges --fix-nested-anatomy would actually rewrite (computed once per model);
    # warn=False keeps report generation quiet (matches compute_model_stats).
    fixable_bnodes = {rec["bnode_id"]
                      for rec in builder.plan_nested_anatomy_fixes(gocam, warn=False)}

    def label(uri):
        return builder.term_label(uri) if uri else "?"

    # Buckets 1a/1b/1c: nested_<aspect>_extensions over ALL annotations (std + non-std).
    all_annots = gocam.standard_annotations + gocam.non_standard_annotations
    for annot in all_annots:
        lead_aspect, nested_edges = find_nested_extensions(annot, builder)
        if not nested_edges:
            continue
        bucket_name = f"nested_{lead_aspect.lower()}_extensions"
        bucket_hits.append((bucket_name, gocam.model_id))
        eco_codes = "|".join(sorted(label(e) for e in get_eco_types_for_annot(annot, gocam)))
        for edge in nested_edges:
            fixable = "Yes" if edge.bnode_id in fixable_bnodes else "No"
            rows.append((gocam.model_id, gocam.title, bucket_name,
                         label(edge.source_type), label(edge.property_uri),
                         label(edge.target_type), fixable, eco_codes, groups))

    # Buckets 2-4 + unclassified: non-standard annotations only.
    for annot in gocam.non_standard_annotations:
        classified = False
        eco_codes = "|".join(sorted(label(e) for e in get_eco_types_for_annot(annot, gocam)))

        # Bucket 2 & 3: multiple_mf_bp sub-classification
        if "multiple_mf_bp" in annot.failed_checks:
            shape = classify_multiple_mf_bp(annot)
            bucket_name = {"same_bp": "multi_mf_same_bp",
                           "same_mf": "multi_bp_same_mf"}.get(shape)
            if bucket_name:
                classified = True
                bucket_hits.append((bucket_name, gocam.model_id))
                for bnode_id in annot.failed_checks["multiple_mf_bp"]:
                    edge = annot.edges[bnode_id]
                    fixable = "Yes" if bnode_id in fixable_bnodes else "No"
                    rows.append((gocam.model_id, gocam.title, bucket_name,
                                 label(edge.source_type), label(edge.property_uri),
                                 label(edge.target_type), fixable, eco_codes, groups))

        # Bucket 4: inconsistent_evidence with different ECOs (only if no other failures)
        if annot.failed_checks.keys() == {"inconsistent_evidence"} and \
                has_differing_eco_types(annot, gocam):
            classified = True
            bucket_hits.append(("extension_eco_differs", gocam.model_id))
            for edge in annot.edges.values():
                fixable = "Yes" if edge.bnode_id in fixable_bnodes else "No"
                rows.append((gocam.model_id, gocam.title, "extension_eco_differs",
                             label(edge.source_type), label(edge.property_uri),
                             label(edge.target_type), fixable, eco_codes, groups))

        if not classified:
            bucket_hits.append(("unclassified", gocam.model_id))

    return rows, bucket_hits


def write_remainders_tsv(path, rows):
    """Write the remainders TSV (header + rows) to path."""
    with open(path, "w") as f:
        f.write("\t".join(REMAINDERS_HEADER) + "\n")
        for row in rows:
            f.write("\t".join(str(v) for v in row) + "\n")


def print_bucket_summary(bucket_hits, total_non_std):
    """Print the end-of-run bucket summary to stdout."""
    print("=== Bucket Summary ===")
    for name in _SUMMARY_BUCKETS:
        entries = [m for (b, m) in bucket_hits if b == name]
        models = len(set(entries))
        print(f"  {name + ':':<30s} {len(entries):>4d} annotations across {models:>4d} models")
    print(f"  {'total non-standard:':<30s} {total_non_std:>4d}")
