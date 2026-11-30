# VisionPath AI technical audit — preliminary, incomplete

Date: 2026-11-30. This is a limited preliminary audit, not the requested complete file-by-file analysis. Source excerpts and inventories were inspected; most files were not read completely. Findings labelled source-confirmed describe code, not observed device behaviour. Existing material under `complete_project_analysis/` is useful as an index but contains demonstrable contradictions and has not been independently verified in full. Do not use it as proof of feature accuracy or production readiness.

## Executive summary and project description

VisionPath is a Flutter assistive application whose code offers camera-based object assistance, text reading, familiar-face recognition, Indian banknote recognition, voice interaction and emergency assistance. Its target population appears to include blind and low-vision users. These capabilities are relevant to accessibility and potentially SDGs 3, 10 and 11; this mapping is an interpretation, not evidence of measured outcomes. The combination of features is useful academic integration, but novelty over existing products has not been established. A B.Tech project is a reasonable context, subject to an honest demonstration of limitations and validation. Commercial or safety-critical use is not established.

## Scope and coverage

Inventoried `lib`, `assets`, `test`, root configuration and existing analysis documents. Examined portions of `main.dart`, face embedding, matching, registration and recognition, currency services, object detection, face storage, SOS interfaces and Android manifest/native references. The rest of source, tests, platform projects, vendored plugins, configuration, assets and Git history remain unexamined or only inventoried. No file-by-file completeness, secret scan, dependency vulnerability review, accessibility evaluation, full settings matrix, issue count, or end-to-end verification is claimed. In particular, no conclusion that the repository is free of credentials, vulnerabilities or other defects is justified.

Initial sandbox access to the workspace was denied; an approved elevated read was used. The first failed command ran in `C:\` and its Git errors do not describe the project. In the project, `git status --short` reported untracked `Microsoft/`; it was preserved. Recent commits: `ec4812c Update VisionPath AI project`, `a413813 Improve currency recognition UI`, `261011f Fix Indian currency recognition`, `0166a79 Fix responsive layouts and keyboard overflow`, `b6ca499 Fix face recognition inference and improve Familiar Faces`. No Git mutation was performed.

## Architecture and technology

`lib/main.dart:22` initializes Flutter, starts face-model loading without awaiting it, loads settings, binds voice settings, loads emergency contacts and runs the app. `main.dart:49` establishes Provider services including camera, object detection, depth, path analysis, navigation, familiar faces, settings and SOS. The reviewed manifest and native entry point show Android implementation; the existence of other platform directories alone does not establish support. A backend was not established by this limited inspection.

Direct declarations in `pubspec.yaml` include Flutter/Dart, Provider, camera, Ultralytics YOLO, ML Kit text and face detection, TensorFlow Lite, Flutter TTS, Vosk (vendored), SharedPreferences, permission handler, URL launcher, vibration, package info and in-app webview. The permission handler declaration is overridden from 10.2.0 to 11.3.1, and the Android webview package is overridden to a local vendored path. Activity of each dependency remains to be verified. The manifest requests camera, microphone, internet, vibration, call, SMS and location permissions. `android/app/src/main/res/xml/network_security_config.xml` permits cleartext for localhost and 127.0.0.1; the practical exposure of its local web server was not assessed. Internet permission and external model/plugin behaviour preclude the categorical claim that no data can leave the device.

```mermaid
flowchart LR
 U[User] --> UI[Flutter screens and gestures]
 UI --> P[Provider services]
 P --> C[Camera and frame processing]
 C --> V[Vision services and model/plugin inference]
 V --> UI
 V --> T[Speech output]
 UI --> S[SOS service]
 S --> A[Android native call, SMS and location]
 P --> L[Local preferences]
```

This diagram is a high-level representation of inspected references, not a complete communication or lifecycle diagram. Feature interaction, detailed data flow, inference and navigation diagrams require full tracing.

## Feature verification matrix

Statuses describe the reviewed evidence only; no feature has been verified working on a device in this audit.

| Feature | Implementation files | Technology | Status | Evidence and issues | Recommended action |
|---|---|---|---|---|---|
| Object assistance | `lib/services/object_detection_service.dart`, `lib/screens/navigate_screen.dart` | Ultralytics YOLO, camera | Implemented but requires runtime verification | Default official model selected at service line 75; threshold 0.40 at line 20. Model delivery and device behaviour unverified. | Validate model availability, obstacle recall, latency and failure messaging. |
| Depth / navigation | `lib/services/depth/geometric_depth_engine.dart`, navigation services | Geometric estimates | Partially verified | Engine line 24 expressly calls its output a coarse prior, not calibrated distance. Route planning and end-to-end decisions not fully traced. | Test hazards and clearly communicate uncertainty; do not treat estimates as precise ranging. |
| Read text | `lib/services/ocr_service.dart`, `lib/screens/read_text_screen.dart` | ML Kit, TTS | Implemented but requires runtime verification | OCR recognizer and script configuration appear in service lines 28–54; acquisition, deduplication and language support remain unverified. | Test actual scripts, orientation, repeated text and speech interruption. |
| Familiar faces | `lib/screens/face_registration_screen.dart`, `lib/screens/familiar_faces_screen.dart`, `lib/services/face_embedding_service.dart` | ML Kit, TFLite ArcFace, geometric fallback | Implemented but requires runtime verification | Registration lines 312–338 and recognition lines 441–464 choose learned model when ready and otherwise geometric features. Compatibility and actual accuracy require tests. | Test readiness, enrollment compatibility, false acceptance/rejection and explicit failure handling. |
| Currency | `lib/services/currency_detector.dart`, `lib/services/currency_recognition_service.dart` | TFLite YOLO | Implemented but requires runtime verification | Active service describes banknotes at lines 143–146; labels list ₹5, ₹10, ₹20, ₹50, ₹100, ₹200 and ₹500. Default acceptance 0.60 at line 175. Coin support is not established. | Validate each denomination, unsupported inputs and stability on device. |
| SOS | `lib/services/sos_platform.dart`, `lib/services/sos_service.dart`, `android/app/src/main/kotlin/com/example/visionpath/MainActivity.kt` | Android telephony, SMS, location | Implemented but requires runtime verification | Native call at line 279 and multipart SMS at line 389; platform includes dialer/composer fallbacks. Delivery, permissions and location failures untested. | Perform controlled, consented device tests using test numbers, including offline and denied permissions. |
| Voice | `lib/services/voice_service.dart`, `lib/services/speech_service.dart`, `lib/services/web_speech_engine.dart` | TTS, Vosk and web speech components | Implemented but requires runtime verification | Dependencies and model present; actual routing, wake word, network and interruption behaviour not fully traced. | Trace each command path; test microphone permissions and concurrent speech. |
| Settings | `lib/services/settings_service.dart`, `lib/screens/*settings_screen.dart` | SharedPreferences, Provider | Partially verified | Settings load at `main.dart:29` and voice settings are bound at line 33. Individual controls and persistence connections not audited. | Trace every control to reads and device behaviour. |
| Look & Detect | `lib/screens/look_and_detect_screen.dart`, `lib/services/look_and_detect_engine.dart` | Camera and detection | Implemented but requires runtime verification | Files inventoried; implementation not fully read. | Trace and test workflow. |

## Models and assets

The `assets/ml/` directory is declared in `pubspec.yaml`, as is the Vosk zip. File presence and declaration do not prove valid tensors, successful loading, correct model licensing or reliable predictions. Bytes below are filesystem lengths; binary contents were not examined.

| Asset | Bytes | Observed role / status |
|---|---:|---|
| `assets/ml/arcface_w600k_mbf.tflite` | 13,635,536 | Referenced by `face_embedding_service.dart:27`; 0.55 default match threshold line 28; runtime success unverified. |
| `assets/ml/scrfd_640.tflite` | 2,532,220 | Face detector asset; active use not independently traced. |
| `assets/ml/mobilefacenet.tflite` | 5,243,108 | Asset present; active use unverified. |
| `assets/ml/currency_notes_yolo.tflite` | 9,416,897 | Active banknote detector referenced in service. `pubspec.yaml` documents expected float32 `[1,640,640,3]` input and `[1,300,6]` output; actual binary tensors not independently inspected. |
| `assets/ml/currency_banknote.tflite` | 9,549,456 | Present; usage not independently established. |
| `assets/ml/currency_coin.tflite` | 9,548,428 | Present; presence does not establish active coin recognition. |
| `assets/models/vosk-model-small-en-us-0.15.zip` | 41,205,931 | Bundled speech model archive; runtime use not fully traced. |

Total of these seven assets: 91,131,576 bytes (about 86.91 MiB). The labels sidecar is 107 bytes. Hardware delegates, tensor metadata, training data, licences, accuracy, FPS and memory use were not verified. The object detection service uses the plugin's default official model (`object_detection_service.dart:75`), rather than a clearly identified bundled object model in this inventory; first-use network and caching behaviour need verification.

## Prioritized findings

1. **High — biometric records stored without application-level encryption.** `lib/services/familiar_face_repository.dart:35` and `:50–53` load and save JSON records using SharedPreferences. This is confirmed storage design, not proof of compromise; OS sandbox and backup configuration affect exposure. Biometric data warrants encryption with protected keys, clear retention and deletion, consent, and backup assessment. Complexity: medium. Verify by inspecting storage and backup behaviour on a test device and confirming deletion.
2. **High — recognition behaviour depends on asynchronous model readiness.** `lib/main.dart:26` starts loading without awaiting; registration `lib/screens/face_registration_screen.dart:312–338` can select geometric features if ArcFace is not ready; recognition `lib/screens/familiar_faces_screen.dart:441–464` has a corresponding fallback. This is a confirmed fallback, not a measured misidentification. Different embedding spaces and weaker geometric matching create a potential reliability risk; compatibility paths were not fully inspected. Complexity: medium. Test delayed and failed loading, old registrations, mixed templates and false matches, and expose readiness/failure to users.
3. **High — navigation safety and distance require validation.** `lib/services/depth/geometric_depth_engine.dart:24` explicitly states its depth prior is not calibrated distance. Inference: presenting it as precise distance or relying on it for collision avoidance would risk unsafe decisions; actual user-facing phrasing needs audit. Complexity: high. Validate against measured obstacles and explain limitations in the interface.
4. **Medium — inconsistent prior documentation.** `complete_project_analysis/ai_ml_models_and_inference.md` describes coin recognition and presents unsupported numerical accuracy/performance claims, while the active currency service describes banknotes and the sidecar lists denominations. The same document gives contradictory face and detector details. It also claims zero transmission despite SOS implementation. Complexity: low to medium. Replace claims only after model and device validation; keep source references and measured results.
5. **Medium — unverified emergency delivery.** `MainActivity.kt:279,389` implements call and SMS initiation, while `sos_platform.dart:323–413` includes fallbacks. Initiation is not delivery, and carrier, permission, location and OS behaviour remain untested. Complexity: medium. Test controlled failure scenarios and communicate delivery status honestly.

These are selected findings, not a complete severity count. No crash, accuracy rate, performance metric or absence of additional defects is established.

## Testing, performance and accessibility

No Flutter or Dart analyzer or tests were run: commands can update tool caches, generated files or dependency state, contrary to the request to avoid diagnostic modifications. `Get-Command flutter,dart` found both tools. No external calls, SMS or emergency actions were initiated. The 32 test files found by filename cover several services and widgets, but their contents and results were not reviewed; no coverage percentage or passing status is claimed. Run `flutter analyze --no-pub`, `dart analyze`, and `flutter test --no-pub` only in an isolated copy with the existing SDK/dependencies after assessing their writes; record SDK versions and results. Device tests must cover permissions, lifecycle, actual camera formats, TTS/STT contention, SMS/calls with test recipients, location disabled, model failures, TalkBack, gestures and real users with visual impairments.

There are no measurements of startup, frame rate, CPU/GPU, latency, battery, memory or accuracy in this audit. Continuous camera processing and model inference are plausible costs, not measured bottlenecks. Semantic labels occur in inspected face-screen references (for example `familiar_faces_screen.dart:928`), but that is insufficient to establish accessibility, contrast, touch targets or independent operation. Inspect every screen and test with TalkBack and users before making such claims.

## Statistics and methodology

PowerShell recursively counted Dart files under `lib`: 105 total, including 21 files in `screens`, 41 in `services` including its `depth` subdirectory, 19 in `models`, 21 in `widgets`, and three other Dart files. `Get-Content | Measure-Object -Line` reported 29,648 nonblank lines for these files; it is not a physical line count and excludes tests, native code and vendored dependencies. There are 32 `*_test.dart` files. Seven model/archive assets total 91,131,576 bytes. File counts do not equal unique runtime screens, independent services, verified features or issue counts. Dependency and feature totals were not calculated reliably.

## Roadmap

1. **Safety and critical fixes:** establish safe failure messaging for navigation and SOS; inspect emergency end-to-end paths. Dependencies: controlled test environment. Complexity high; verify denied permissions, no fix, unavailable network and telephony.
2. **Core reliability:** audit model readiness, face enrollment compatibility and all settings; add failure-state tests. Depends on feature tracing. Complexity medium–high; verify restart and lifecycle scenarios.
3. **AI accuracy and performance:** inspect model tensor metadata and provenance, benchmark representative labeled data and devices, quantify false positives and latency. Depends on suitable datasets and hardware. Complexity high; publish reproducible methods and confidence intervals.
4. **Accessibility:** audit every screen with TalkBack, font scaling, gestures and real users; resolve conflicting touch interactions. Complexity high; verify independent task completion.
5. **Privacy and security:** encrypt biometric records, assess backup and deletion, inspect logs, permissions and dependencies, prepare a privacy notice. Complexity medium–high; verify data lifecycle and threat model.
6. **Production readiness:** run existing tests in an isolated copy, establish CI and device integration tests and evaluate dependency vulnerabilities. Complexity medium–high; require repeatable passing checks.
7. **Advanced work:** consider calibrated depth or route planning only after foundational validation; compare performance and safety with a baseline. Complexity high; validate with controlled studies.

## Outstanding work and conclusion

The requested comprehensive audit remains incomplete. Complete reading of every relevant source and platform file, a per-setting trace, asset tensor inspection, secure secret scanning, dependency review, six detailed diagrams, code issue inventory with line-level evidence, complete feature matrix, test execution and user/device evaluation remain outstanding. Existing `complete_project_analysis/` files offer leads but contain conflicting and unsupported statements and cannot substitute for that work. This preliminary report makes no claim of production readiness or verified working features.
