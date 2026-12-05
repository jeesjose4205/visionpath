import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/clothing_classifier.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'uses separate type and texture outputs and withholds uncertain results',
    () async {
      const channel = MethodChannel('visionpath/clothing');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'type' => List<double>.filled(27, 0),
          'pattern' => [.02, .04, .8, .05, .05, .04],
          _ => null,
        },
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      expect(await ClothingClassifier.type(Uint8List(0)), isNull);
      expect(await ClothingClassifier.pattern(Uint8List(0)), 'checked');
      expect(
        const ClothingItem('blue', 'shirt', 'checked').description,
        contains('checked'),
      );
    },
  );
}
