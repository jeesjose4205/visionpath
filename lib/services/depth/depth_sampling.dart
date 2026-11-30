import 'dart:math' as math;
import 'dart:ui';

import '../../models/depth_map.dart';
import '../../models/detected_object.dart';

class ObjectDepthObservation {
  const ObjectDepthObservation({
    required this.object,
    required this.score,
    required this.validFraction,
    required this.sampleCount,
    required this.region,
    required this.timestamp,
  });
  final DetectedObject object;

  /// Frame-normalized relative inverse depth, never a distance in metres.
  final double score;
  final double validFraction;
  final int sampleCount;
  final Rect region;
  final DateTime timestamp;
}

/// Returns null for clipped, invalid, small, or mostly unobserved regions.
ObjectDepthObservation? observeObjectDepth(
  DepthMap map,
  DetectedObject object,
  DateTime timestamp,
) {
  final box = object.boundingBox;
  if (box.width <= 0 ||
      box.height <= 0 ||
      !box.left.isFinite ||
      !box.top.isFinite ||
      !box.right.isFinite ||
      !box.bottom.isFinite)
    return null;
  final region = Rect.fromLTRB(
    (box.left + box.width * .2).clamp(0.0, 1.0),
    (box.top + box.height * .2).clamp(0.0, 1.0),
    (box.right - box.width * .2).clamp(0.0, 1.0),
    (box.bottom - box.height * .2).clamp(0.0, 1.0),
  );
  final values = <double>[];
  var total = 0;
  final x0 = math.max(0, (region.left * map.cols - .5).ceil());
  final x1 = math.min(map.cols - 1, (region.right * map.cols - .5).floor());
  final y0 = math.max(0, (region.top * map.rows - .5).ceil());
  final y1 = math.min(map.rows - 1, (region.bottom * map.rows - .5).floor());
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      total++;
      final value = map.cellAt(x, y);
      if (value.isFinite && value >= 0 && value <= 1) values.add(value);
    }
  }
  if (total == 0 || values.length < 8 || values.length / total < .8)
    return null;
  values.sort();
  final mid = values.length ~/ 2;
  final value = values.length.isOdd
      ? values[mid]
      : (values[mid - 1] + values[mid]) / 2;
  return ObjectDepthObservation(
    object: object,
    score: value,
    validFraction: values.length / total,
    sampleCount: values.length,
    region: region,
    timestamp: timestamp,
  );
}

double? sampleObjectDepth(DepthMap map, Rect box) => observeObjectDepth(
  map,
  DetectedObject(className: '', confidence: 1, boundingBox: box),
  DateTime.fromMillisecondsSinceEpoch(0),
)?.score;
