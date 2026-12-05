# VisionPath AI continuous scanning and background SOS

Both scanners completed 30 simulated recognition events on one camera stream. Native Android emergency dispatch completed with the Flutter callback disconnected in a shadow Android runtime. The official Android SDK ADB device list was empty. The user's earlier Samsung test established that the previous service displayed a fall notification. Samsung latency, locked-screen behavior and carrier delivery remain unverified for this build.

## Continuous scanning

Currency previously stopped after consecutive inference errors. A worker exception could leave a caller waiting for an acknowledgement, and trying multiple fallback crops on the same stale frame delayed inspection of the next note. Clothing waited for three matching colour observations before running the type model, then required matching descriptions, with 700 ms pacing. Changes in the colour description could therefore starve type inference. Suppression based on the last denomination or description could hide a second physical item. Those paths are identifiable from source; no device trace established a deterministic freeze at the third item.

Currency now keeps a serial worker and interpreter. It rotates the camera image, prepares the original 640-square letterbox input, runs the existing detector and samples appearance in that worker. Live inference tries the full view and one fallback, rotates unsuccessful scales across fresh frames and reuses a productive scale. The threshold remains 0.60 and recognition still requires temporal agreement. Both screens keep only the latest waiting frame, clear processing state on exceptions and continue receiving frames during speech. A scanner watchdog attempts to restart a silent stream on the same camera controller. Currency has worker startup and reply deadlines. A native call that never returns to the Dart runtime could still delay isolate shutdown.

Clothing now evaluates garment type before waiting for description agreement. It rechecks unchanged views periodically and uses texture and colour changes to notice replacements. The native worker verifies tensor dimensions, reuses input buffers, retains models and requests cancellation after an eight-second inference timeout. Native inference failures produce a retry status.

## Currency measurements

Thirty labelled validation photographs supplied ten single-note examples per denomination. The host ran the bundled LiteRT detector twice per image with bilinear letterboxing, full-frame detection and a centred fallback. Timings start at decoded RGB and exclude Android camera, Dart scheduling and speech. [Indian Currency DataSet](https://github.com/Himanshu507/Indian-Currency-DataSet)

| Denomination | Correct on both observations | Withheld | Wrong |
| --- | ---: | ---: | ---: |
| ₹50 | 10/10 | 0 | 0 |
| ₹100 | 8/10 | 2 | 0 |
| ₹500 | 6/10 | 4 | 0 |

The first pair took 318 ms. Across all pairs, mean was 394 ms and p95 was 646 ms. Correct pairs averaged 358 ms, p95 558 ms. A separate replay export again confirmed 24/30, mean 392 ms and p95 607 ms. Its evaluator peaked at 401 MiB including Python, TensorFlow and evaluation buffers.

The production replacement tracker compares box-relative texture, chroma, box geometry and intervening absence. Two consistent changed views can establish a new presentation. In an immediate-swap replay it detected **13/17** adjacent confirmed same-denomination pairs. With two intervening empty observations it detected **17/17**. Five additional observations of each unchanged confirmed image produced zero duplicate events in both runs. Pairs were initialized independently and comparisons spanning an unconfirmed image were excluded. Ambiguous changes prompt repositioning. Indistinguishable notes still need observable removal or repositioning.

## Counting and speech

The two-stroke plus supports either order and direction. Distances are normalized by the short screen dimension. Minimum stroke length is 5.2% of that dimension, travelled length can reach 1.65 times end-to-end distance and intersection can extend 20% past a stroke end. The first accepted stroke prompts a haptic pulse. The two-second counting window starts after the denomination announcement. A first touch inside the window binds the gesture to that event, with up to 1.9 seconds from first touch to finish. A second pointer cancels the stroke. Successful counting updates the total immediately.

Synthetic gestures produced **40/40** accepted curved, uneven crosses, **40/40** first-stroke pulses and zero additions in 120 negative stroke attempts. Tests also cover incomplete and duplicate strokes, expiry, banknote changes during drawing, hold-to-speak and global SOS. The 30-event currency widget test included repeated ₹50, ₹100 and ₹500 denominations and six injected inference errors.

Currency announces the amount, then prompts for the next note when the window expires or as part of the successful addition. A pending plus can finish before the expiry prompt. Event and session checks cancel obsolete timers and queued guidance. Clothing speaks the result and “Place the next clothing item” together, or requests a better view if uncertain. Emergency warnings retain speech priority.

## Clothing recognition and evaluation

The original Wargon classifier remains first. Its upright 224-square RGB input is scaled to [-1, 1]. Its 27 logits are evaluated with a softmax threshold of 0.55. The colour pipeline runs separately. On an uncertain centred prediction the Android worker now runs a converted pretrained YOLOS detector. Its 320-square ImageNet-normalized input produces 100 boxes and 47 logits per token. Eligible garments cover the image centre and at least 10% of the view. A probability of 0.96 permits a broad category such as “top” or “shirt or blouse”. From 0.80, a box padded by 8% can be passed to Wargon. A final full-view Wargon pass can resolve a remaining uncertainty. Two agreeing descriptions precede publication. [Pretrained model and MIT metadata](https://huggingface.co/valentinafevu/yolos-fashionpedia)

The 32,754,160-byte LiteRT conversion uses symmetric int8 dense weights and float32 input/output. It resizes pretrained position embeddings to a 20×20 patch grid. The original checkpoint SHA-256 is `1b5f4cc272f8f32b2f25b129f9ce7df4756cb030d5fbd234c790b6a9eef962a1`. On one shared input, PyTorch and LiteRT agreed on 99/100 token argmaxes; mean absolute box-coordinate difference was 0.0060. A licence notice accompanies the asset.

The host ran the shipped models on 60 distinct worn-garment photographs and 12 catalogue images. Annotations framed the garment with 20% extra context to approximate a user aiming the camera. Each 30-image group had five examples in six broad categories. Scores are broad-category agreement. They cannot establish fine-grained subtype accuracy. [Fashionpedia validation data](https://github.com/cvdfoundation/fashionpedia)

| Images | Wargon centre then full, correct / wrong / withheld | Shipped hybrid, correct / wrong / withheld | Hybrid first / mean / p95 per view |
| --- | --- | --- | --- |
| First 30 garment views | 2 / 1 / 27 | 6 / 1 / 23 | 839 / 542 / 789 ms |
| Second 30 garment views | 0 / 0 / 30 | 3 / 0 / 27 | 452 / 600 / 841 ms |
| 12 catalogue views | 11 / 0 / 1 | 11 / 0 / 1 | 154 / 289 / 705 ms |

The final evaluation matched the live bilinear sampler for both models. A preliminary detector resize using PIL yielded one extra correct holdout prediction. The historical 7-correct/5-withheld catalogue result used a different protocol. In the matched evaluation, the hybrid correctly labelled **9/60**, mislabelled **1/60** and withheld **50/60 (83.3%)** worn-garment views. The additional model improves coverage modestly. Reliable recognition across real-world garments remains unfinished.

Clothing timings sum the measured preprocessing and model stages used for one view. UI confirmation requires two agreeing views. The evaluation process peaked at 608 MiB including Python, TensorFlow, both models and evaluation data. The separate 30-event Flutter endurance test used six mocked garment outputs, changing colour/luminance and an injected classifier error with a single stream start. The strengthened run included consecutive same-type garments, a mocked high-confidence localized top, an uncertain final result, and a TTS utterance held in flight across all 30 presentations. On release, only current guidance played. Real held-in-hand garments, live lighting and angle changes, end-to-end handset latency, and Android memory over extended scanning remain unmeasured.

## Native background emergency dispatch

The previous Android service could identify a possible phone drop and post a warning, but the deadline relied on an optional Flutter callback for escalation. With the engine detached, that path could end at the notification. The existing sensor algorithm and manual SOS remain in use.

1. The service records one pending event, posts an actionable warning and schedules the configured countdown on its main looper with a bounded wake lock. An attached Flutter screen uses the same event ID. Notification, touch and supported voice cancellation use the same claim. The Flutter screen relinquishes native expirations to the service.
2. Native expiry claims the event before location or SMS work. The workflow checks current monitoring preferences, Automatic SOS, Safe Test Mode, the contact and SMS permission. It checks eligibility again after obtaining location. Duplicate callbacks cannot repeat submission.
3. The primary SOS number comes from the existing app-private preference list. Flutter re-encodes legacy lists on load. Edits take effect without a second contact setting or an active engine. Existing settings expose contact presence, SMS/location permissions, actual monitoring state and last dispatch result.
4. When permitted, a user-started monitoring session can use the Android location foreground-service type. GPS/network listeners run only during emergency acquisition, for at most eight seconds. An eligible current fix is at most 30 seconds old. Last-known fixes must be within five minutes. Both require reported accuracy of 1,500 m or better. The SMS identifies a possible fall or phone drop and includes event time, coordinates, accuracy, age and a Maps link when available. Without an eligible fix the message says location is unavailable.
5. SmsManager submits through the selected default SMS SIM. Event-specific multipart sent and delivery callbacks reach a manifest receiver. Status distinguishes submission, carrier acceptance, delivery confirmation and failure. The status notification offers manual assistance. Background dispatch sends no automatic phone call. If the service is interrupted while looking up location, it releases listeners and records the interruption where Android delivers lifecycle callbacks.

The API 28 Robolectric suite exercised the service with Flutter detached, a simulated locked screen, duplicate detection and location callbacks, fresh/cached/stale/unavailable location, missing contact, denied SMS permission, missing default SIM, notification and foreground cancellation, Safe Test Mode, and Automatic SOS disabled both before expiry and during location acquisition. Simulated carrier callbacks exercised successful submission and radio failure. **All 15 Android tests passed.** Flutter tests separately cover voice cancellation, the manual SOS flow, service lifecycle and ordinary simulated motion. No device was dropped and no real calls or SMS were made.

Android notification permissions and channels, foreground-service restrictions, SIM configuration and carrier support still govern this flow. Voice cancellation needs permitted microphone access; the notification has a cancel action. Force-stop or process termination can prevent dispatch. Play distribution using SEND_SMS requires an eligible use, declarations and review. [Foreground-service restrictions](https://developer.android.com/develop/background-work/services/fgs/restrictions-bg-start) · [Android SmsManager](https://developer.android.com/reference/android/telephony/SmsManager) · [Google Play SMS permission policy](https://support.google.com/googleplay/android-developer/answer/10208820)

## Verification

| Check | Result |
| --- | --- |
| Flutter analyzer | Exit 1, 371 informational diagnostics, zero warnings or errors in the application verification run. |
| Flutter tests | 528 passed on the final run, 56 seconds of runner time. |
| Additional real-photo tracker replay | One data-driven test passed. |
| Android service verification | 15 passed, zero skipped, failures or errors. |
| Debug APK | Final packaging took 40.4 s, 613,428,461 bytes. [Debug APK](build/app/outputs/flutter-apk/app-debug.apk) |
| Release APK | Final packaging took 52.4 s, 475,116,200 bytes. [Release APK](build/app/outputs/flutter-apk/app-release.apk) |
| Package contents | Android Build Tools 36.0.0 apksigner verified v2 signatures on both APKs (exit 0). Both contain the existing currency detector, Wargon classifier and uncompressed locator. The packaged locator's SHA-256 matched the evaluated asset in both APKs. |
| Hardware | Official SDK ADB returned an empty device list. No emulator restart, physical camera session or carrier acceptance test was performed. |

The project's existing release configuration uses the debug signing key. The release artifact is suitable for verification and needs production signing for distribution.

## Modified files

The following groups identify work for this revision within a working tree that already contained the accessibility upgrade.

- Scanning and gestures: `lib/screens/currency_recognition_screen.dart`, `lib/services/currency_recognition_service.dart`, `currency_stability_verifier.dart`, `banknote_gesture.dart`, `item_appearance.dart`, `camera_service.dart`, `lib/widgets/press_and_hold_voice_region.dart`.
- Clothing and speech: `lib/screens/clothing_assistant_screen.dart`, `lib/services/clothing_classifier.dart`, `speech_queue.dart`, `voice_service.dart`, Android `ClothingClassifier.kt`, and `android/app/src/main/assets/clothing_locator.tflite` and its notice.
- Emergency: Android `FallMonitorService.kt`, `FallSmsWorkflow.kt`, `FallSmsDispatch.kt`, `MainActivity.kt`, `AndroidManifest.xml`, `app/build.gradle.kts`; Flutter `lib/main.dart`, `lib/screens/fall_confirmation_screen.dart`, `emergency_settings_screen.dart`, and `lib/services/emergency_contact_service.dart`.
- Verification: `test/banknote_gesture_test.dart`, `currency_recognition_screen_test.dart`, `clothing_scanning_screen_test.dart`, native `FallDispatchTest.kt`, `tools/clothing/prepare_fashionpedia.py`, `convert_wargon.py`, `evaluate_continuous.py`, `tools/currency/evaluate_continuous.py`, `replay_replacement_test.dart`, and the two scanning/SOS reports.

## Remaining acceptance work

The two-second target has no handset measurement. A connected authorized Samsung and representative notes and garments are needed to measure camera-to-announcement latency, memory, thermal stability, immediate swaps and held-garment recognition over extended sessions. Android 14+ lock-screen location restrictions, real sensor continuity and actual carrier delivery remain unverified on this build. A live SMS acceptance test requires explicit authorization and a designated test contact.
