"""Small GO-CAM TTLs and the noctua-models QC queries for the issue #30 QC-step tests."""
from pathlib import Path

# Copies of noctua-models/sparql/*.rq, the queries its check-models workflow runs.
QUERIES = Path(__file__).resolve().parent / "data" / "qc_queries"
DISCONNECTED = "check-disconnected-individuals.rq"
REIFIED = "check-multiply-reified-edges.rq"

PREFIXES = """@prefix owl: <http://www.w3.org/2002/07/owl#> .
@prefix dc: <http://purl.org/dc/elements/1.1/> .
@prefix pav: <http://purl.org/pav/> .
@prefix obo: <http://purl.obolibrary.org/obo/> .
"""
AXIOM = """[] a owl:Axiom ;
    owl:annotatedSource <{m}/mf> ; owl:annotatedProperty obo:RO_0002333 ; owl:annotatedTarget <{m}/gp> ;
    obo:RO_0002612 <{m}/{ev}> .
<{m}/{ev}> a owl:NamedIndividual, obo:ECO_0000314 .
"""


def model_ttl(model_id, disconnected=0, reified_twice=False):
    """One annotation (MF enabled_by gene product) with its evidence on the edge's
    axiom, as gocamgen writes it; optionally some individuals with no edge at all, and
    the edge reified by a second axiom."""
    m = f"http://model.geneontology.org/{model_id}"
    ttl = PREFIXES + f"""<{m}> a owl:Ontology ; dc:contributor "https://orcid.org/0" ; pav:providedBy "http://example.org/g" .
<{m}/mf> a owl:NamedIndividual, obo:GO_0004672 ; obo:RO_0002333 <{m}/gp> .
<{m}/gp> a owl:NamedIndividual, <http://identifiers.org/mgi/MGI:1> .
""" + AXIOM.format(m=m, ev="ev1")
    if reified_twice:
        ttl += AXIOM.format(m=m, ev="ev2")
    for i in range(disconnected):
        ttl += f"<{m}/lone{i}> a owl:NamedIndividual, obo:GO_0005634 .\n"
    return ttl
