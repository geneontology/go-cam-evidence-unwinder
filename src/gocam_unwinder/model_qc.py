"""Run noctua-models' QC queries over GO-CAM TTL files (issue #30, QC step).

noctua-models keeps SPARQL checks in `sparql/*.rq` (disconnected individuals, edges
reified more than once). Its `check-models` workflow runs them over every model changed
by a push to master and opens an issue for each model with result rows its previous
version did not have. This runs the same queries over the regenerated models before
they are committed, so that is known in advance. A regenerated model has new individual
IRIs, so every result row it has is new to that workflow.

Each query runs on one model at a time, as the workflow does (with rdflib here, with
Jena there). A model is `clean` (no result rows from any query), `rows`, or `error`
(no file, or the TTL or a query could not be processed).

Usage:
    python src/gocam_unwinder/model_qc.py --models DIR --queries DIR --ids FILE \
        --report TSV [--details TSV] [--jobs N]
"""
import argparse
import glob
import multiprocessing
import os
import sys
from collections import Counter
from typing import Dict, Iterable, List, NamedTuple

import rdflib
from rdflib.plugins.sparql import prepareQuery

CLEAN = "clean"
ROWS = "rows"
ERROR = "error"
STATUSES = (CLEAN, ROWS, ERROR)


class ModelResult(NamedTuple):
    model_id: str
    status: str
    rows: Dict[str, List[Dict[str, str]]]    # query name -> result rows (variable -> value)
    error: str

    def counts(self, query_names: Iterable[str]) -> List[int]:
        return [len(self.rows.get(name, [])) for name in query_names]


def load_queries(queries_dir: str) -> Dict[str, str]:
    """Query file name -> query text, for every *.rq in the folder, in name order."""
    paths = sorted(glob.glob(os.path.join(queries_dir, "*.rq")))
    if not paths:
        raise ValueError(f"no .rq files in {queries_dir}")
    queries = {}
    for path in paths:
        with open(path, encoding="utf-8") as f:
            queries[os.path.basename(path)] = f.read()
    return queries


_prepared = {}  # per process: query name -> prepared query


def _prepare(queries: Dict[str, str]) -> None:
    _prepared.clear()
    for name, text in queries.items():
        _prepared[name] = prepareQuery(text)


def _check_model(task) -> ModelResult:
    model_id, path = task
    if not os.path.isfile(path):
        return ModelResult(model_id, ERROR, {}, f"no file {path}")
    try:
        graph = rdflib.Graph()
        graph.parse(path, format="turtle")
        rows = {}
        for name, query in _prepared.items():
            result = graph.query(query)
            found = [{str(var): str(row[var]) for var in result.vars if row[var] is not None}
                     for row in result]
            if found:
                rows[name] = sorted(found, key=lambda r: sorted(r.items()))
    except Exception as e:  # one unreadable model must not stop the other 45,000
        return ModelResult(model_id, ERROR, {}, f"{type(e).__name__}: {e}".replace("\n", " ")[:500])
    return ModelResult(model_id, ROWS if rows else CLEAN, rows, "")


def check_models(models_dir: str, model_ids: Iterable[str], queries: Dict[str, str],
                 jobs: int = 1) -> List[ModelResult]:
    """Run every query on <models_dir>/<id>.ttl for each ID. Results are in ID order."""
    tasks = [(model_id, os.path.join(models_dir, model_id + ".ttl")) for model_id in sorted(set(model_ids))]
    if jobs <= 1 or len(tasks) <= 1:
        _prepare(queries)
        return [_check_model(task) for task in tasks]
    with multiprocessing.Pool(min(jobs, len(tasks)), initializer=_prepare, initargs=(queries,)) as pool:
        return pool.map(_check_model, tasks, chunksize=max(1, min(200, len(tasks) // (jobs * 4))))


def write_report(results: List[ModelResult], query_names: List[str], path: str) -> None:
    """One row per model: Model ID, Status, then the number of result rows per query
    (empty for a model that could not be checked)."""
    with open(path, "w", encoding="utf-8") as f:
        f.write("\t".join(["Model ID", "Status"] + query_names) + "\n")
        for r in results:
            cells = [""] * len(query_names) if r.status == ERROR else [str(n) for n in r.counts(query_names)]
            f.write("\t".join([r.model_id, r.status] + cells) + "\n")


def write_details(results: List[ModelResult], query_names: List[str], path: str) -> None:
    """One row per result row (Result is `variable=value; ...`), and one per model that
    could not be checked (Query is `error`)."""
    with open(path, "w", encoding="utf-8") as f:
        f.write("Model ID\tQuery\tResult\n")
        for r in results:
            if r.status == ERROR:
                f.write(f"{r.model_id}\t{ERROR}\t{r.error}\n")
            for name in query_names:
                for row in r.rows.get(name, []):
                    result = "; ".join(f"{var}={value}" for var, value in sorted(row.items()))
                    f.write(f"{r.model_id}\t{name}\t{result}\n")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--models", required=True, help="Folder of <model-id>.ttl files to check")
    parser.add_argument("--queries", required=True, help="Folder of SPARQL SELECT queries (*.rq)")
    parser.add_argument("--ids", required=True, help="File of model IDs to check, one per line")
    parser.add_argument("--report", required=True, help="TSV to write, one row per model")
    parser.add_argument("--details", help="TSV to write with the result rows")
    parser.add_argument("--jobs", type=int, default=1, help="Worker processes (default 1)")
    args = parser.parse_args(argv)

    if not os.path.isdir(args.models):
        parser.error(f"not a folder: {args.models}")
    try:
        queries = load_queries(args.queries)
    except ValueError as e:
        parser.error(str(e))
    with open(args.ids, encoding="utf-8") as f:
        model_ids = [line.strip() for line in f if line.strip()]
    if not model_ids:
        parser.error(f"no model IDs in {args.ids}")

    names = list(queries)
    results = check_models(args.models, model_ids, queries, jobs=args.jobs)
    write_report(results, names, args.report)
    if args.details:
        write_details(results, names, args.details)
    statuses = Counter(r.status for r in results)
    print(f"Checked {len(results)} models with {len(names)} queries: "
          + ", ".join(f"{statuses[s]} {s}" for s in STATUSES))
    for name in names:
        print(f"  {name}: {sum(1 for r in results if r.rows.get(name))} models with result rows")
    return 0


if __name__ == "__main__":
    sys.exit(main())
