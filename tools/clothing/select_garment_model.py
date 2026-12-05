"""Select the precision-qualified candidate and test independent detector agreement.

Usage: python select_garment_model.py WORK lite tuned
Reads only calibration and selection records; benchmark results have no vote.
"""

import json
import sys
from pathlib import Path
import numpy as np
from garment_data import FAMILIES

work = Path(sys.argv[1])
locator = json.loads((work / "locators.json").read_text())


def evaluate(policy, split, threshold, agreement):
    correct = wrong = 0
    extra_correct = extra_wrong = 0
    for row in policy["records"]:
        if row["split"] != split or not row["valid"]:
            continue
        a = np.asarray(row["logits"]) / policy["temperature"]
        p = np.exp(a - a.max())
        p /= p.sum()
        cls = int(p.argmax())
        if cls == 11 or np.bincount(FAMILIES, weights=p).argmax() != FAMILIES[cls]:
            continue
        direct = p[cls] >= threshold
        det = locator[row["source"]]
        corroborated = (
            det is not None
            and det[0] == cls
            and 0.8 <= det[1] < 0.96
            and p[cls] >= agreement
        )
        if direct or corroborated:
            hit = cls == row["label"]
            correct += hit
            wrong += not hit
            if not direct:
                extra_correct += hit
                extra_wrong += not hit
    return int(correct), int(wrong), int(extra_correct), int(extra_wrong)


options = []
for name in sys.argv[2:]:
    policy = json.loads((work / (name + ".json")).read_text())
    # Calibration sets the confidence floors. Use selection only to compare policies.
    thresholds = [policy["threshold"]]
    thresholds.extend(t for t in [0.90, 0.95, 0.98] if t > thresholds[0])
    for threshold in thresholds:
        agreement = 1.0
        for candidate in [0.50, 0.60, 0.70, 0.80]:
            _, _, hit, miss = evaluate(policy, "calibrate", threshold, candidate)
            if hit + miss >= 12 and hit / (hit + miss) >= 0.95:
                agreement = candidate
                break
        for corroboration in sorted({agreement, 1.0}):
            cal = evaluate(policy, "calibrate", threshold, corroboration)
            val = evaluate(policy, "select", threshold, corroboration)
            if min(cal[0], val[0]) < 8:
                continue
            precision = min(cal[0] / sum(cal[:2]), val[0] / sum(val[:2]))
            options.append(
                (
                    precision >= 0.95,
                    val[0] if precision >= 0.95 else precision,
                    -val[1],
                    corroboration,
                    name,
                    threshold,
                    cal,
                    val,
                )
            )
if not options:
    raise ValueError("No supported operating point")
qualified, _, _, agreement, name, threshold, cal, val = max(options)
result = dict(
    name=name,
    threshold=float(threshold),
    agreement=float(agreement),
    precision_qualified=bool(qualified),
    calibration=cal,
    selection=val,
)
print(json.dumps(result))
(work / "operating_point.json").write_text(json.dumps(result))
