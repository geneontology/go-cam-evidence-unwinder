"""Tests for gocam_unwinder.model_qc (issue #30): noctua-models' QC queries run over
regenerated models."""
import pytest

from gocam_unwinder import model_qc
from qc_fakes import DISCONNECTED, QUERIES, REIFIED, model_ttl


@pytest.fixture
def models(tmp_path):
    d = tmp_path / "models_sae"
    d.mkdir()

    def write(model_id, **kwargs):
        (d / f"{model_id}.ttl").write_text(model_ttl(model_id, **kwargs))
    return d, write


@pytest.fixture(scope="module")
def queries():
    return model_qc.load_queries(str(QUERIES))


def test_loads_every_rq_file_by_name(queries):
    assert list(queries) == [DISCONNECTED, REIFIED]


def test_no_queries_is_an_error(tmp_path):
    with pytest.raises(ValueError, match="no .rq files"):
        model_qc.load_queries(str(tmp_path))


def test_annotation_with_evidence_on_its_axiom_is_clean(models, queries):
    # The true negative every regenerated model depends on: an evidence individual
    # hangs off the edge's axiom, not off another individual.
    d, write = models
    write("m1")
    (r,) = model_qc.check_models(str(d), ["m1"], queries)
    assert (r.model_id, r.status, r.error) == ("m1", "clean", "")
    assert r.counts(queries) == [0, 0]


def test_individual_without_any_edge_is_reported(models, queries):
    d, write = models
    write("m1", disconnected=2)
    (r,) = model_qc.check_models(str(d), ["m1"], queries)
    assert r.status == "rows" and r.counts(queries) == [2, 0]
    individuals = sorted(row["individual"] for row in r.rows[DISCONNECTED])
    assert individuals == ["http://model.geneontology.org/m1/lone0", "http://model.geneontology.org/m1/lone1"]
    assert r.rows[DISCONNECTED][0]["type"] == "http://purl.obolibrary.org/obo/GO_0005634"


def test_edge_reified_twice_is_reported(models, queries):
    d, write = models
    write("m1", reified_twice=True)
    (r,) = model_qc.check_models(str(d), ["m1"], queries)
    assert r.status == "rows" and r.counts(queries) == [0, 1]
    (row,) = r.rows[REIFIED]
    assert row["source"].endswith("/m1/mf") and row["target"].endswith("/m1/gp")
    assert row["property"] == "http://purl.obolibrary.org/obo/RO_0002333"


def test_unreadable_or_missing_model_is_an_error_row_and_the_rest_go_on(models, queries):
    d, write = models
    write("m1")
    (d / "m2.ttl").write_text("this is not turtle\n")
    results = model_qc.check_models(str(d), ["m3", "m2", "m1"], queries)
    assert [(r.model_id, r.status) for r in results] == [("m1", "clean"), ("m2", "error"), ("m3", "error")]
    assert results[1].error and "no file" in results[2].error


def test_several_jobs_give_the_same_results_in_model_order(models, queries):
    d, write = models
    ids = [f"m{i}" for i in range(6)]
    for i, model_id in enumerate(ids):
        write(model_id, disconnected=i % 2)
    one = model_qc.check_models(str(d), list(reversed(ids)), queries, jobs=1)
    three = model_qc.check_models(str(d), ids, queries, jobs=3)
    assert [r.model_id for r in three] == ids
    assert [(r.model_id, r.status, r.counts(queries)) for r in one] == \
           [(r.model_id, r.status, r.counts(queries)) for r in three]


def test_main_writes_one_row_per_model_and_the_result_rows(models, tmp_path, capsys):
    d, write = models
    write("m1")
    write("m2", disconnected=1, reified_twice=True)
    (d / "m3.ttl").write_text("not turtle\n")
    ids = tmp_path / "ids.txt"
    ids.write_text("m1\nm2\nm3\n")
    report, details = tmp_path / "qc.tsv", tmp_path / "qc_rows.tsv"

    assert model_qc.main(["--models", str(d), "--queries", str(QUERIES), "--ids", str(ids),
                          "--report", str(report), "--details", str(details), "--jobs", "2"]) == 0

    rows = [line.split("\t") for line in report.read_text().splitlines()]
    assert rows == [["Model ID", "Status", DISCONNECTED, REIFIED],
                    ["m1", "clean", "0", "0"], ["m2", "rows", "1", "1"], ["m3", "error", "", ""]]
    detail = [line.split("\t") for line in details.read_text().splitlines()]
    assert detail[0] == ["Model ID", "Query", "Result"]
    assert [r[:2] for r in detail[1:]] == [["m2", DISCONNECTED], ["m2", REIFIED], ["m3", "error"]]
    assert "individual=http://model.geneontology.org/m2/lone0" in detail[1][2]
    assert "1 clean" in capsys.readouterr().out
