"""Tests for gocam_unwinder.gpad_roundtrip (issue #30, optional round-trip check)."""
import pytest

from gocam_unwinder import gpad_roundtrip
from gocam_unwinder.gpad_roundtrip import compare_gpad_dirs

A = "MGI:MGI:1\t\tRO:0002327\tGO:0003674\tPMID:1\tECO:0000314\t\t\t2020-10-09\tMGI\t\tnoctua-model-id=gomodel:m"
B = A.replace("GO:0003674", "GO:0005515")
C = A.replace("PMID:1", "PMID:2")


@pytest.fixture
def dirs(tmp_path):
    original, roundtrip = tmp_path / "gpad_sae", tmp_path / "gpad_roundtrip"
    original.mkdir()
    roundtrip.mkdir()

    def write(folder, model, lines, date="2026-12-16"):
        (folder / f"{model}.gpad").write_text(
            f"!gpad-version: 2.0\n!generated-by: GO_Noctua\n!date-generated: {date}\n" + "".join(f"{x}\n" for x in lines))

    return original, roundtrip, write


def test_identical_ignores_headers_order_and_blank_lines(dirs):
    original, roundtrip, write = dirs
    write(original, "m1", [A, B], date="2026-12-16")
    write(roundtrip, "m1", [B, "", A], date="2026-12-17")

    rows = compare_gpad_dirs(str(original), str(roundtrip), ["m1"])

    assert [r.to_tsv() for r in rows] == [["m1", "identical", "2", "2", "0", "0"]]


def test_different_lists_lines_on_each_side(dirs):
    original, roundtrip, write = dirs
    write(original, "m1", [A, B])
    write(roundtrip, "m1", [A, C])

    (row,) = compare_gpad_dirs(str(original), str(roundtrip), ["m1"])

    assert row.to_tsv() == ["m1", "different", "2", "2", "1", "1"]
    assert row.only_in_original == [B] and row.only_in_roundtrip == [C]


def test_duplicate_lines_are_counted(dirs):
    original, roundtrip, write = dirs
    write(original, "m1", [A, A])
    write(roundtrip, "m1", [A])

    (row,) = compare_gpad_dirs(str(original), str(roundtrip), ["m1"])

    assert row.to_tsv() == ["m1", "different", "2", "1", "1", "0"]


def test_missing_files(dirs):
    original, roundtrip, write = dirs
    write(original, "m1", [A])
    write(roundtrip, "m2", [A])

    rows = compare_gpad_dirs(str(original), str(roundtrip), ["m2", "m1"])

    assert [r.to_tsv() for r in rows] == [["m1", "missing_roundtrip", "1", "0", "1", "0"],
                                          ["m2", "missing_original", "0", "1", "0", "1"]]


def test_order_inside_list_columns_is_ignored(dirs):
    """With/from, extensions and properties are sets: `a,b` == `b,a` and `x|y` == `y|x`."""
    original, roundtrip, write = dirs
    cols = A.split("\t")
    cols[6], cols[10] = "SGD:S2,SGD:S1|SGD:S3", "BFO:0000050(GO:2),RO:0002233(GO:1)"
    cols[11] = "noctua-model-id=gomodel:m|contributor-id=orcid:1"
    one = "\t".join(cols)
    cols[6], cols[10] = "SGD:S3|SGD:S1,SGD:S2", "RO:0002233(GO:1),BFO:0000050(GO:2)"
    cols[11] = "contributor-id=orcid:1|noctua-model-id=gomodel:m"
    other = "\t".join(cols)
    write(original, "m1", [one])
    write(roundtrip, "m1", [other])

    (row,) = compare_gpad_dirs(str(original), str(roundtrip), ["m1"])

    assert row.status == "identical"


def test_split_with_from_is_a_difference(dirs):
    """`a|b` on one line is not the same as two lines with `a` and `b`."""
    original, roundtrip, write = dirs
    cols = A.split("\t")
    cols[6] = "UniProtKB:Q1|UniProtKB:Q2"
    both = "\t".join(cols)
    cols[6] = "UniProtKB:Q1"
    first = "\t".join(cols)
    cols[6] = "UniProtKB:Q2"
    second = "\t".join(cols)
    write(original, "m1", [both])
    write(roundtrip, "m1", [first, second])

    (row,) = compare_gpad_dirs(str(original), str(roundtrip), ["m1"])

    assert row.to_tsv() == ["m1", "different", "1", "2", "1", "2"]


def test_header_only_on_both_sides_is_identical(dirs):
    original, roundtrip, write = dirs
    write(original, "m1", [])
    write(roundtrip, "m1", [])
    assert compare_gpad_dirs(str(original), str(roundtrip), ["m1"])[0].status == "identical"


def test_cli_writes_report_and_details(dirs, tmp_path, capsys):
    original, roundtrip, write = dirs
    write(original, "m1", [A])
    write(roundtrip, "m1", [A])
    write(original, "m2", [A, B])
    write(roundtrip, "m2", [A])
    write(original, "m3", [A])
    write(original, "not_listed", [A])
    ids = tmp_path / "ids.txt"
    ids.write_text("m3\nm1\n\nm2\n")
    report, details = tmp_path / "diff.tsv", tmp_path / "details.txt"

    code = gpad_roundtrip.main(["--original", str(original), "--roundtrip", str(roundtrip), "--ids", str(ids),
                                "--report", str(report), "--details", str(details)])

    assert code == 0
    assert report.read_text().splitlines() == [
        "Model ID\tStatus\tOriginal Lines\tRound-trip Lines\tOnly In Original\tOnly In Round-trip",
        "m1\tidentical\t1\t1\t0\t0", "m2\tdifferent\t2\t1\t1\t0", "m3\tmissing_roundtrip\t1\t0\t1\t0"]
    assert details.read_text() == f"== m2 (different)\n< {B}\n== m3 (missing_roundtrip)\n< {A}\n"
    assert "Compared 3 models: 1 identical, 1 different, 1 missing_roundtrip" in capsys.readouterr().out


def test_cli_rejects_empty_id_list(dirs, tmp_path):
    original, roundtrip, _ = dirs
    ids = tmp_path / "ids.txt"
    ids.write_text("\n")
    with pytest.raises(SystemExit) as e:
        gpad_roundtrip.main(["--original", str(original), "--roundtrip", str(roundtrip), "--ids", str(ids),
                             "--report", str(tmp_path / "r.tsv")])
    assert e.value.code == 2
