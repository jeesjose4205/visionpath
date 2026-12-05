"""Check a fresh deployed-model evaluation against the committed photo results."""

import csv
import json
import sys
from pathlib import Path

reference = {}
with Path(__file__).with_name("garment_benchmark_results.csv").open(
    encoding="utf8", newline=""
) as f:
    for row in csv.DictReader(f):
        if row["system"] == "updated":
            reference[row["split"], row["photo"]] = (
                row["source_label"],
                row["predicted_source_label"] or None,
            )
run = json.loads(Path(sys.argv[1]).read_text())
observed = {(r["split"], r["source"]): (r["expected"], r["prediction"]) for r in run}
if observed.keys() != reference.keys() or len(run) != len(observed):
    raise AssertionError(
        "The evaluation is incomplete or uses a different photo split."
    )
for key, (expected, _) in reference.items():
    if observed[key][0] != expected:
        raise AssertionError(f"Changed ground truth for {key}")

for split in ("benchmark", "holdout", "catalogue", "occluded", "dark"):

    def counts(data):
        rows = [v for (group, _), v in data.items() if group == split]
        return (
            sum(label == pred for label, pred in rows),
            sum(pred is not None and label != pred for label, pred in rows),
        )

    previous, current = counts(reference), counts(observed)
    if current[0] < previous[0] or current[1] > previous[1]:
        raise AssertionError(
            f"{split} correct/false: reference {previous}, observed {current}"
        )
    if split == "dark" and current != (0, 0):
        raise AssertionError("A severely underexposed view produced a garment label.")
    print(f"{split}: {current[0]} correct, {current[1]} false")
