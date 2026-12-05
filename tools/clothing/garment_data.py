"""Prepare photo-disjoint Fashionpedia views. Requires Pillow, numpy and ijson.
Use official train2020.zip, instances_attributes_train2020.json, val_test2020.zip
and instances_attributes_val2020.json. No benchmark photo is used for fitting.
"""

import argparse
import hashlib
import io
import json
import random
import zipfile
from collections import Counter, defaultdict
from pathlib import Path

import ijson
import numpy as np
from PIL import Image, ImageEnhance

LABELS = [
    "shirt or blouse",
    "top",
    "sweater",
    "cardigan",
    "jacket",
    "vest",
    "trousers",
    "shorts",
    "skirt",
    "coat",
    "dress",
    "unknown",
]
FAMILIES = [0, 0, 0, 0, 2, 0, 1, 1, 1, 2, 3, 4]
SIDE = 160
BENCH = [0, 1, 4, 6, 8, 10]


def letterbox(image, side=SIDE):
    w, h = image.size
    k = side / max(w, h)
    dx, dy = (side - w * k) / 2, (side - h * k) / 2
    resized = image.transform(
        (side, side),
        Image.Transform.AFFINE,
        (1 / k, 0, -dx / k, 0, 1 / k, -dy / k),
        Image.Resampling.BILINEAR,
        fillcolor=(127, 127, 127),
    )
    return np.asarray(resized), np.array([dx, dy]), k


def file(root, name):
    path = root / name
    return path if path.exists() else root / (name + ".download")


def split_id(name):
    return int(hashlib.sha256(name.encode()).hexdigest()[:8], 16) % 100


def annotation_rows(root, training):
    name = "train" if training else "val"
    source = file(root, "instances_attributes_" + name + "2020.json")
    with source.open("rb") as f:
        photos = {int(p["id"]): p for p in ijson.items(f, "images.item")}
    rows = []
    with source.open("rb") as f:
        for a in ijson.items(f, "annotations.item", use_float=True):
            photo = photos[a["image_id"]]
            if training and photo["license"] not in (0, 6):
                continue
            c = a["category_id"]
            if c >= 11 and c not in (13, 19, 21, 23):  # hats, shoes, bags etc.
                continue
            if min(a["bbox"][2:]) < 60:
                continue
            rows.append((a["id"], photo, min(c, 11), a["bbox"]))
    return sorted(rows, key=lambda row: row[0])


def prepare(root, work, train_archive=None):
    work.mkdir(exist_ok=True, parents=True)
    output = []
    val_names = set()
    for training in [False, True]:
        rows = annotation_rows(root, training)
        limits = Counter()
        seen = set()
        # Replicate the original benchmark order before choosing extra holdouts.
        splits = (
            ["train", "calibrate", "select"] if training else ["benchmark", "holdout"]
        )
        archive = file(root, "train2020.zip" if training else "val_test2020.zip")
        if training and train_archive is not None:
            archive = train_archive
        with zipfile.ZipFile(archive) as z:
            files = {Path(n).name: n for n in z.namelist() if n.endswith(".jpg")}
            for split in splits:
                cap = {
                    "benchmark": 10,
                    "holdout": 18,
                    "train": 600,
                    "calibrate": 40,
                    "select": 35,
                }[split]
                candidates = list(rows)
                if split != "benchmark":
                    random.Random(471).shuffle(candidates)
                for aid, photo, cls, bbox in candidates:
                    name = photo["file_name"]
                    if name in seen or name not in files or limits[split, cls] >= cap:
                        continue
                    if training and name in val_names:
                        continue
                    if split == "benchmark" and cls not in BENCH:
                        continue
                    if training:
                        bucket = split_id(name)
                        actual = (
                            "calibrate"
                            if bucket < 14
                            else "select" if bucket < 25 else "train"
                        )
                        if split != actual:
                            continue
                    seen.add(name)
                    if not training:
                        val_names.add(name)
                    limits[split, cls] += 1
                    image = Image.open(io.BytesIO(z.read(files[name]))).convert("RGB")
                    x, y, w, h = bbox
                    rng = random.Random(aid)
                    margins = (
                        [rng.uniform(0.15, 0.85), rng.uniform(0.02, 0.14)]
                        if split == "train"
                        else [0.20]
                    )
                    for index, margin in enumerate(margins):
                        ox = (
                            rng.uniform(-0.65, 0.65) * margin * w
                            if training and split == "train"
                            else 0
                        )
                        oy = (
                            rng.uniform(-0.65, 0.65) * margin * h
                            if training and split == "train"
                            else 0
                        )
                        rect = (
                            max(0, round(x - margin * w + ox)),
                            max(0, round(y - margin * h + oy)),
                            min(image.width, round(x + w + margin * w + ox)),
                            min(image.height, round(y + h + margin * h + oy)),
                        )
                        view = image.crop(rect)
                        if split == "train":
                            view = ImageEnhance.Brightness(view).enhance(
                                rng.uniform(0.70, 1.23)
                            )
                        # Lossless, upright RGB crops outside the project. Limit long side to the live cap.
                        view.thumbnail((448, 448), Image.Resampling.BILINEAR)
                        path = work / f"{split}-{aid}-{index}.png"
                        view.save(path, compress_level=1)
                        sw, sh = rect[2] - rect[0], rect[3] - rect[1]
                        box = [
                            (x - rect[0]) / sw,
                            (y - rect[1]) / sh,
                            (x + w - rect[0]) / sw,
                            (y + h - rect[1]) / sh,
                        ]
                        output.append(
                            dict(
                                view=path.name,
                                label=cls,
                                box=np.clip(box, 0, 1).tolist(),
                                split=split,
                                source=name,
                                url=photo["original_url"],
                                license=int(photo["license"]),
                            )
                        )
                print(
                    split, {LABELS[c]: limits[split, c] for c in range(12)}, flush=True
                )
    (work / "views.json").write_text(json.dumps(output))
    sources = defaultdict(set)
    for row in output:
        sources[row["split"]].add(row["source"])
    for s, names in sources.items():
        assert all(
            not names.intersection(other) for key, other in sources.items() if key != s
        )


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("root", type=Path)
    ap.add_argument("work", type=Path)
    ap.add_argument("--train-archive", type=Path)
    args = ap.parse_args()
    prepare(args.root, args.work, args.train_archive)
