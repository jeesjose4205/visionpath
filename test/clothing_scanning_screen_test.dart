import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:visionpath/services/clothing_classifier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:visionpath/screens/clothing_assistant_screen.dart';
import 'package:visionpath/services/camera_service.dart';

import 'currency_recognition_screen_test.dart' show FakeCameraService, yuvFrame;

void main() {
  testWidgets(
    '30 successive garment results use one stream and recover from a classifier error',
    (tester) async {
      final camera = FakeCameraService();
      const channel = MethodChannel('visionpath/clothing');
      final messenger = tester.binding.defaultBinaryMessenger;
      final speaking = Completer<int>();
      final spoken = <String>[];
      const tts = MethodChannel('flutter_tts');
      messenger.setMockMethodCallHandler(tts, (call) async {
        if (call.method == 'speak') {
          spoken.add(call.arguments.toString());
          if (spoken.length == 1) return speaking.future;
        }
        return 1;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(tts, null));
      int current = 0, calls = 0;
      final names = [
        'shirt',
        'T-shirt',
        'trousers',
        'jeans',
        'dress',
        'jacket',
      ];
      int? locatorInputLength;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'locate' && current == 28) {
          locatorInputLength = (call.arguments as Uint8List).length;
          return {
            'type': 'top',
            'score': .98,
            'left': .1,
            'top': .1,
            'right': .9,
            'bottom': .9,
          };
        }
        if (call.method != 'type') return null;
        if ((call.arguments as Uint8List).length != 224 * 224 * 3) {
          throw StateError('Invalid classifier input size');
        }
        if (current >= 28) return List<double>.filled(27, 0);
        if (++calls == 1) throw PlatformException(code: 'temporary');
        return List<double>.generate(
          27,
          (i) =>
              i == ClothingClassifier.labels.indexOf(names[(current ~/ 2) % 6])
              ? 12
              : 0,
        );
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        ChangeNotifierProvider<CameraService>.value(
          value: camera,
          child: MaterialApp(
            home: ClothingAssistantScreen(
              requestCameraPermission: () async => true,
            ),
          ),
        ),
      );
      await tester.tap(find.text('START SCANNING'));
      await tester.pump();
      for (current = 0; current < 30; current++) {
        for (var j = 0; j < 3; j++) {
          final frame = yuvFrame(
            width: 32,
            height: 32,
            luma: 100 + current % 3 * 16,
            cb: current.isEven ? 180 : 70,
            cr: current.isEven ? 65 : 190,
          );
          camera.callback!(frame);
          await tester.pump();
          await tester.pump();
        }
        expect(
          find.textContaining(
            current == 29
                ? 'Clothing type uncertain.'
                : current == 28
                ? ' top.'
                : ' ${names[(current ~/ 2) % 6]}.',
          ),
          findsOneWidget,
          reason: 'event $current',
        );
      }
      expect(locatorInputLength, 320 * 320 * 3);
      expect(spoken.length, 1);
      speaking.complete(1);
      await tester.pump();
      expect(spoken.last, contains('Centre the whole garment'));
      expect(spoken.length, 2);
      expect(camera.startCalls, 1);
      await tester.tap(find.text('STOP SCANNING'));
      await tester.pump();
    },
  );
  testWidgets(
    'two distinct frames confirm a localized garment and a dark view clears it',
    (tester) async {
      final camera = FakeCameraService();
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('visionpath/clothing');
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'garment') return null;
        return [
          ...List.generate(12, (i) => i == 10 ? 80.0 : -10.0),
          .1,
          .1,
          .9,
          .9,
        ];
      });
      const speech = MethodChannel('flutter_tts');
      messenger.setMockMethodCallHandler(speech, (_) async => 1);
      addTearDown(() {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(speech, null);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<CameraService>.value(
          value: camera,
          child: MaterialApp(
            home: ClothingAssistantScreen(
              requestCameraPermission: () async => true,
            ),
          ),
        ),
      );
      await tester.tap(find.text('START SCANNING'));
      await tester.pump();
      final first = yuvFrame(
        width: 48,
        height: 48,
        luma: 120,
        cb: 128,
        cr: 128,
      );
      for (var i = 0; i < 3; i++) {
        camera.callback!(first);
        await tester.pump();
        await tester.pump();
      }
      expect(find.textContaining(' dress.'), findsNothing);
      camera.callback!(
        yuvFrame(width: 48, height: 48, luma: 120, cb: 128, cr: 128),
      );
      await tester.pump();
      await tester.pump();
      expect(find.textContaining(' dress.'), findsOneWidget);
      camera.callback!(
        yuvFrame(width: 48, height: 48, luma: 0, cb: 128, cr: 128),
      );
      await tester.pump();
      expect(find.textContaining(' dress.'), findsNothing);
      expect(find.textContaining('too dark'), findsOneWidget);
      await tester.tap(find.text('STOP SCANNING'));
      await tester.pump();
    },
  );
  testWidgets('clothing waits for Start and stops the live stream on request', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    const speech = MethodChannel('flutter_tts');
    messenger.setMockMethodCallHandler(speech, (_) async => 1);
    addTearDown(() => messenger.setMockMethodCallHandler(speech, null));
    final camera = FakeCameraService();
    await tester.pumpWidget(
      ChangeNotifierProvider<CameraService>.value(
        value: camera,
        child: MaterialApp(
          home: ClothingAssistantScreen(
            requestCameraPermission: () async => true,
          ),
        ),
      ),
    );
    expect(camera.startCalls, 0);
    await tester.tap(find.text('START SCANNING'));
    await tester.pump();
    expect(camera.startCalls, 1);
    expect(find.text('STOP SCANNING'), findsOneWidget);
    await tester.tap(find.text('STOP SCANNING'));
    await tester.pump();
    expect(camera.stopCalls, 1);
    expect(find.text('START SCANNING'), findsOneWidget);
  });
}
