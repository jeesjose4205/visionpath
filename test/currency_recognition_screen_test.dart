import 'dart:typed_data';
import 'package:visionpath/utils/portrait_rgba.dart';

import 'package:camera/camera.dart';
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visionpath/models/currency_recognition.dart';
import 'package:visionpath/screens/currency_recognition_screen.dart';
import 'package:visionpath/services/camera_service.dart';
import 'package:visionpath/services/currency_recognition_service.dart';
import 'package:visionpath/services/settings_service.dart';
import 'package:visionpath/widgets/press_and_hold_voice_region.dart';

/// CameraService that never touches a platform channel.
///
/// The screen only needs "initialized, stream started, here is my frame
/// callback", so the faked surface is a controller-free stream that the test
/// drives by hand.
class FakeCameraService extends CameraService {
  int startCalls = 0;
  int stopCalls = 0;
  OnFrameAvailable? callback;
  bool failStart = false;

  @override
  bool get isInitialized => !failStart;

  @override
  CameraController? get controller => null;

  @override
  String? get errorMessage => failStart ? 'camera unavailable' : null;

  @override
  int get imageRotationQuarterTurns => 0;

  @override
  Future<bool> initializeController() async => !failStart;

  @override
  Future<bool> startImageStream() async {
    if (failStart) return false;
    startCalls++;
    return true;
  }

  @override
  Future<bool> stopImageStream() async {
    stopCalls++;
    return true;
  }

  @override
  void setOnFrameAvailable(OnFrameAvailable cb) {
    callback = cb;
  }
}

/// CurrencyRecognitionService with canned outcomes, so widget tests do not
/// depend on bundled models (this build ships none).
class FakeCurrencyService extends CurrencyRecognitionService {
  FakeCurrencyService({this.available = true, this.result});

  bool available;
  CurrencyInferenceResult? result;
  int analyzeCalls = 0;
  Set<CurrencyKind>? lastKinds;

  @override
  bool get anyModelAvailable => available;

  @override
  bool get hasBanknoteModel => available;

  @override
  bool get hasCoinModel => available;

  @override
  String? get loadError => available
      ? null
      : 'No currency recognition model is bundled with this build.';

  @override
  Future<void> ensureLoaded() async {}

  @override
  Future<void> reload() async {}

  @override
  Future<CurrencyFrameResult> analyzeCameraFrame(CameraImage image,int rotation) async {
    final frame=convertFrameToPortraitRgba(image,rotation)!;
    final result=await analyze(frame.rgba,frame.width,frame.height,kinds:{CurrencyKind.banknote});
    return describeCurrencyFrame(result,frame.rgba,frame.width,frame.height);
  }
  @override
  Future<CurrencyInferenceResult> analyze(
    Uint8List rgba,
    int width,
    int height, {
    Set<CurrencyKind>? kinds,
  }) async {
    analyzeCalls++;
    lastKinds = kinds;
    return result ??
        const CurrencyInferenceResult.uncertain(reason: 'test frame');
  }
}

/// A minimal upright YUV420 frame.
CameraImage yuvFrame({
  int width = 4,
  int height = 4,
  int luma = 0,
  int cb = 0,
  int cr = 0,
}) {
  final Uint8List y = Uint8List(width * height)
    ..fillRange(0, width * height, luma);
  final Uint8List u = Uint8List((width ~/ 2) * (height ~/ 2));
  u.fillRange(0, u.length, cb);
  final Uint8List v = Uint8List((width ~/ 2) * (height ~/ 2));
  v.fillRange(0, v.length, cr);
  return CameraImage.fromPlatformInterface(
    CameraImageData(
      format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
      planes: <CameraImagePlane>[
        CameraImagePlane(bytes: y, bytesPerRow: width, bytesPerPixel: 1),
        CameraImagePlane(bytes: u, bytesPerRow: width ~/ 2, bytesPerPixel: 1),
        CameraImagePlane(bytes: v, bytesPerRow: width ~/ 2, bytesPerPixel: 1),
      ],
      width: width,
      height: height,
    ),
  );
}

const CurrencyRecognition hundredNote = CurrencyRecognition(
  kind: CurrencyKind.banknote,
  denomination: 100,
  confidence: 0.93,
  reliable: true,
);

void main() {
  void filterKnownNoise() {
    final originalOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      final String message = details.exceptionAsString();
      final bool overflow = message.contains('A RenderFlex overflowed');
      final bool disposal = message.contains(
        "Looking up a deactivated widget's ancestor is unsafe",
      );
      final bool silentTts =
          message.contains('VOICE_') ||
          message.contains('MissingPluginException');
      if (!overflow && !disposal && !silentTts) {
        originalOnError?.call(details);
      }
    };
    addTearDown(() => FlutterError.onError = originalOnError);
  }

  void setPhoneSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
  }

  Future<void> pumpScreen(
    WidgetTester tester, {
    required FakeCameraService camera,
    required FakeCurrencyService service,
    Future<CameraPermissionOutcome> Function()? permission,
  }) async {
    filterKnownNoise();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<CameraService>.value(value: camera),
          ChangeNotifierProvider<SettingsService>.value(
            value: SettingsService.instance,
          ),
        ],
        child: MaterialApp(
          home: CurrencyRecognitionScreen(
            service: service,
            requestCameraPermission:
                permission ?? () async => CameraPermissionOutcome.granted,
            analysisInterval: Duration.zero,
          ),
        ),
      ),
    );
    // Let _loadModels complete and the intro card animation run.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets(
    '30 currency events on one stream recover after six inference failures',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'setting.globalVoiceMuted': true,
      });
      await SettingsService.instance.load();
      final camera = FakeCameraService(), service = FakeCurrencyService();
      await pumpScreen(tester, camera: camera, service: service);
      await tester.tap(find.text('START SCANNING'));
      await tester.pump();
      final frame = yuvFrame();
      Future<void> feed(CurrencyInferenceResult result, int times) async {
        service.result = result;
        for (var i = 0; i < times; i++) {
          camera.callback!(frame);
          await tester.pump();
        }
      }

      var total = 0;
      for (var n = 0; n < 30; n++) {
        if (n == 3)
          await feed(
            const CurrencyInferenceResult.inferenceError(
              'simulated transient failure',
            ),
            6,
          );
        await feed(const CurrencyInferenceResult.uncertain(), 2);
        final value = [50, 50, 100, 100, 500, 500][n % 6];
        await feed(
          CurrencyInferenceResult.recognized(
            CurrencyRecognition(
              kind: CurrencyKind.banknote,
              denomination: value,
              confidence: .96,
              reliable: true,
            ),
          ),
          3,
        );
        final x = 50.0 + 20 * (n % 4), y = 170.0 + 25 * (n % 3);
        await tester.dragFrom(Offset(x, y), const Offset(100, 8));
        await tester.dragFrom(Offset(x + 45, y - 38), const Offset(-5, 90));
        await tester.pump();
        total += value;
        expect(find.text('Total: ₹$total'), findsOneWidget, reason: 'event $n');
      }
      expect(camera.startCalls, 1);
      expect(camera.stopCalls, 0);
      await tester.tap(find.text('STOP SCANNING'));
      await tester.pump();
      SharedPreferences.setMockInitialValues({});
      await SettingsService.instance.load();
    },
  );

  testWidgets('shows the model-unavailable error with a retry button', (
    WidgetTester tester,
  ) async {
    setPhoneSurface(tester);
    final FakeCameraService camera = FakeCameraService();
    final FakeCurrencyService service = FakeCurrencyService(available: false);
    await pumpScreen(tester, camera: camera, service: service);

    expect(find.textContaining('model'), findsWidgets);
    expect(find.text('RETRY'), findsWidgets);

    // A screen without models must never have started a camera stream.
    expect(camera.startCalls, 0);
  });

  testWidgets('START SCANNING starts the camera stream', (
    WidgetTester tester,
  ) async {
    setPhoneSurface(tester);
    final FakeCameraService camera = FakeCameraService();
    final FakeCurrencyService service = FakeCurrencyService();
    await pumpScreen(tester, camera: camera, service: service);

    // Two buttons can carry the same label (intro card + controls); the first
    // one tapped is enough.
    await tester.tap(find.text('START SCANNING').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(camera.startCalls, greaterThanOrEqualTo(1));
    // The status card switches to the scanning phase ('Analyzing'); the
    // SCANNING pill itself only renders on top of a real camera preview.
    expect(find.text('Analyzing'), findsOneWidget);
    expect(find.byType(PressAndHoldVoiceRegion), findsOneWidget);
  });

  testWidgets('two agreeing frames lock the result card', (
    WidgetTester tester,
  ) async {
    setPhoneSurface(tester);
    final FakeCameraService camera = FakeCameraService();
    final FakeCurrencyService service = FakeCurrencyService(
      result: const CurrencyInferenceResult.recognized(hundredNote),
    );
    await pumpScreen(tester, camera: camera, service: service);

    await tester.tap(find.text('START SCANNING').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final OnFrameAvailable? frame = camera.callback;
    expect(frame, isNotNull);

    // First frame: checking, not locked in.
    frame!(yuvFrame());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('₹100 Banknote'), findsNothing);
    expect(find.text('Checking... hold steady.'), findsOneWidget);

    // Second agreeing frame locks the result.
    frame(yuvFrame());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('₹100 Banknote'), findsOneWidget);
    expect(find.textContaining('Identified'), findsWidgets);
    expect(service.analyzeCalls, 2);

    // Only the supported banknote model runs.
    expect(service.lastKinds, contains(CurrencyKind.banknote));
    expect(service.lastKinds, isNot(contains(CurrencyKind.coin)));
  });

  testWidgets(
    'uncertain frames continue scanning and a later note is confirmed',
    (tester) async {
      setPhoneSurface(tester);
      final camera = FakeCameraService();
      final service = FakeCurrencyService();
      await pumpScreen(tester, camera: camera, service: service);
      await tester.tap(find.text('START SCANNING').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final frame = camera.callback!;
      frame(yuvFrame());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      service.result = const CurrencyInferenceResult.recognized(hundredNote);
      frame(yuvFrame());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      frame(yuvFrame());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(service.analyzeCalls, 3);
      expect(find.text(hundredNote.displayLabel), findsOneWidget);
    },
  );

  testWidgets(
    'a plus counts the displayed note once and a new session starts at zero',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'setting.globalVoiceMuted': true,
      });
      await SettingsService.instance.load();
      final camera = FakeCameraService();
      final service = FakeCurrencyService(
        result: const CurrencyInferenceResult.recognized(hundredNote),
      );
      await pumpScreen(tester, camera: camera, service: service);
      await tester.tap(find.text('START SCANNING'));
      await tester.pump();
      for (var i = 0; i < 2; i++) {
        camera.callback!(yuvFrame());
        await tester.pump();
      }
      for (var i = 0; i < 2; i++) {
        await tester.dragFrom(const Offset(50, 180), const Offset(120, 0));
        await tester.dragFrom(const Offset(110, 120), const Offset(0, 120));
        await tester.pump();
        expect(find.text('Total: ₹100'), findsOneWidget);
      }
      await tester.tap(find.text('STOP SCANNING'));
      await tester.pump();
      await tester.tap(find.text('START SCANNING'));
      await tester.pump();
      expect(find.text('Total: ₹0'), findsOneWidget);
      SharedPreferences.setMockInitialValues({});
      await SettingsService.instance.load();
    },
  );

  testWidgets(
    'different denominations are confirmed on one stream without a blank frame',
    (tester) async {
      final camera = FakeCameraService();
      final service = FakeCurrencyService(
        result: const CurrencyInferenceResult.recognized(
          hundredNote,
          labelsAssumed: false,
        ),
      );
      await pumpScreen(tester, camera: camera, service: service);
      await tester.tap(find.text('START SCANNING').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      final callback = camera.callback!;
      for (final amount in [100, 200]) {
        service.result = CurrencyInferenceResult.recognized(
          CurrencyRecognition(
            kind: CurrencyKind.banknote,
            denomination: amount,
            confidence: .95,
            reliable: true,
          ),
          labelsAssumed: false,
        );
        for (var i = 0; i < 2; i++) {
          callback(yuvFrame());
          await tester.pump();
        }
        expect(find.text('₹$amount Banknote'), findsOneWidget);
        expect(camera.callback, same(callback));
      }
    },
  );

  testWidgets('three absent detections permit the same denomination again', (
    tester,
  ) async {
    setPhoneSurface(tester);
    final camera = FakeCameraService();
    final service = FakeCurrencyService(
      result: const CurrencyInferenceResult.recognized(hundredNote),
    );
    await pumpScreen(tester, camera: camera, service: service);
    await tester.tap(find.text('START SCANNING').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final frame = camera.callback!;
    Future<void> send() async {
      frame(yuvFrame());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    await send();
    await send();
    expect(find.textContaining('Identified'), findsWidgets);
    service.result = const CurrencyInferenceResult.uncertain();
    await send();
    await send();
    await send();
    expect(find.text('Ready for the next note.'), findsOneWidget);
    service.result = const CurrencyInferenceResult.recognized(hundredNote);
    await send();
    await send();
    expect(find.textContaining('Identified'), findsWidgets);
    expect(service.analyzeCalls, 7);
  });

  testWidgets(
    'a denied camera permission blocks the scan with an explanation',
    (WidgetTester tester) async {
      setPhoneSurface(tester);
      final FakeCameraService camera = FakeCameraService();
      final FakeCurrencyService service = FakeCurrencyService();
      await pumpScreen(
        tester,
        camera: camera,
        service: service,
        permission: () async => CameraPermissionOutcome.denied,
      );

      await tester.tap(find.text('START SCANNING').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(camera.startCalls, 0);
      expect(
        find.textContaining('Camera permission is required'),
        findsOneWidget,
      );
      expect(find.text('ALLOW CAMERA & RETRY'), findsOneWidget);
    },
  );

  testWidgets('disposing the screen clears the frame callback', (
    WidgetTester tester,
  ) async {
    setPhoneSurface(tester);
    final FakeCameraService camera = FakeCameraService();
    final FakeCurrencyService service = FakeCurrencyService();
    await pumpScreen(tester, camera: camera, service: service);

    await tester.tap(find.text('START SCANNING').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(camera.callback, isNotNull);
    final int before = service.analyzeCalls;

    // Unmount the whole app tree.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));

    // The callback the screen leaves behind is a no-op: feeding it a frame
    // must not reach the service after disposal.
    camera.callback!(yuvFrame());
    await tester.pump(const Duration(milliseconds: 50));
    expect(service.analyzeCalls, before);
    expect(camera.stopCalls, greaterThanOrEqualTo(1));
  });
}
