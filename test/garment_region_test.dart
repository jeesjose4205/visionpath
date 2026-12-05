import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/clothing_classifier.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('uncertain shirt and top evidence cannot force either subtype', () {
    final ambiguous = List.filled(16, -5.0)
      ..[0] = 5
      ..[1] = 5;
    expect(
      ClothingClassifier.garmentDecision(
        ambiguous,
        ambiguous,
        temperature: 1,
        threshold: .8,
      ),
      isNull,
    );
    expect(ClothingClassifier.compatibleSubtype('trousers', 'jeans'), isTrue);
    expect(
      ClothingClassifier.compatibleSubtype('shirt or blouse', 'T-shirt'),
      isFalse,
    );
  });
  test('a jacket candidate must also win at the outerwear family level', () {
    final logits = List.filled(16, -8.0)
      ..[4] = 3
      ..[0] = 2.9
      ..[1] = 2.8;
    expect(
      ClothingClassifier.garmentDecision(
        logits,
        logits,
        temperature: 1,
        threshold: .3,
      ),
      isNull,
    );
  });
  test('letterboxing preserves a tall garment and fills side padding', () {
    final rgba = Uint8List(4 * 8 * 4)..fillRange(0, 4 * 8 * 4, 250);
    final rgb = clothingPixels(rgba, 4, 8, 8, letterbox: true);
    expect(rgb[0], 127);
    expect(rgb[3 * 3], 250);
    expect(rgb[7 * 3], 127);
  });
  test('small partial region abstains before second inference', () async {
    const channel = MethodChannel('visionpath/clothing');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      return [...List.filled(12, 0.0), .48, .48, .52, .52];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final result = await ClothingClassifier.specialist(
      Uint8List(64 * 64 * 4),
      64,
      64,
    );
    expect(result?.label, isNull);
    expect(calls, 1);
  });
}
