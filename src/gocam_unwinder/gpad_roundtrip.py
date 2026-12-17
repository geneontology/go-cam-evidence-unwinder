"""Compare per-model GPAD files from two exports (issue #30, optional round-trip check).

`--original` holds the GPADs the SAE models were regenerated from (gpad_sae/),
`--roundtrip` the GPADs minerva exports from the regenerated TTLs (gpad_roundtrip/).
A model is `identical` when both files hold the same annotation lines: header lines
(`!...`, which carry the export date) and blank lines are dropped, line order is
ignored, and a line that occurs twice must occur twice in both. The order of the
entries inside the with/from, extension and properties columns is ignored too
(`a,b|c` equals `c|b,a`); the reports show those columns in sorted order.

Usage:
    python src/gocam_unwinder/gpad_roundtrip.py --original DIR --roundtrip DIR \
        --ids FILE --report TSV [--details TXT]
"""
import argparse
import os
import sys
from collections import Counter
from typing import Iterable, List, NamedTuple, Optional, Tuple

HEADER = ["Model ID", "Status", "Original Lines", "Round-trip Lines",
          "Only In Original", "Only In Round-trip"]
IDENTICAL = "identical"
DIFFERENT = "different"
MISSING_ROUNDTRIP = "missing_roundtrip"      # no GPAD exported from the new TTL
MISSING_ORIGINAL = "missing_original"        # no original GPAD to compare with


class Row(NamedTuple):
    model_id: str
    status: str
    original_lines: int
    roundtrip_lines: int
    only_in_original: List[str]
    only_in_roundtrip: List[str]

    def to_tsv(self) -> List[str]:
        return [self.model_id, self.status, str(self.original_lines), str(self.roundtrip_lines),
                str(len(self.only_in_original)), str(len(self.only_in_roundtrip))]


# 0-based GPAD 2.0 columns holding `|`-separated entries of `,`-separated parts,
# where the order carries no meaning: with/from, annotation extensions, properties.
LIST_COLUMNS = (6, 10, 11)


def normalize_line(line: str) -> str:
    """The line with the entries of its list columns in sorted order."""
    cols = line.split("\t")
    for i in LIST_COLUMNS:
        if i < len(cols) and cols[i]:
            cols[i] = "|".join(sorted(",".join(sorted(entry.split(","))) for entry in cols[i].split("|")))
    return "\t".join(cols)


def annotation_lines(path: str) -> Optional[Counter]:
    """The file's annotation lines with their counts; None if the file does not exist."""
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8", errors="replace") as f:
        return Counter(normalize_line(line.rstrip("\r\n")) for line in f
                       if line.strip() and not line.startswith("!"))


def compare_model(model_id: str, original_dir: str, roundtrip_dir: str) -> Row:
    original = annotation_lines(os.path.join(original_dir, f"{model_id}.gpad"))
    roundtrip = annotation_lines(os.path.join(roundtrip_dir, f"{model_id}.gpad"))
    n_original = sum(original.values()) if original is not None else 0
    n_roundtrip = sum(roundtrip.values()) if roundtrip is not None else 0
    if original is None:
        return Row(model_id, MISSING_ORIGINAL, 0, n_roundtrip, [], sorted((roundtrip or Counter()).elements()))
    if roundtrip is None:
        return Row(model_id, MISSING_ROUNDTRIP, n_original, 0, sorted(original.elements()), [])
    only_original = sorted((original - roundtrip).elements())
    only_roundtrip = sorted((roundtrip - original).elements())
    status = IDENTICAL if not only_original and not only_roundtrip else DIFFERENT
    return Row(model_id, status, n_original, n_roundtrip, only_original, only_roundtrip)


def compare_gpad_dirs(original_dir: str, roundtrip_dir: str, model_ids: Iterable[str]) -> List[Row]:
    """One Row per model ID, sorted by ID."""
    return [compare_model(m, original_dir, roundtrip_dir) for m in sorted(set(model_ids))]


def write_report(rows: List[Row], path: str):
    with open(path, "w", encoding="utf-8") as f:
        f.write("\t".join(HEADER) + "\n")
        for row in rows:
            f.write("\t".join(row.to_tsv()) + "\n")


def write_details(rows: List[Row], path: str):
    """Per model that is not identical: `< line` only in the original, `> line` only in the round trip."""
    with open(path, "w", encoding="utf-8") as f:
        for row in rows:
            if row.status == IDENTICAL:
                continue
            f.write(f"== {row.model_id} ({row.status})\n")
            for line in row.only_in_original:
                f.write(f"< {line}\n")
            for line in row.only_in_roundtrip:
                f.write(f"> {line}\n")


def count_statuses(rows: List[Row]) -> List[Tuple[str, int]]:
    counts = Counter(row.status for row in rows)
    return [(s, counts[s]) for s in (IDENTICAL, DIFFERENT, MISSING_ROUNDTRIP, MISSING_ORIGINAL) if counts[s]]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--original", required=True, help="Folder of the original <model-id>.gpad files")
    parser.add_argument("--roundtrip", required=True, help="Folder of the re-exported <model-id>.gpad files")
    parser.add_argument("--ids", required=True, help="File of model IDs to compare, one per line")
    parser.add_argument("--report", required=True, help="TSV to write, one row per model")
    parser.add_argument("--details", help="Text file to write with the differing lines")
    args = parser.parse_args(argv)

    for folder in (args.original, args.roundtrip):
        if not os.path.isdir(folder):
            parser.error(f"not a folder: {folder}")
    with open(args.ids, encoding="utf-8") as f:
        model_ids = [line.strip() for line in f if line.strip()]
    if not model_ids:
        parser.error(f"no model IDs in {args.ids}")

    rows = compare_gpad_dirs(args.original, args.roundtrip, model_ids)
    write_report(rows, args.report)
    if args.details:
        write_details(rows, args.details)
    print(f"Compared {len(rows)} models: " + ", ".join(f"{n} {s}" for s, n in count_statuses(rows)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
