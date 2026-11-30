import 'dart:ui';

import 'depth_sampling.dart';

/// Confirms same-frame ordinal comparisons across matched successive frames.
/// Raw per-image depth values are never smoothed across frames.
class RelativeDepthMemory {
  _Pair? _previous;
  String? _announced;
  void reset() {
    _previous = null;
    _announced = null;
  }

  String? update(List<ObjectDepthObservation> observations, DateTime now) {
    final valid = observations
        .where(
          (o) =>
              o.object.confidence >= .6 &&
              now.difference(o.timestamp) >= Duration.zero &&
              now.difference(o.timestamp) <= const Duration(seconds: 2),
        )
        .toList();
    final counts = <String, int>{};
    for (final observation in valid) {
      final name = observation.object.className;
      counts[name] = (counts[name] ?? 0) + 1;
    }
    _Pair? candidate;
    for (var i = 0; i < valid.length; i++) {
      for (var j = i + 1; j < valid.length; j++) {
        final a = valid[i], b = valid[j];
        if (a.timestamp != b.timestamp ||
            a.object.className == b.object.className ||
            counts[a.object.className] != 1 ||
            counts[b.object.className] != 1 ||
            (a.score - b.score).abs() < .2 ||
            _iou(a.object.boundingBox, b.object.boundingBox) > .1)
          continue;
        final near = a.score > b.score ? a : b;
        final far = a.score > b.score ? b : a;
        if (candidate == null ||
            near.score - far.score >
                candidate.near.score - candidate.far.score) {
          candidate = _Pair(near, far);
        }
      }
    }
    if (candidate == null) {
      reset();
      return null;
    }
    final previous = _previous;
    _previous = candidate;
    if (previous == null ||
        !candidate.near.timestamp.isAfter(previous.near.timestamp) ||
        now.difference(previous.near.timestamp) > const Duration(seconds: 4) ||
        previous.near.object.className != candidate.near.object.className ||
        previous.far.object.className != candidate.far.object.className ||
        _iou(
              previous.near.object.boundingBox,
              candidate.near.object.boundingBox,
            ) <
            .5 ||
        _iou(
              previous.far.object.boundingBox,
              candidate.far.object.boundingBox,
            ) <
            .5)
      return null;
    final key =
        '${candidate.near.object.className}|${candidate.far.object.className}';
    if (_announced == key) return null;
    _announced = key;
    return 'The ${candidate.near.object.className} appears closer than the ${candidate.far.object.className}.';
  }
}

class _Pair {
  _Pair(this.near, this.far);
  final ObjectDepthObservation near, far;
}

double _iou(Rect a, Rect b) {
  final intersection = a.intersect(b);
  if (intersection.isEmpty) return 0;
  final area = intersection.width * intersection.height;
  final union = a.width * a.height + b.width * b.height - area;
  return union <= 0 ? 0 : area / union;
}
