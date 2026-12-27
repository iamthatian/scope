from pathlib import Path
from math import ceil

truth = {q: set(ids.split(",")) for q, ids in
         (line.split("\t") for line in Path(__file__).with_name("queries.tsv").read_text().splitlines())}
for name in ("lucene", "haru"):
    times, hits = [], {}
    for line in Path(f"build/nori/{name}.tsv").read_text().splitlines():
        query, ns, labels = line.split("\t")
        ids = labels.split(",") if labels else []
        assert hits.setdefault(query, ids) == ids
        times.append(int(ns))
    assert hits.keys() == truth.keys() and len(times) == 20 * len(truth)
    ranks = [next((1/i for i, doc in enumerate(hits[q], 1) if doc in relevant), 0)
             for q, relevant in truth.items()]
    tp = sum(len(relevant.intersection(hits[q])) for q, relevant in truth.items())
    print(name, "top1", ranks.count(1), "MRR", round(sum(ranks)/len(ranks), 3),
          "precision", tp, "/", sum(map(len, hits.values())),
          "recall", tp, "/", sum(map(len, truth.values())),
          "p95 µs", sorted(times)[ceil(.95*len(times))-1]/1000)
    for q, relevant in truth.items():
        if set(hits[q]) != relevant:
            print(q, "expected", sorted(relevant), "got", hits[q])
