"""Evaluate the deployed two-pass RGB model and compatible subtype refinement."""

import json
import sys
import time
from pathlib import Path

import numpy as np
from PIL import Image, ImageEnhance, ImageDraw
import tensorflow as tf
from garment_data import LABELS, FAMILIES, letterbox

work, data, architecture = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
assets = Path(__file__).resolve().parents[2] / "android/app/src/main/assets"
policy = (
    {}
    if "--locators" in sys.argv
    else json.loads((work / (architecture + ".json")).read_text())
)


if (work / "operating_point.json").exists() and "--locators" not in sys.argv:
    chosen = json.loads((work / "operating_point.json").read_text())
    if chosen["name"] == architecture:
        policy.update(threshold=chosen["threshold"], agreement=chosen["agreement"])


def load(path):
    model = tf.lite.Interpreter(model_path=str(path), num_threads=2)
    model.allocate_tensors()

    def invoke(arr):
        model.set_tensor(
            model.get_input_details()[0]["index"], arr[None].astype("float32")
        )
        model.invoke()
        return model.get_tensor(model.get_output_details()[0]["index"])[0]

    return invoke


predict = None if "--locators" in sys.argv else load(work / (architecture + ".tflite"))
wargon = load(assets / "clothing_type.tflite")
subtypes = {
    0: {1: "blouse", 13: "shirt"},
    1: {17: "T-shirt", 21: "training top"},
    6: {6: "jeans"},
}

names = [
    "blazer",
    "blouse",
    "cardigan",
    "dress",
    "hoodie",
    "jacket",
    "jeans",
    "nightgown",
    "outerwear",
    "pajamas",
    "rain jacket",
    "rain trousers",
    "robe",
    "shirt",
    "shorts",
    "skirt",
    "sweater",
    "T-shirt",
    "tank top",
    "tights",
    "top",
    "training top",
    "trousers",
    "tunic",
    "vest",
    "winter jacket",
    "winter trousers",
]


def sample(im, side, rect=None, pad=False):
    # Match the Flutter half-pixel RGB sampler, including channel rounding.
    w, h = im.size
    l, t, r, b = (0, 0, w, h) if rect is None else rect
    rw, rh = r - l, b - t
    sx, sy = (max(rw, rh),) * 2 if pad else (rw, rh)
    u = (np.arange(side) + 0.5) * sx / side - (sx - rw) / 2
    v = (np.arange(side) + 0.5) * sy / side - (sy - rh) / 2
    x = np.clip(l + u - 0.5, 0, w - 1)
    y = np.clip(t + v - 0.5, 0, h - 1)
    ix, iy = x.astype(int), y.astype(int)
    dx, dy = (x - ix)[None, :, None], (y - iy)[:, None, None]
    pixels = np.asarray(im)
    a = (
        pixels[iy[:, None], ix] * (1 - dx)
        + pixels[iy[:, None], np.minimum(ix + 1, w - 1)] * dx
    )
    btm = (
        pixels[np.minimum(iy + 1, h - 1)[:, None], ix] * (1 - dx)
        + pixels[np.minimum(iy + 1, h - 1)[:, None], np.minimum(ix + 1, w - 1)] * dx
    )
    rgb = np.floor(a * (1 - dy) + btm * dy + 0.5)
    if pad:
        rgb[(v < 0) | (v >= rh), :] = 127
        rgb[:, (u < 0) | (u >= rw)] = 127
    return rgb.astype(np.float32)


def old_type(im, rect=None):
    logits = wargon(sample(im, 224, rect) / 127.5 - 1)
    return (
        names[logits.argmax()]
        if 1 / np.exp(logits - logits.max()).sum() >= 0.55
        else None
    )


locator = tf.lite.Interpreter(
    model_path=str(assets / "clothing_locator.tflite"), num_threads=2
)
locator.allocate_tensors()


def locate(im):
    x = (
        sample(im, 320) / 255 - np.array([0.485, 0.456, 0.406], np.float32)
    ) / np.array([0.229, 0.224, 0.225], np.float32)
    locator.set_tensor(locator.get_input_details()[0]["index"], x[None])
    locator.invoke()
    logits, boxes = [
        locator.get_tensor(o["index"])[0] for o in locator.get_output_details()
    ]
    prob = np.exp(logits - logits.max(1, keepdims=True))
    prob /= prob.sum(1, keepdims=True)
    candidates = []
    for row, (cx, cy, bw, bh) in zip(prob, boxes):
        c = int(row.argmax())
        v = row[c]
        if (
            c < 11
            and v >= 0.8
            and abs(cx - 0.5) <= bw / 2
            and abs(cy - 0.5) <= bh / 2
            and bw * bh >= 0.1
        ):
            candidates.append(
                (
                    v * bw * bh,
                    v,
                    c,
                    (
                        cx - 0.58 * bw,
                        cy - 0.58 * bh,
                        cx + 0.58 * bw,
                        cy + 0.58 * bh,
                    ),
                )
            )
    return max(candidates) if candidates else None


def legacy(im, corroborate=None):
    w, h = im.size
    word = old_type(im, (0.1 * w, 0.1 * h, 0.9 * w, 0.9 * h))
    if word is None:
        detection = locate(im)
        if detection is not None:
            _, v, c, rect = detection
            word = (
                LABELS[c]
                if v >= 0.96 or c == corroborate
                else old_type(im, tuple(np.clip(rect, 0, 1) * [w, h, w, h]))
            )
        if word is None:
            word = old_type(im)
    mapping = {
        "shirt": "shirt or blouse",
        "blouse": "shirt or blouse",
        "T-shirt": "top",
        "training top": "top",
        "jeans": "trousers",
        "winter jacket": "jacket",
        "rain jacket": "jacket",
    }
    return (mapping.get(word, word), word) if word else None


def classify(im, diagnostics):
    scale = 160 / max(im.size)
    offset = (160 - np.array(im.size) * scale) / 2
    pixels = sample(im, 160, pad=True)
    rgb = np.asarray(im)
    h, w = rgb.shape[:2]
    light = (
        rgb[h * 3 // 10 : h * 7 // 10, w * 3 // 10 : w * 7 // 10].mean(axis=(0, 1))
        @ [0.299, 0.587, 0.114]
        / 255
    )
    if light < 0.018 or light > 0.99:
        diagnostics["path"] = "exposure"
        return None
    scene = predict(pixels)
    box = np.rint(
        np.clip((scene[12:] * 160 - np.tile(offset, 2)) / scale, 0, np.tile(im.size, 2))
    ).astype(int)
    diagnostics["region"] = (box / np.tile(im.size, 2)).tolist()
    if min(box[2:] - box[:2]) < 12:
        diagnostics["path"] = "partial"
        return None
    crop = predict(sample(im, 160, box, pad=True))
    a = (0.3 * scene[:12] + 0.7 * crop[:12]) / policy["temperature"]
    prob = np.exp(a - a.max())
    prob /= prob.sum()
    cls = int(prob.argmax())
    if prob[11] >= 0.80:
        diagnostics["path"] = "other"
        return None
    if (
        cls == 11
        or prob[cls] < policy["threshold"]
        or np.bincount(FAMILIES, weights=prob).argmax() != FAMILIES[cls]
    ):
        diagnostics["path"] = "fallback"
        agree = policy.get("agreement", 1.0)
        compatible = (
            cls != 11 and np.bincount(FAMILIES, weights=prob).argmax() == FAMILIES[cls]
        )
        return legacy(
            im, cls if compatible and agree < 1 and prob[cls] >= agree else None
        )
    diagnostics["path"] = "specialist"
    label = LABELS[cls]
    if cls in subtypes:
        logits = wargon(sample(im, 224, box) / 127.5 - 1)
        if 1 / np.exp(logits - logits.max()).sum() >= 0.55:
            label = subtypes[cls].get(int(logits.argmax()), label)
    return (LABELS[cls], label)


rows = json.loads((work / "views.json").read_text())
if "--locators" in sys.argv:
    detections = {}
    for row in rows:
        if row["split"] not in ("calibrate", "select"):
            continue
        result = locate(Image.open(work / row["view"]))
        detections[row["source"]] = (
            None if result is None else [int(result[2]), float(result[1])]
        )
    Path(sys.argv[4]).write_text(json.dumps(detections))
    sys.exit(0)
outputs = []


def record(split, im, expected, identity, exact=False):
    start = time.perf_counter()
    diagnostics = {}
    result = legacy(im) if "--baseline" in sys.argv else classify(im, diagnostics)
    outputs.append(
        dict(
            split=split,
            source=identity,
            **diagnostics,
            expected=expected,
            prediction=result[1 if exact else 0] if result else None,
            spoken=result[1] if result else None,
            ms=(time.perf_counter() - start) * 1000,
        )
    )


for row in rows:
    if row["split"] not in ("holdout", "benchmark"):
        continue
    im = Image.open(work / row["view"])
    record(row["split"], im, LABELS[row["label"]], row["source"])
    if row["split"] == "benchmark" and "--baseline" not in sys.argv:
        dark = ImageEnhance.Brightness(im).enhance(0.01)
        record("dark", dark, LABELS[row["label"]], row["source"])
        obscured = im.copy()
        ImageDraw.Draw(obscured).rectangle(
            (0, im.height * 0.25, im.width, im.height * 0.75), fill=(127, 127, 127)
        )
        record("occluded", obscured, LABELS[row["label"]], row["source"])
for path in sorted(data.glob("*.webp")):
    if path.stem != "shirt" and not path.stem.startswith("product-"):
        continue
    expected = (
        "shirt"
        if path.stem in ("shirt", "product-85", "product-86", "product-87")
        else "T-shirt" if path.stem == "product-84" else "dress"
    )
    im = Image.open(path).convert("RGB")
    im.thumbnail((448, 448))
    record("catalogue", im, expected, path.name, True)
Path(sys.argv[4]).write_text(json.dumps(outputs, indent=1))
