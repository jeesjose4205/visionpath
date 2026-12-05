"""Write measured benchmark tables and the per-photo audit CSV after evaluation."""

import csv
import hashlib
import json
import sys
from pathlib import Path
import numpy as np
from garment_metrics import metrics

work, old_file, new_file = map(Path, sys.argv[1:4])
project = Path(__file__).resolve().parents[2]
old, new = (json.loads(p.read_text()) for p in (old_file, new_file))
point = json.loads((work / "operating_point.json").read_text())
policy = json.loads((work / (point["name"] + ".json")).read_text())
views = json.loads((work / "views.json").read_text())
views_by_source = {
    v["source"]: v for v in views if v["split"] in ("benchmark", "holdout")
}
audit = Path(__file__).with_name("garment_benchmark_results.csv")
with audit.open("w", newline="", encoding="utf8") as f:
    out = csv.writer(f)
    out.writerow(
        [
            "system",
            "split",
            "photo",
            "source_label",
            "predicted_source_label",
            "spoken_label",
            "path",
            "host_ms",
        ]
    )
    for system, rows in [("previous", old), ("updated", new)]:
        for r in rows:
            out.writerow(
                [
                    system,
                    r["split"],
                    r["source"],
                    r["expected"],
                    r["prediction"] or "",
                    r["spoken"] or "",
                    r.get("path", "legacy"),
                    round(r["ms"], 1),
                ]
            )
lines = [
    "## Measured results",
    "",
    "Accuracy below counts abstentions on known garments as misses. Macro-F1 is the unweighted mean over represented garment classes. A prediction on an accessory counts as a false label. Macro-F1 uses zero for unissued classes. The holdout contains 184 garments and 18 accessory negatives. A public validation split supplies both photo-disjoint sets. Catalogue results use literal subtype labels.",
    "",
    "| Evaluation | System | Correct known labels | Macro-F1 | Abstained | False labels | Host mean / p95 |",
    "| --- | --- | ---: | ---: | ---: | ---: | ---: |",
]
tables = []
for split in ["benchmark", "holdout", "catalogue", "dark", "occluded"]:
    for system, data in [("Previous", old), ("Updated", new)]:
        rows = [r for r in data if r["split"] == split]
        if not rows:
            continue
        _, cats = metrics(rows)
        hits = sum(r["prediction"] == r["expected"] for r in rows)
        abstain = sum(r["prediction"] is None for r in rows)
        count = sum(r["expected"] != "unknown" for r in rows)
        ms = [r["ms"] for r in rows]
        lines.append(
            f"| {split} | {system} | {hits}/{count} ({hits/count:.1%}) | {np.mean([c[4] for c in cats]):.3f} | {abstain}/{len(rows)} ({abstain/len(rows):.1%}) | {len(rows)-abstain-hits} | {np.mean(ms):.0f} / {np.percentile(ms,95):.0f} ms |"
        )
        if system == "Updated" and split in ("benchmark", "holdout", "catalogue"):
            for label, n, precision, recall, _ in cats:
                tables.append(
                    f"| {split} | {label} | {n} | {precision:.3f} | {recall:.3f} |"
                )
lines.extend(
    [
        "",
        "On Fashionpedia the expected label is the annotated category. A compatible spoken subtype projects back to its source category. The catalogue separately scores the exact spoken label. Host latency measures one view, including any fallback calls, under workstation load. Dark and occluded variants use 1% brightness and a grey mask across the middle half respectively. The historical 9/60 and this rerun can differ because the harness caps the long side at 448 pixels before inference.",
        "",
        "| Evaluation | Class | Support | Precision | Recall |",
        "| --- | --- | ---: | ---: | ---: |",
        *tables,
        "",
    ]
)
lines.extend(["### Host processing time by inference path", "",
              "| Path | Views | Mean | p95 |",
              "| --- | ---: | ---: | ---: |"])
natural = [r for r in new if r["split"] in ("benchmark", "holdout")]
for route in sorted({r["path"] for r in natural}):
    times = [r["ms"] for r in natural if r["path"] == route]
    lines.append(f"| {route} | {len(times)} | {np.mean(times):.0f} ms | {np.percentile(times, 95):.0f} ms |")
lines.append("")
ious = []
for r in new:
    if (
        r["split"] not in ("benchmark", "holdout")
        or r["expected"] == "unknown"
        or not r.get("region")
    ):
        continue
    a, b = np.array(r["region"]), np.array(views_by_source[r["source"]]["box"])
    intersection = np.maximum(
        np.minimum(a[2:], b[2:]) - np.maximum(a[:2], b[:2]), 0
    ).prod()
    union = np.maximum(a[2:] - a[:2], 0).prod() + (b[2:] - b[:2]).prod() - intersection
    ious.append(intersection / union)
if ious:
    lines.append(
        f"The learned region had mean intersection-over-union {np.mean(ious):.3f} over {len(ious)} aimed garment views. {np.mean(np.array(ious)>=.5):.1%} reached IoU 0.50."
    )
lines.extend(
    [
        "",
        "### Model selection",
        "",
        "| Backbone | Calibration fit | Selection photos | Direct correct | Direct false |",
        "| --- | --- | ---: | ---: | ---: |",
    ]
)
for name in ["lite", "tuned"]:
    candidate = json.loads((work / (name + ".json")).read_text())
    rows = [r for r in candidate["records"] if r["split"] == "select"]
    correct = sum(r["prediction"] == r["label"] for r in rows)
    wrong = sum(r["prediction"] >= 0 and r["prediction"] != r["label"] for r in rows)
    lines.append(
        f"| {name} | T={candidate['temperature']:.2f}, cutoff={candidate['threshold']:.2f} | {len(rows)} | {correct} | {wrong} |"
    )
graph = project / "android/app/src/main/assets/garment_region.tflite"
lines.extend(
    [
        "",
        f"The packaged candidate is **{point['name']}**. Its temperature is {policy['temperature']:.2f}, direct acceptance cutoff is {point['threshold']:.2f} and corroboration cutoff is {point['agreement']:.2f} (1.0 disables corroboration). Selection at the chosen operating point yielded {point['selection'][0]} correct and {point['selection'][1]} false eligible decisions before legacy fallback. Calibration and selection exclude the 60 benchmark and 202 holdout photos.",
        "",
        f"Package size of the additional graph is {graph.stat().st_size:,} bytes. SHA-256: `{hashlib.sha256(graph.read_bytes()).hexdigest()}`. See [per-photo outputs](tools/clothing/garment_benchmark_results.csv).",
        "",
    ]
)
report = project / "GARMENT_RECOGNITION_REPORT.md"
report.write_text(
    report.read_text(encoding="utf8").split("## Measured results")[0].rstrip()
    + "\n\n"
    + "\n".join(lines),
    encoding="utf8",
)
