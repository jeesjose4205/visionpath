"""Fit classification and box regression heads on frozen ImageNet features."""

import argparse
import json
import time
from pathlib import Path

import numpy as np
import tensorflow as tf
from PIL import Image
from tensorflow.python.framework.convert_to_constants import (
    convert_variables_to_constants_v2,
)
from garment_data import SIDE, LABELS, FAMILIES, letterbox, file

parser = argparse.ArgumentParser()
parser.add_argument("root", type=Path)
parser.add_argument("work", type=Path)
parser.add_argument("architecture", choices=["mobile", "lite", "tuned"])
args = parser.parse_args()
work, name = args.work, args.architecture
rows = json.loads((work / "views.json").read_text())
tf.keras.utils.set_random_seed(471)
tf.config.threading.set_intra_op_parallelism_threads(4)
tf.config.threading.set_inter_op_parallelism_threads(1)
if name in ("mobile", "tuned"):
    base = tf.keras.applications.MobileNetV3Small(
        input_shape=(SIDE, SIDE, 3), weights=None, pooling="avg", include_top=False
    )
    base.load_weights(str(args.root / "v3.h5"))
    if name == "tuned":
        # Preserve coarse spatial layout (collar, waist and hem) in the fitted head.
        grid = tf.keras.layers.AveragePooling2D(3, strides=2)(base.layers[-2].output)
        summary = tf.keras.layers.Concatenate()(
            [base.output, tf.keras.layers.Flatten()(grid)]
        )
        base = tf.keras.Model(base.input, summary)

    @tf.function(reduce_retracing=True)
    def features(x):
        return base(x, training=False)

    if name == "tuned":
        cut = base.get_layer("expanded_conv_9_add").output
        trunk = tf.keras.Model(base.input, cut)
        tail = tf.keras.Model(cut, base.output)
else:
    base = tf.saved_model.load(str(args.root / "lite0-source"), tags=[])

    @tf.function(reduce_retracing=True)
    def features(x):
        return base.signatures["default"](images=x / 255.0)["default"]


train = [r for r in rows if r["split"] == "train"]
embeddings, targets = [], []
for start in range(0, len(train), 24):
    images = []
    for row in train[start : start + 24]:
        image = Image.open(work / row["view"])
        rgb, offset, scale = letterbox(image)
        coords = np.asarray(row["box"]) * np.tile(image.size, 2)
        targets.append((coords * scale + np.tile(offset, 2)) / SIDE)
        images.append(rgb)
    tensor = tf.cast(images, tf.float32)
    embeddings.extend(
        (trunk(tensor, training=False) if name == "tuned" else features(tensor)).numpy()
    )
x = np.asarray(embeddings, np.float32)
if name == "tuned":
    # Cache the frozen trunk. Fine-tune the last inverted residual block on real garments.
    y = np.array([r["label"] for r in train])
    train_head = tf.keras.layers.Dense(len(LABELS))
    opt = tf.keras.optimizers.Adam(0.0003)
    weights = np.clip(
        (len(y) / len(LABELS) / np.bincount(y, minlength=12).clip(1)) ** 0.5, 0.5, 3
    )
    rng = np.random.default_rng(471)

    @tf.function(reduce_retracing=True)
    def step(inputs, labels, weight):
        with tf.GradientTape() as tape:
            logits = train_head(tail(inputs, training=False))
            ce = tf.nn.sparse_softmax_cross_entropy_with_logits(
                labels=labels, logits=logits
            )
            loss = tf.reduce_mean(weight * ce)
        variables = tail.trainable_variables + train_head.trainable_variables
        opt.apply_gradients(zip(tape.gradient(loss, variables), variables))

    for epoch in range(10):
        for batch in np.array_split(rng.permutation(len(y)), max(1, len(y) // 48)):
            step(x[batch], y[batch], weights[y[batch]].astype(np.float32))
    x = np.concatenate(
        [
            tail(v, training=False).numpy()
            for v in np.array_split(x, max(1, len(x) // 32))
        ]
    )
mean = x.mean(0)
std = np.maximum(x.std(0), 0.1)
z = (x - mean) / std
y = np.array([r["label"] for r in train])
# Fit a regularized multinomial garment head and ridge box regressor.
head = tf.keras.layers.Dense(len(LABELS))
opt = tf.keras.optimizers.Adam(0.003)
rng = np.random.default_rng(471)
for epoch in range(24):
    for batch in np.array_split(rng.permutation(len(y)), max(1, len(y) // 96)):
        with tf.GradientTape() as tape:
            logits = head(z[batch])
            loss = tf.reduce_mean(
                tf.nn.sparse_softmax_cross_entropy_with_logits(
                    labels=y[batch], logits=logits
                )
            )
            loss += 0.0006 * tf.reduce_sum(head.kernel**2)
        opt.apply_gradients(
            zip(tape.gradient(loss, head.trainable_variables), head.trainable_variables)
        )
boxes = np.asarray(targets, np.float32)
center = boxes.mean(0)
reg = np.linalg.solve(
    z.T @ z + 150 * np.eye(z.shape[1]), z.T @ (boxes - center)
).astype(np.float32)


@tf.function(input_signature=[tf.TensorSpec([1, SIDE, SIDE, 3], tf.float32)])
def model(rgb):
    embedding = (features(rgb) - mean) / std
    return tf.concat([head(embedding), embedding @ reg + center], axis=1)


frozen = convert_variables_to_constants_v2(model.get_concrete_function())
converter = tf.lite.TFLiteConverter.from_concrete_functions([frozen])
converter.optimizations = [tf.lite.Optimize.DEFAULT]
converter.target_spec.supported_types = [tf.float16]
path = work / (name + ".tflite")
path.write_bytes(converter.convert())
i = tf.lite.Interpreter(model_path=str(path), num_threads=2)
i.allocate_tensors()


def run(image):
    rgb, offset, k = letterbox(image)
    i.set_tensor(i.get_input_details()[0]["index"], rgb[None].astype(np.float32))
    i.invoke()
    out = i.get_tensor(i.get_output_details()[0]["index"])[0]
    box = np.clip((out[12:] * SIDE - np.tile(offset, 2)) / k, 0, np.tile(image.size, 2))
    return out[:12], box


records = []
for row in rows:
    if row["split"] == "train":
        continue
    image = Image.open(work / row["view"])
    start = time.perf_counter()
    scene, box = run(image)
    l, t, r, b = np.rint(box).astype(int)
    valid = min(r - l, b - t) >= 12
    crop = run(image.crop((l, t, r, b)))[0] if valid else scene
    records.append(
        dict(
            split=row["split"],
            source=row["source"],
            label=row["label"],
            logits=(0.3 * scene + 0.7 * crop).tolist(),
            valid=bool(valid),
            ms=1000 * (time.perf_counter() - start),
        )
    )


def probs(rec, temp):
    a = np.array(rec["logits"]) / temp
    exp = np.exp(a - a.max())
    return exp / exp.sum()


cal = [r for r in records if r["split"] == "calibrate"]
temp = min(
    np.arange(0.7, 3.05, 0.05),
    key=lambda v: -sum(np.log(probs(r, v)[r["label"]]) for r in cal),
)


def predict(r, threshold):
    p = probs(r, temp)
    cls = int(p.argmax())
    fam = np.bincount(FAMILIES, weights=p)
    return (
        cls
        if r["valid"]
        and cls != 11
        and p[cls] >= threshold
        and FAMILIES[cls] == fam.argmax()
        else -1
    )


threshold = 1.0
for cutoff in np.arange(0.70, 1, 0.01):
    guesses = [(r["label"], predict(r, cutoff)) for r in cal]
    issued = [(a, b) for a, b in guesses if b >= 0]
    if len(issued) >= 8 and sum(a == b for a, b in issued) / len(issued) >= 0.95:
        threshold = float(cutoff)
        break
for r in records:
    r["prediction"] = predict(r, threshold)
(work / (name + ".json")).write_text(
    json.dumps(dict(temperature=temp, threshold=threshold, records=records))
)
for split in ["select", "benchmark", "holdout"]:
    items = [r for r in records if r["split"] == split]
    print(
        split,
        len(items),
        sum(r["prediction"] == r["label"] for r in items),
        sum(r["prediction"] >= 0 and r["prediction"] != r["label"] for r in items),
        flush=True,
    )
