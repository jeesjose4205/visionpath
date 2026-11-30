import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/segmentation/segmentation_analysis.dart';

void main() {
  test('floor and obstruction are assessed separately in three regions', () {
    final mask = Uint8List.fromList(List.filled(12 * 6, 4));
    for (var y = 3; y < 6; y++) {
      for (var x = 4; x < 8; x++) {
        mask[y * 12 + x] = 20;
      }
    }
    final result = analyzeSegmentation(mask, width: 12, height: 6);
    expect(result.regions[0].observation, SurfaceObservation.visible);
    expect(result.regions[1].observation, SurfaceObservation.obstructed);
    expect(result.regions[2].observation, SurfaceObservation.visible);
  });
  test('unrecognized pixels and doors do not imply floor or safety', () {
    final mask = Uint8List.fromList(List.filled(60, 15));
    final result = analyzeSegmentation(mask, width: 10, height: 6);
    expect(result.doorFraction, 1);
    expect(
      result.regions.every((r) => r.observation == SurfaceObservation.unknown),
      isTrue,
    );
  });
  test('rejects malformed masks', () {
    expect(
      () => analyzeSegmentation(Uint8List(2), width: 4, height: 4),
      throwsArgumentError,
    );
  });
  test('passage cue requires both side walls and a central floor', () {
    final mask = Uint8List.fromList(List.filled(12 * 10, 4));
    for (var y = 2; y < 6; y++) {
      for (var x = 0; x < 4; x++) {
        mask[y * 12 + x] = 1;
        mask[y * 12 + 11 - x] = 1;
      }
    }
    expect(
      analyzeSegmentation(mask, width: 12, height: 10).possiblePassage,
      isTrue,
    );
    for (var y = 2; y < 6; y++) {
      for (var x = 8; x < 12; x++) {
        mask[y * 12 + x] = 9;
      }
    }
    expect(
      analyzeSegmentation(mask, width: 12, height: 10).possiblePassage,
      isFalse,
    );
  });
}
