import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/depth/depth_alignment.dart';

void main() {
  final values = Float32List.fromList(List.generate(16, (i) => i.toDouble()));
  test('landscape central crop leaves both sides unknown', () {
    final map = alignSquareDepth(values, 8, 4, resolution: 4);
    expect(map[0].isNaN, isTrue);
    expect(map[3].isNaN, isTrue);
    expect(map[1], closeTo(1 / 15, 1e-6));
    expect(map[2], closeTo(3 / 15, 1e-6));
  });
  test('portrait central crop leaves top and bottom unknown', () {
    final map = alignSquareDepth(values, 4, 8, resolution: 4);
    expect(map[0].isNaN, isTrue);
    expect(map[12].isNaN, isTrue);
    expect(map[4], closeTo(4 / 15, 1e-6));
    expect(map[8], closeTo(12 / 15, 1e-6));
  });
  test('invalid and constant output is rejected', () {
    expect(
      () => alignSquareDepth(Float32List(16), 4, 4, resolution: 4),
      throwsArgumentError,
    );
    final invalid = Float32List.fromList(values)..[0] = double.nan;
    expect(
      () => alignSquareDepth(invalid, 4, 4, resolution: 4),
      throwsArgumentError,
    );
  });
}
