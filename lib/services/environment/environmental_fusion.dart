import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import '../../models/depth_map.dart';
import '../../models/detected_object.dart';
import '../depth/depth_sampling.dart';
import '../segmentation/segmentation_analysis.dart';

class FrameStamp {
  const FrameStamp({
    required this.session,
    required this.frame,
    required this.capturedAt,
    required this.rotation,
    required this.width,
    required this.height,
  });
  final int session, frame, rotation, width, height;
  final DateTime capturedAt;
  bool sameView(FrameStamp other) =>
      session == other.session &&
      frame == other.frame &&
      rotation == other.rotation &&
      width == other.width &&
      height == other.height &&
      capturedAt == other.capturedAt;
}

class ModelResult<T> {
  const ModelResult(this.stamp, this.completedAt, this.value);
  final FrameStamp stamp;
  final DateTime completedAt;
  final T value;
}

class EnvironmentalObject {
  const EnvironmentalObject({
    required this.id,
    required this.detection,
    required this.firstSeen,
    required this.lastSeen,
    required this.observations,
    required this.semanticSupport,
    required this.surfaceBelow,
    required this.depth,
  });
  final int id, observations;
  final DetectedObject detection;
  final DateTime firstSeen, lastSeen;

  /// Fraction of sampled box interior matching the detector's known class.
  final double? semanticSupport;

  /// Surface coverage near the base of the box, not proof of obstruction.
  final double? surfaceBelow;
  final ObjectDepthObservation? depth;
}

class EnvironmentalState {
  const EnvironmentalState({
    required this.stamp,
    required this.completedAt,
    required this.objects,
    required this.segmentation,
  });
  final FrameStamp stamp;
  final DateTime completedAt;
  final List<EnvironmentalObject> objects;
  final SegmentationSummary segmentation;
}

class EnvironmentalEvent {
  const EnvironmentalEvent({
    required this.semanticKey,
    required this.createdAt,
    required this.expiresAt,
    required this.object,
    required this.type,
  });
  final String semanticKey, type;
  final DateTime createdAt, expiresAt;
  final EnvironmentalObject object;
  String get sentence {
    final label = object.detection.className.toLowerCase();
    final article = RegExp(r'^[aeiou]').hasMatch(label) ? 'an' : 'a';
    final x = object.detection.centerX;
    final where = x < .33
        ? 'to your left'
        : x > .67
        ? 'to your right'
        : 'ahead';
    return "There's $article $label $where, with a visible surface nearby.";
  }
}

class _Track {
  _Track(this.id, this.object, this.first, this.last);
  final int id;
  DetectedObject object;
  final DateTime first;
  DateTime last;
  int count = 1;
}

/// Only joins data captured from the exact same upright frame. No hazard
/// decisions or metric distances are inferred from segmentation or relative depth.
class EnvironmentalFusion {
  final List<_Track> _tracks = [];
  final Set<int> _announced = {};
  int _nextId = 0;
  int? _session, _rotation;
  int? _lastFrame;
  EnvironmentalState? latest;
  void reset() {
    _tracks.clear();
    _announced.clear();
    latest = null;
    _session = null;
    _rotation = null;
    _lastFrame = null;
  }

  EnvironmentalState? fuse({
    required ModelResult<List<DetectedObject>> detections,
    required ModelResult<DepthMap> depth,
    required ModelResult<Uint8List> segmentation,
    required SegmentationSummary summary,
    required DateTime now,
  }) {
    final stamp = detections.stamp;
    if (!stamp.sameView(depth.stamp) ||
        !stamp.sameView(segmentation.stamp) ||
        now.difference(stamp.capturedAt) < Duration.zero ||
        now.difference(stamp.capturedAt) > const Duration(seconds: 2) ||
        detections.completedAt.isBefore(stamp.capturedAt) ||
        depth.completedAt.isBefore(stamp.capturedAt) ||
        segmentation.completedAt.isBefore(stamp.capturedAt) ||
        detections.completedAt.isAfter(now) ||
        depth.completedAt.isAfter(now) ||
        segmentation.completedAt.isAfter(now) ||
        segmentation.value.length != 512 * 512)
      return null;
    if (_session != stamp.session || _rotation != stamp.rotation) {
      reset();
      _session = stamp.session;
      _rotation = stamp.rotation;
    }
    if (_lastFrame != null && stamp.frame <= _lastFrame!) return null;
    _lastFrame = stamp.frame;
    final expired = _tracks
        .where((t) => now.difference(t.last) > const Duration(seconds: 8))
        .map((t) => t.id)
        .toSet();
    _tracks.removeWhere((t) => expired.contains(t.id));
    _announced.removeAll(expired);
    final assigned = <int>{};
    final result = <EnvironmentalObject>[];
    for (final object in detections.value) {
      _Track? best;
      var bestIou = .3;
      for (final t in _tracks) {
        if (assigned.contains(t.id) || t.object.className != object.className)
          continue;
        final v = _iou(t.object.boundingBox, object.boundingBox);
        if (v > bestIou) {
          best = t;
          bestIou = v;
        }
      }
      if (best == null) {
        best = _Track(_nextId++, object, now, now);
        _tracks.add(best);
      } else {
        best.object = object;
        best.last = now;
        best.count++;
      }
      assigned.add(best.id);
      final support = _sample(
        segmentation.value,
        object.boundingBox,
        _classIds[object.className.toLowerCase()] ?? const {},
      );
      final b = object.boundingBox;
      final below = Rect.fromLTRB(
        b.left,
        b.bottom,
        (b.right),
        math.min(1.0, b.bottom + .10),
      );
      final floor = _sample(segmentation.value, below, const {
        4,
        7,
        10,
        12,
        14,
        29,
        30,
      });
      result.add(
        EnvironmentalObject(
          id: best.id,
          detection: object,
          firstSeen: best.first,
          lastSeen: now,
          observations: best.count,
          semanticSupport: support,
          surfaceBelow: floor,
          depth: observeObjectDepth(depth.value, object, stamp.capturedAt),
        ),
      );
    }
    return latest = EnvironmentalState(
      stamp: stamp,
      completedAt: now,
      objects: List.unmodifiable(result),
      segmentation: summary,
    );
  }

  /// Generate only descriptions supported by repeated detections and matching
  /// semantic pixels. Event lifetime is short and never changes hazard ranking.
  EnvironmentalEvent? nextEvent(EnvironmentalState state, DateTime now) {
    if (now.difference(state.stamp.capturedAt) > const Duration(seconds: 2))
      return null;
    final candidates = state.objects
        .where(
          (o) =>
              o.observations >= 2 &&
              o.detection.confidence >= .65 &&
              o.depth != null &&
              (o.semanticSupport ?? 0) >= .35 &&
              (o.surfaceBelow ?? 0) >= .35 &&
              !_announced.contains(o.id),
        )
        .toList();
    // Ranking affects only ordinary descriptions, never established warnings.
    candidates.sort((a, b) {
      double score(EnvironmentalObject o) =>
          (1 - (o.detection.centerX - .5).abs() * 2) * .4 +
          o.detection.confidence * .3 +
          (o.semanticSupport ?? 0) * .3;
      return score(b).compareTo(score(a));
    });
    for (final o in candidates) {
      return EnvironmentalEvent(
        semanticKey: 'object_surface:${o.id}',
        createdAt: now,
        expiresAt: state.stamp.capturedAt.add(const Duration(seconds: 2)),
        object: o,
        type: 'object_near_visible_surface',
      );
    }
    return null;
  }

  void markAnnounced(EnvironmentalEvent event) =>
      _announced.add(event.object.id);
}

const _classIds = <String, Set<int>>{
  'person': {13},
  'chair': {20, 31},
  'table': {16},
  'car': {21},
  'bed': {8},
  'couch': {24},
  'sofa': {24},
};
double? _sample(Uint8List mask, Rect box, Set<int> classes) {
  if (classes.isEmpty || box.width <= 0 || box.height <= 0) return null;
  final left = box.left.clamp(0.0, 1.0),
      right = box.right.clamp(0.0, 1.0),
      top = box.top.clamp(0.0, 1.0),
      bottom = box.bottom.clamp(0.0, 1.0);
  if (left >= right || top >= bottom) return null;
  var matched = 0, total = 0;
  for (var y = 0; y < 12; y++) {
    final yy = ((top + (y + .5) * (bottom - top) / 12) * 512).floor().clamp(
      0,
      511,
    );
    for (var x = 0; x < 12; x++) {
      final xx = ((left + (x + .5) * (right - left) / 12) * 512).floor().clamp(
        0,
        511,
      );
      if (classes.contains(mask[yy * 512 + xx])) matched++;
      total++;
    }
  }
  return matched / total;
}

double _iou(Rect a, Rect b) {
  final i = a.intersect(b);
  if (i.isEmpty) return 0;
  final area = i.width * i.height;
  final union = a.width * a.height + b.width * b.height - area;
  return union <= 0 ? 0 : area / union;
}
