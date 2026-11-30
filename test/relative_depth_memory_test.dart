import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/models/depth_map.dart';
import 'package:visionpath/models/detected_object.dart';
import 'package:visionpath/services/depth/depth_sampling.dart';
import 'package:visionpath/services/depth/relative_depth_memory.dart';

DetectedObject object(String name, Rect box, [double confidence = .9]) =>
    DetectedObject(className: name, boundingBox: box, confidence: confidence);
void main() {
  final now = DateTime.utc(2026);
  final a = object('chair', const Rect.fromLTRB(0, 0, .4, 1));
  final b = object('table', const Rect.fromLTRB(.6, 0, 1, 1));
  ObjectDepthObservation obs(DetectedObject o, double score, DateTime time) =>
      ObjectDepthObservation(
        object: o,
        score: score,
        validFraction: 1,
        sampleCount: 20,
        region: o.boundingBox,
        timestamp: time,
      );
  test('requires a repeated same-frame ordering and suppresses repetition', () {
    final memory = RelativeDepthMemory();
    expect(memory.update([obs(a, .8, now), obs(b, .3, now)], now), isNull);
    final later = now.add(const Duration(seconds: 1));
    expect(
      memory.update([obs(a, .7, later), obs(b, .2, later)], later),
      'The chair appears closer than the table.',
    );
    expect(
      memory.update([obs(a, .9, later), obs(b, .1, later)], later),
      isNull,
    );
  });
  test('does not compare stale, ambiguous or reversed observations', () {
    final memory = RelativeDepthMemory();
    expect(memory.update([obs(a, .8, now), obs(b, .3, now)], now), isNull);
    final later = now.add(const Duration(seconds: 1));
    expect(
      memory.update([obs(a, .2, later), obs(b, .8, later)], later),
      isNull,
    );
    expect(
      memory.update([obs(a, .5, later), obs(b, .55, later)], later),
      isNull,
    );
    expect(
      memory.update([
        obs(a, .8, now),
        obs(b, .3, now),
      ], now.add(const Duration(seconds: 5))),
      isNull,
    );
  });
  test('rejects a mostly unobserved crop', () {
    final values = List<double>.filled(100, double.nan);
    for (var y = 0; y < 10; y++) {
      for (var x = 0; x < 3; x++) {
        values[y * 10 + x] = .9;
      }
    }
    final map = DepthMap(cols: 10, rows: 10, cells: values);
    expect(
      observeObjectDepth(
        map,
        object('chair', const Rect.fromLTRB(0, 0, 1, 1)),
        now,
      ),
      isNull,
    );
  });
}
