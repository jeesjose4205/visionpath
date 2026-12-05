"""Package a selected graph, matching calibration, and training-source attribution."""

import hashlib
import json
import re
import shutil
import sys
from pathlib import Path

work = Path(sys.argv[1])
project = Path(__file__).resolve().parents[2]
assets = project / "android/app/src/main/assets"
selected = json.loads((work / "operating_point.json").read_text())
name = selected["name"]
policy = json.loads((work / f"{name}.json").read_text())
if not selected["precision_qualified"]:
    raise ValueError("No candidate reached the model-selection precision target")
graph = work / f"{name}.tflite"
digest = hashlib.sha256(graph.read_bytes()).hexdigest()
source = project / "lib/services/clothing_classifier.dart"
dart = source.read_text(encoding="utf8")
for key, value in [
    ("garmentTemperature", policy["temperature"]),
    ("garmentThreshold", selected["threshold"]),
    ("garmentAgreement", selected["agreement"]),
]:
    dart, count = re.subn(rf"({key}\s*=\s*)[.0-9]+", rf"\g<1>{round(value,6)}", dart)
    if count != 1:
        raise ValueError(f"Expected one Dart constant for {key}")
source.write_text(dart, encoding="utf8")
shutil.copyfile(graph, assets / "garment_region.tflite")

views = json.loads((work / "views.json").read_text())
licenses = {
    0: "https://creativecommons.org/licenses/by/2.0/",
    6: "https://creativecommons.org/publicdomain/mark/1.0/",
}
images = {
    (r["source"], r["url"], licenses[r["license"]])
    for r in views
    if r["split"] in ("train", "calibrate", "select")
}
backbone = (
    "TensorFlow EfficientNet-Lite0 feature-vector v2, "
    "https://tfhub.dev/tensorflow/efficientnet/lite0/feature-vector/2"
    if name == "lite"
    else "Keras MobileNetV3Small ImageNet 1.0, https://keras.io/api/applications/mobilenet/"
)
notice = [
    "VisionPath on-device garment and bounding-box model",
    backbone,
    "Pretrained backbone: Apache License 2.0. See clothing_type_LICENSE.txt.",
    "Adaptations: garment logits, region regression, mobile conversion and calibration.",
    "Fashionpedia annotations: Fashionpedia Consortium, CC BY 4.0.",
    "https://fashionpedia.github.io/home/data_license.html",
    f"LiteRT graph SHA-256: {digest}",
    "Input: float32 RGB [1,160,160,3], 0..255, aspect-preserving grey padding.",
    "Output: float32 [1,16]: 12 logits followed by padded normalized left,top,right,bottom.",
    "Class order: shirt or blouse, top, sweater, cardigan, jacket, vest, trousers, shorts, skirt, coat, dress, unknown.",
    "Float16 constant storage; float32 inference interface.",
    "Source photographs used for training, calibration and operating-point selection:",
]
notice.extend(" | ".join(image) for image in sorted(images))
(assets / "garment_region_NOTICE.txt").write_text(
    "\n".join(notice) + "\n", encoding="utf8"
)
print(name, digest, graph.stat().st_size)
