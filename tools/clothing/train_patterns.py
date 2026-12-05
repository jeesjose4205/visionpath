"""Train a MobileNetV2 texture head and evaluate the exported LiteRT model.

Arguments: FingerCamera directory and destination .tflite file.
Use the six original class directories from lstearns86/clothing-pattern-dataset.
Consecutive groups of eight captures stay together. Hold out two groups per
class before extracting features or fitting the head.
"""
from pathlib import Path
import sys
import time

import numpy as np
import tensorflow as tf
from PIL import Image

LABELS = ("solid", "striped", "checkered", "floral", "dotted", "zig zag")
SIDE = 128


def train(root, target):
    tf.keras.utils.set_random_seed(427)
    rng = np.random.default_rng(427)
    base = tf.keras.applications.MobileNetV2(input_shape=(SIDE, SIDE, 3), alpha=.35,
                                              weights="imagenet", include_top=False, pooling="avg")
    train_x, train_y, test_x, test_y = [], [], [], []
    for label, directory in enumerate(LABELS):
        files = sorted((root / directory).glob("*.png"))
        if len(files) < 32 or len(files) % 8:
            raise ValueError(f"Incomplete capture groups for {directory}")
        held = set(rng.choice(len(files)//8, 2, replace=False))
        for i, file in enumerate(files):
            rgb = np.asarray(Image.open(file).convert("RGB").resize((SIDE, SIDE), Image.Resampling.BILINEAR),
                             dtype=np.float32) / 127.5 - 1
            if i//8 in held:
                test_x.append(rgb)
                test_y.append(label)
            else:
                for rotated in (rgb, np.rot90(rgb), np.fliplr(rgb)):
                    train_x.append(rotated)
                    train_y.append(label)
    features = np.concatenate([base(np.array(train_x[i:i+16]), training=False).numpy()
                               for i in range(0,len(train_x),16)])
    # Fit a regularized linear discriminant on frozen ImageNet features.
    head = tf.keras.layers.Dense(len(LABELS), activation="softmax",
                                 kernel_regularizer=tf.keras.regularizers.l2(.001))
    model = tf.keras.Sequential([tf.keras.Input((features.shape[1],)),head])
    model.compile(tf.keras.optimizers.Adam(.003), "sparse_categorical_crossentropy")
    for _ in range(35):
        order = rng.permutation(len(features))
        for indices in np.array_split(order, max(1,len(order)//32)):
            model.train_on_batch(features[indices], np.array(train_y)[indices])
    net = tf.keras.Model(base.input, head(base.output))
    converter = tf.lite.TFLiteConverter.from_keras_model(net)
    converter.optimizations = [tf.lite.Optimize.DEFAULT]
    target.write_bytes(converter.convert())
    runner = tf.lite.Interpreter(model_path=str(target),num_threads=2)
    runner.allocate_tensors()
    matrix = np.zeros((6,7),int)
    elapsed = []
    for rgb, label in zip(test_x,test_y):
        runner.set_tensor(runner.get_input_details()[0]["index"],rgb[None])
        start = time.perf_counter()
        runner.invoke()
        elapsed.append(time.perf_counter()-start)
        scores = runner.get_tensor(runner.get_output_details()[0]["index"])[0]
        predicted = int(np.argmax(scores)) if scores.max() >= .65 else 6
        matrix[label,predicted] += 1
    print("rows",LABELS,"columns same plus abstention")
    print(matrix)
    print("median ms",np.median(elapsed)*1000, "bytes",target.stat().st_size)


if __name__ == "__main__":
    train(Path(sys.argv[1]), Path(sys.argv[2]))

