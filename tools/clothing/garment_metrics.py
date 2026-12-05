"""Print coverage-aware metrics from evaluate_garment_scanner.py records."""

import json
import sys
from pathlib import Path
import numpy as np


def metrics(rows):
    positives = [r for r in rows if r["expected"] != "unknown"]
    issued = [r for r in rows if r["prediction"] is not None]
    correct = sum(r["prediction"] == r["expected"] for r in issued)
    wrong = len(issued) - correct
    per_class = []
    for c in sorted({r["expected"] for r in positives}):
        truth = sum(r["expected"] == c for r in positives)
        predicted = sum(r["prediction"] == c for r in issued)
        hits = sum(r["expected"] == r["prediction"] == c for r in issued)
        p = hits / predicted if predicted else 0
        recall = hits / truth
        f1 = 2 * hits / (truth + predicted)
        per_class.append((c, truth, p, recall, f1))
    times = [r["ms"] for r in rows]
    summary = (
        f"{correct}/{len(positives)} correct known labels; macro-F1 "
        f"{np.mean([r[-1] for r in per_class]):.3f}; "
        f"{len(rows)-len(issued)}/{len(rows)} abstentions; {wrong} false labels; "
        f"host mean/p95 {np.mean(times):.0f}/{np.percentile(times,95):.0f} ms."
    )
    return summary, per_class


if __name__ == "__main__":
    data = json.loads(Path(sys.argv[1]).read_text())
    for split in dict.fromkeys(r["split"] for r in data):
        summary, cats = metrics([r for r in data if r["split"] == split])
        print(split, summary)
        for label, n, p, r, f in cats:
            print(f"| {label} | {n} | {p:.2f} | {r:.2f} | {f:.2f} |")
