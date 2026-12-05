# VisionPath accessibility upgrade

## Executive summary

Home now opens Clothing by voice. Currency identification and optional counting share one camera session. One confirmed note creates one opportunity to count, and the same touchscreen supports ordinary controls, hold-to-speak and the global three-finger SOS shortcut. The existing Android sensor service handles background monitoring. Physical recognition latency, TalkBack gesture delivery and locked-screen emergency delivery still require a connected Android phone.

## Feature status

| Feature | Implementation and verification |
|---|---|
| Home | Removed the Clothing shortcut and kept the other Navigation header controls. The existing assistant routes “Clothing” to the idle scanner. |
| Global SOS | A raw pointer listener wraps the root navigator. It accepts three contacts within 430 ms and displacement in any direction within 1.8 seconds. Mean displacement must reach 72 logical pixels and each finger must contribute at least 14 pixels in the shared direction. A fourth contact vetoes recognition. The route observer prevents a second SOS route. Recognition requests haptic feedback and opens the existing deliberate SOS screen. |
| Settings | Clothing Assistant controls spoken descriptions. Currency and Money Counting controls whether a counted amount includes the spoken total. Both use existing preference keys. The automatic clothing-start and saved-money-history controls were removed from the UI. |
| Currency | Start initializes a zero total. The stream stays active and reuses the loaded model. Confirmed new denominations are announced. Three consecutive absent detections rearm the same denomination. A single uncertain frame does not rearm it. Straight intersecting strokes can be drawn in either order or direction. The counter pins the first stroke to the announced event and accepts that event only once. The two-second window starts on speech completion, with a 1.4-second bounded interval from gesture start to finish. When speech is disabled, confirmation opens the window directly. |
| Clothing | Start and Stop control continuous scanning. The shared header, responsive spacing, rounded preview, dark Navigation gradient, voice overlay, information card and blue scan control follow the Navigation screen. Local type inference and central-region colour sampling produce one short description. The existing 0.55 type threshold is retained. A withheld type is spoken as uncertain. Pattern, label reading and comparison are absent from this screen. |
| Fall Detection | Dedicated settings cover foreground detection, background monitoring, automatic SOS, sensitivity, countdown, voice cancellation, safe testing and queried native service status. Accelerometer and gyroscope registration, persistent notification and wake-lock fallback remain in the existing foreground service. A native event has one ID shared by the countdown, notification cancellation and Flutter confirmation. An event-specific claim gates automatic activation. Spoken cancellation supports “I am okay,” “I'm okay,” “Cancel SOS” and “Cancel emergency.” |

## Root causes and recognition latency

The old SOS recognizer required all three touches in a 140-pixel strip, rejected lateral or upward movement and required downward travel of a quarter of the screen. Per-pointer delayed releases could clear the navigation guard during a later interaction. The app now releases the guard after the last pointer lifts. A second contact cancels a pending voice hold.

The currency screen skipped every recognized candidate while already in its identified state. This meant a different note could stay visible indefinitely while the screen waited for an empty scene. Its 600 ms scheduling interval also delayed the two agreeing predictions required for confirmation. The screen now considers different candidates continuously, drops incoming frames while one inference is active, and schedules the next useful frame with a 140 ms minimum interval. Model preprocessing and confidence filtering are preserved.

**Currency latency on a physical Android device was not measured.** The scheduling interval is a configuration value. The two-second recognition target is unverified. Tests inject camera frames and predictions to verify state transitions and counting. They do not benchmark camera-to-speech time. An identical-denomination swap without visible removal evidence cannot reliably identify a second physical note.

## Clothing model evidence

The existing Wargon ViT-B/16 LiteRT model takes upright 224 × 224 RGB input and has 27 outputs. The earlier catalogue evaluation reported seven correct and five withheld predictions on 12 pictures across three garment categories. This upgrade preserved the weights, mapping and threshold. The simplified workflow skips pattern inference and speaks a new type-and-colour result after repeated agreement. Dominant colour depends on the garment filling the guide. [Previous model evaluation](VISIONPATH_SMART_ASSISTANCE_IMPLEMENTATION_REPORT.md)

## Emergency behavior and limitations

Android background monitoring and automatic SOS require explicit opt-in. With the app visible, detection opens confirmation. In the background, a high-priority notification provides entry to confirmation and a direct “I am okay. Cancel” action. The countdown callback can reach the existing SOS service while the Flutter engine remains attached. If Android destroys the engine, native monitoring alone cannot execute the Flutter SOS workflow. System notification permissions, sensor availability, power management and background calling/location restrictions affect outcomes. Monitoring after force-stop is unsupported. The detector identifies a possible phone drop, not a confirmed human fall. [Android background activity launch restrictions](https://developer.android.com/guide/components/activities/background-starts)

The app receives only pointer streams delivered by Android. TalkBack and system gestures can intercept multi-finger input. On screens with the existing assistant, “Open SOS” provides a voice alternative. Audible warnings and voice cancellation require available speech services and appropriate permissions. Notification cancellation does not require microphone access.

## Modified files for this upgrade

- Android bridge and sensor service under android/app/src/main/kotlin/com/example/visionpath — MainActivity.kt and FallMonitorService.kt.
- App root and screens — lib/main.dart and the navigate, clothing assistant, currency recognition, settings, smart assistance settings, emergency settings, fall confirmation, read text and familiar faces screens under lib/screens.
- Shared interaction and recognition — lib/widgets/scanning_header.dart, sos_gesture.dart and press_and_hold_voice_region.dart. Under lib/services, banknote_gesture.dart, clothing_colour_service.dart, currency_stability_verifier.dart, settings_service.dart, speech_queue.dart, voice_command_controller.dart and voice_service.dart.
- Tests under test — banknote_gesture_test.dart, clothing_scanning_screen_test.dart, currency_recognition_screen_test.dart, fall_confirmation_screen_test.dart, fall_motion_detector_test.dart, fall_service_lifecycle_test.dart, home_screen_test.dart, press_and_hold_voice_region_test.dart, smart_assistance_controls_test.dart and sos_gesture_test.dart.
- The upgrade progress file and this report. The working tree also contains changes from the previous Smart Assistance task.

## Verification

Flutter dependency resolution succeeded using the installed SDK. The official Android SDK platform-tools adb.exe returned an empty device list. No physical or emulator interaction was performed. Fall inputs were simulated, and the emergency tests used mocked calls and SMS. Final automated checks and APK metadata are recorded below.

| Check | Actual result |
|---|---|
| flutter pub get | Succeeded. Flutter resolved the existing dependency constraints and reported 44 newer incompatible package versions. |
| flutter analyze | Exit 1. All 364 diagnostics were informational. Zero warnings and zero errors. |
| flutter test | Exit 0. All 525 tests passed in 1 minute 2 seconds of runner time. |
| flutter build apk --debug | Succeeded. Gradle assembleDebug took 214.6 seconds. |

Gesture tests covered horizontal, vertical, diagonal and unequal swipes, staggered arrivals, different starting positions, overlapping scroll/drag detectors, extra fingers, premature lifts, cancellation and duplicate SOS routes. Single-finger plus tests covered both stroke orders, reversed directions, invalid and incomplete strokes, expiration, duplicate additions and replacement during a gesture. A camera-screen test confirmed that drawing two plus signs for one note counts it once and restarting scanning resets the total.

Host tests also exercised direct Clothing voice routing from Home, idle/start/stop transitions, switching currency denominations on one stream, absence before a repeated denomination, background opt-in and disable over a mocked Android bridge, and cancellation and exactly-once dispatch through a mocked emergency platform. The full suite included Navigation, object detection, target search, Read Text, Familiar Faces, speech, settings and SOS regression tests. Real camera, sensor, microphone, notification and lock-screen behavior remain unverified for this build.

Debug APK — [app-debug.apk](build/app/outputs/flutter-apk/app-debug.apk).

Release APK — [app-release.apk](build/app/outputs/flutter-apk/app-release.apk). The release build exited successfully. Gradle assembleRelease took 275.1 seconds. The release artifact is 442,328,120 bytes, and debug is 554,030,589 bytes. Android SDK Build Tools 36.0.0 apksigner verified both artifacts with APK Signature Scheme v2. Both packages contain the new counting prompt. The release package targets Android API 36. The existing release build configuration signs with the debug key, so this artifact is for verification and requires production signing for distribution.

Final device checks found Windows and Edge only. Android SDK ADB listed zero devices. The remaining acceptance checks require a physical Android phone: camera-to-announcement latency across denominations and lighting, direct garment scanning, TalkBack interaction, background sensor continuity, lock-screen notification cancellation and speech cancellation under real microphone conditions. The automated checks establish host behavior and package integrity.
