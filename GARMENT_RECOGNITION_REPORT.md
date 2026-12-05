# On-device garment recognition

## Baseline and ground truth

The earlier 60-image evaluation yielded 9 correct broad labels, 1 incorrect label and 50 abstentions. Its unconditioned Wargon centre/full passes resolved only two of those images correctly. The YOLOS detector at its 0.80 candidate cutoff issued several incorrect labels; the high-confidence fallback intentionally withheld many predictions. The model’s retail-product training domain, squashing an arbitrary portrait rectangle to a square and including the room around the item all differ from the worn garments supplied by a camera. The benchmark does not isolate a single cause for every miss. No tensor-shape or label-index mismatch was established.

Fashionpedia annotates a shirt/blouse group, a top/T-shirt/sweatshirt group and a pants group. A subtype prediction cannot be verified from those group labels alone. Results below use one target per photograph. A separate catalogue check has explicit shirt, T-shirt and dress labels. The original 60 photographs were reserved before selecting additional held-out photographs.

## Implementation

The compact model takes upright RGB from the existing YUV rotation pipeline. It preserves aspect ratio with neutral padding. A first pass predicts a garment rectangle and class logits. The scanner maps the rectangle from padded coordinates to the original frame and runs a second classification on that region. Fused logits weight the scene 30% and the garment 70%. Temperature scaling and an acceptance threshold are fitted on separate calibration photos. A leaf must also belong to the most probable family after aggregating probability mass across upper wear, lower wear, outerwear, full-body garments and other. Tiny or invalid regions, strong other-class evidence and extreme exposure can withhold a result.

For accepted tops, shirts/blouses and trousers, Wargon may refine the label on the predicted region to a compatible subtype. A plausible region with ambiguous classifier evidence can use the existing conservative fallback. Independently sampled colour is combined with type only for display and speech. Two distinct camera observations must agree on garment type. Colour variations from auto exposure do not independently trigger repeated speech. Duplicate callbacks carrying the same frame cannot confirm a prediction. A dark or overexposed view clears the previous result. The screen, activation gesture and voice interface remain in place.

## Training and reproduction

The training partition contains 3,714 photos and 7,428 augmented views. The disjoint calibration and model-selection partitions contain 394 and 338 photos respectively. On the 448-pixel matched baseline, the previous scanner identified 10/60 worn garments (one false label), 12/184 known garments in the 202-photo holdout (ten false labels across all 202 views) and 11/12 catalogue products (zero false labels).

Use the official Fashionpedia train and validation archives and their instance annotations. The data preparation script records the source photograph, URL, annotation and image licence ID. Training uses CC BY or public-domain-marked source images, random context around annotated garment boxes and brightness jitter. Each photograph belongs to one split only. The same training photograph can contribute two augmented views within training. No evaluation images are distributed. Fashionpedia provides the annotations under CC BY 4.0; image licences vary by source. [Dataset and terms](https://fashionpedia.github.io/home/data_license.html)

MobileNetV3Small uses Keras ImageNet weights. EfficientNet-Lite0 uses TensorFlow's pretrained feature-vector module. Both candidates fit a garment-specific multinomial head and box regressor. The fine-tuned MobileNetV3 variant also updates its final inverted residual block using cached trunk features. The converters freeze the resulting graph and export standard LiteRT operations with float16 weight storage and float32 inputs/outputs. No cloud inference is used. [Keras MobileNet](https://keras.io/api/applications/mobilenet/) · [EfficientNet-Lite0](https://tfhub.dev/tensorflow/efficientnet/lite0/feature-vector/2)

From the project root, run the following with TensorFlow, Pillow, numpy and ijson installed. Place Keras's no-top 1.0 MobileNetV3Small weights at DATA/v3.h5 and extract the TensorFlow Lite0 feature-vector SavedModel to DATA/lite0-source.

```text
python tools/clothing/garment_data.py DATA WORK --train-archive DATA/train2020.zip
python tools/clothing/fit_garments.py DATA WORK tuned
python tools/clothing/fit_garments.py DATA WORK lite
python tools/clothing/evaluate_garment_scanner.py WORK DATA lite WORK/locators.json --locators
python tools/clothing/select_garment_model.py WORK lite tuned
python tools/clothing/package_garment_model.py WORK
python tools/clothing/evaluate_garment_scanner.py WORK DATA ARCH results.json
python tools/clothing/garment_metrics.py results.json
```

## Device verification

The Android release build completed in 436.0 seconds and produced [app-release.apk](build/app/outputs/flutter-apk/app-release.apk). Android SDK apksigner verification succeeded. The build uses the project's configured debug signing key. The model and attribution notice extracted from the APK matched the evaluated assets byte for byte.

The packaged EfficientNet-Lite0 graph was loaded and allocated with a host LiteRT interpreter. It exposes one float32 RGB input of shape [1,160,160,3] and one float32 output of shape [1,16]. Both expose no integer quantization scale or zero point. Tensor inspection found 106 float16 tensors, 173 float32 tensors and one int32 tensor. The last four output values encode the garment rectangle. One inference on the source view and another on that rectangle are required before acceptance.

The worn-garment tests simulate aiming the phone at one garment. The evaluator uses the annotated box to prepare an input with 20% surrounding context. It then discards the annotation before running the scanner, which must estimate its own region. These results do not establish accuracy for finding a garment anywhere in an uncropped room or for a blind user aiming a physical camera. The evaluation cannot establish accuracy for polos, kurtas, sarees or salwar kameez because those categories have no distinct ground truth here.

The official Android SDK ADB executable found no attached Android phone during development. No Android latency, memory or thermal measurements are available. Native inference emits Android trace sections named VisionPath/garment_region, VisionPath/clothing_type and VisionPath/clothing_locator. These support profiling the actual stages during a future physical-camera run. Host measurements exclude camera delivery, speech and the second observation needed for confirmation.

## Measured results

The updated scanner identified 12 of 60 worn garments. The requested 80% target would require 48. Eight of the 12 correct labels were dresses. It identified none of the ten jackets or ten shirts/blouses. On the separate holdout, 15 of 25 issued labels were correct (60% precision). The additional region model localized aimed garments more reliably than it identified them. On the 262 natural worn/accessory views, 246 passed through the expensive fallback. These results do not support dependable real-world garment naming or a handset latency guarantee.

All 533 Flutter tests passed. The analyzer reported 369 informational findings, zero warnings and zero errors. Automated host regression checks covered 394 evaluated views, including 60 severely dark variants and 60 centrally occluded variants. The per-photo CSV records each prediction and abstention. The stress variants reuse benchmark photographs and do not increase the independent sample count.

Accuracy below counts abstentions on known garments as misses. Macro-F1 is the unweighted mean over represented garment classes. A prediction on an accessory counts as a false label. Macro-F1 uses zero for unissued classes. The holdout contains 184 garments and 18 accessory negatives. A public validation split supplies both photo-disjoint sets. Catalogue results use literal subtype labels.

| Evaluation | System | Correct known labels | Macro-F1 | Abstained | False labels | Host mean / p95 |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| benchmark | Previous | 10/60 (16.7%) | 0.215 | 49/60 (81.7%) | 1 | 1883 / 2439 ms |
| benchmark | Updated | 12/60 (20.0%) | 0.257 | 47/60 (78.3%) | 1 | 1778 / 2403 ms |
| holdout | Previous | 12/184 (6.5%) | 0.080 | 180/202 (89.1%) | 10 | 1829 / 2300 ms |
| holdout | Updated | 15/184 (8.2%) | 0.102 | 177/202 (87.6%) | 10 | 1772 / 2857 ms |
| catalogue | Previous | 11/12 (91.7%) | 0.952 | 1/12 (8.3%) | 0 | 727 / 1679 ms |
| catalogue | Updated | 11/12 (91.7%) | 0.952 | 1/12 (8.3%) | 0 | 758 / 1934 ms |
| dark | Updated | 0/60 (0.0%) | 0.000 | 60/60 (100.0%) | 0 | 11 / 13 ms |
| occluded | Updated | 1/60 (1.7%) | 0.030 | 59/60 (98.3%) | 0 | 1688 / 2291 ms |

On Fashionpedia the expected label is the annotated category. A compatible spoken subtype projects back to its source category. The catalogue separately scores the exact spoken label. Host latency measures one view, including any fallback calls, under workstation load. Dark and occluded variants use 1% brightness and a grey mask across the middle half respectively. The historical 9/60 and this rerun can differ because the harness caps the long side at 448 pixels before inference.

| Evaluation | Class | Support | Precision | Recall |
| --- | --- | ---: | ---: | ---: |
| benchmark | dress | 10 | 0.889 | 0.800 |
| benchmark | jacket | 10 | 0.000 | 0.000 |
| benchmark | shirt or blouse | 10 | 0.000 | 0.000 |
| benchmark | skirt | 10 | 1.000 | 0.200 |
| benchmark | top | 10 | 1.000 | 0.100 |
| benchmark | trousers | 10 | 1.000 | 0.100 |
| holdout | cardigan | 8 | 0.000 | 0.000 |
| holdout | coat | 18 | 0.000 | 0.000 |
| holdout | dress | 18 | 0.533 | 0.444 |
| holdout | jacket | 18 | 0.000 | 0.000 |
| holdout | shirt or blouse | 18 | 0.000 | 0.000 |
| holdout | shorts | 18 | 0.000 | 0.000 |
| holdout | skirt | 18 | 1.000 | 0.111 |
| holdout | sweater | 15 | 0.000 | 0.000 |
| holdout | top | 18 | 0.000 | 0.000 |
| holdout | trousers | 18 | 1.000 | 0.278 |
| holdout | vest | 17 | 0.000 | 0.000 |
| catalogue | T-shirt | 1 | 1.000 | 1.000 |
| catalogue | dress | 7 | 1.000 | 1.000 |
| catalogue | shirt | 4 | 1.000 | 0.750 |

### Host processing time by inference path

| Path | Views | Mean | p95 |
| --- | ---: | ---: | ---: |
| exposure | 1 | 29 ms | 29 ms |
| fallback | 246 | 1885 ms | 2740 ms |
| other | 14 | 58 ms | 106 ms |
| specialist | 1 | 57 ms | 57 ms |

The learned region had mean intersection-over-union 0.718 over 243 aimed garment views. 94.2% reached IoU 0.50.

### Model selection

| Backbone | Calibration fit | Selection photos | Direct correct | Direct false |
| --- | --- | ---: | ---: | ---: |
| lite | T=2.50, cutoff=0.85 | 338 | 26 | 2 |
| tuned | T=3.00, cutoff=1.00 | 338 | 0 | 0 |

The packaged candidate is **lite**. Its temperature is 2.50, direct acceptance cutoff is 0.95 and corroboration cutoff is 0.80 (1.0 disables corroboration). Selection at the chosen operating point yielded 14 correct and 0 false eligible decisions before legacy fallback. Calibration and selection exclude the 60 benchmark and 202 holdout photos.

Package size of the additional graph is 6,789,104 bytes. SHA-256: `ed446d9eddfbe8ba8ad8c407bee5c2211d63ca16744cfe0b393e378376f01a5b`. See [per-photo outputs](tools/clothing/garment_benchmark_results.csv).
