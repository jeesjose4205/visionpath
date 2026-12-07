import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'depth_view.dart';
import '../../models/app_settings.dart';
import '../../models/depth_map.dart';
import '../../models/depth_result.dart';
import '../../models/depth_scene.dart';
import '../../models/detected_object.dart';
import '../../models/object_position.dart';
import '../../models/proximity_level.dart';

/// The model tensor is square. Its unpadded grid has the aspect ratio of
/// the upright detector input (including the rounding of odd dimensions).
class DepthInputLayout {
  DepthInputLayout(int width, int height)
    : cols = math.max(1, (224 * width / math.max(width, height)).round()),
      rows = math.max(1, (224 * height / math.max(width, height)).round());
  final int cols, rows;
  int get left => (224 - cols) ~/ 2;
  int get top => (224 - rows) ~/ 2;
  int index(int x, int y) => (top + y) * 224 + left + x;

  Float32List decode(Uint8List tensor, double scale, int zeroPoint) {
    final meters = Float32List(cols * rows);
    for (var y = 0; y < rows; y++) {
      final offset = index(0, y);
      for (var x = 0; x < cols; x++) {
        meters[y * cols + x] = (tensor[offset + x] - zeroPoint) * scale;
      }
    }
    return meters;
  }
}

/// Camera-axis depths from FastDepth. The inherited relative channel is only
/// for the existing semantic fusion and overlay. It never supplies metres.
typedef SurfaceSample = ({
  double depth,
  double nearest,
  double support,
  bool alternate,
});

class MetricDepthMap extends DepthMap {
  MetricDepthMap._(
    int width,
    int height,
    this.meters,
    Float32List near,
    this.minimum,
    this.median,
    this.maximum,
    this.validFraction,
  ) : super(cols: width, rows: height, cells: near);

  final Float32List meters;
  final double minimum, median, maximum, validFraction;
  static bool usable(double d) => d.isFinite && d >= .25 && d <= 8;

  static MetricDepthMap? validated(
    int w,
    int h,
    Float32List values, {
    void Function(String)? reject,
  }) {
    if (w < 3 || h < 3 || values.length != w * h) {
      reject?.call('outputDimensions');
      return null;
    }
    final near = Float32List(values.length);
    final histogram = List<int>.filled(81, 0);
    var valid = 0;
    double minimum = double.infinity, maximum = 0;
    for (var i = 0; i < values.length; i++) {
      final d = values[i];
      if (!usable(d)) {
        near[i] = double.nan;
        continue;
      }
      valid++;
      minimum = math.min(minimum, d);
      maximum = math.max(maximum, d);
      histogram[(10 * d).floor()]++;
      near[i] = 1 / (1 + d);
    }
    if (valid < math.max(12, .03 * values.length)) {
      reject?.call('invalidMapCoverage');
      return null;
    }
    var cumulative = 0, first = -1, medianBin = -1;
    for (var i = 0; i < histogram.length; i++) {
      cumulative += histogram[i];
      if (medianBin < 0 && cumulative >= .5 * valid) medianBin = i;
      if (first < 0 && cumulative >= .05 * valid) first = i;
      if (cumulative >= .95 * valid) {
        if (i - first < 2) {
          final plateau = (medianBin + .5) / 10;
          // A nearly constant map may still contain a small resolved foreground.
          // Keep only coherent islands distinct from that plateau. An isolated
          // pixel or a constant wall cannot establish a metric observation.
          if (maximum - minimum < .25) {
            // Quantized predictions of a nearly planar surface often span
            // only adjacent output codes. Require a resolved contiguous
            // patch at a second level rather than a minimum range in metres.
            var resolved = false;
            final median = values.firstWhere(
              (v) => usable(v) && (10 * v).floor() == medianBin,
            );
            for (var y = 0; !resolved && y < h - 1; y++) {
              for (var x = 0; x < w - 2; x++) {
                final k = y * w + x, d = values[k];
                if (!usable(d) || (d - median).abs() < .06) continue;
                if ([k + 1, k + 2, k + w, k + w + 1, k + w + 2].every(
                  (n) => usable(values[n]) && (values[n] - d).abs() < .04,
                )) {
                  resolved = true;
                  break;
                }
              }
            }
            if (resolved) break;
            reject?.call('flatMap');
            return null;
          }
          final supported = Uint8List(values.length);
          bool any = false;
          for (var y = 0; y < h - 1; y++) {
            for (var x = 0; x < w - 1; x++) {
              final k = y * w + x, anchor = values[k];
              if (!usable(anchor) || (anchor - plateau).abs() < .25) continue;
              bool coherent(int i) =>
                  usable(values[i]) &&
                  (values[i] - plateau).abs() >= .25 &&
                  (values[i] - anchor).abs() <= math.max(.15, anchor * .12);
              if (!coherent(k + 1) ||
                  !coherent(k + w) ||
                  !coherent(k + w + 1)) {
                continue;
              }
              final across =
                  x + 2 < w && coherent(k + 2) && coherent(k + w + 2);
              final down =
                  y + 2 < h && coherent(k + 2 * w) && coherent(k + 2 * w + 1);
              if (!across && !down) continue;
              any = true;
              supported[k] = supported[k + 1] = supported[k + w] =
                  supported[k + w + 1] = 1;
              if (across) supported[k + 2] = supported[k + w + 2] = 1;
              if (down) supported[k + 2 * w] = supported[k + 2 * w + 1] = 1;
            }
          }
          if (!any) {
            reject?.call('flatMap');
            return null;
          }
          for (var k = 0; k < values.length; k++) {
            if (supported[k] == 0) {
              if (usable(values[k])) valid--;
              values[k] = double.nan;
              near[k] = double.nan;
            }
          }
        }
        break;
      }
    }
    return MetricDepthMap._(
      w,
      h,
      values,
      near,
      minimum,
      medianBin / 10,
      maximum,
      valid / values.length,
    );
  }

  double cameraRange(double z, Offset point, double? verticalTanHalfFov) {
    if (verticalTanHalfFov == null) return z;
    final x = (2 * point.dx - 1) * verticalTanHalfFov * cols / rows;
    final y = (2 * point.dy - 1) * verticalTanHalfFov;
    return z * math.sqrt(1 + x * x + y * y);
  }

  DetectedObject? atDetection(
    DetectedObject object,
    Duration stamp,
    double? fov,
  ) {
    final s = sample(object.boundingBox);
    if (s == null) return null;
    return object.copyWith(
      distanceMeters: cameraRange(s.depth, object.boundingBox.center, fov),
      distanceConfidence: s.support,
      depthObservedAt: stamp,
      distanceSource: DistanceSource.atDetection,
    );
  }

  /// Sample distinct interior pixels. A nearer cluster must have support
  /// across the central region before it can displace a background surface.
  SurfaceSample? sample(Rect box, {void Function(String)? reject}) {
    final clipped = box.intersect(const Rect.fromLTWH(0, 0, 1, 1));
    if (!box.isFinite || clipped.isEmpty) {
      reject?.call('invalidBox');
      return null;
    }
    String reason = 'insufficientPixels';
    SurfaceSample? probe(double margin, bool alternate) {
      final region = Rect.fromLTRB(
        clipped.left + margin * clipped.width,
        clipped.top + margin * clipped.height,
        clipped.right - margin * clipped.width,
        clipped.bottom - margin * clipped.height,
      );
      // Include pixel centres inside the actual visible box, never padding or a neighbouring pixel.
      final x0 = (region.left * cols - .5).ceil().clamp(0, cols),
          x1 = (region.right * cols - .5).floor().clamp(-1, cols - 1) + 1;
      final y0 = (region.top * rows - .5).ceil().clamp(0, rows),
          y1 = (region.bottom * rows - .5).floor().clamp(-1, rows - 1) + 1;
      final small = clipped.width * cols < 7 || clipped.height * rows < 7;
      final values = <double>[];
      var total = 0;
      for (var y = y0; y < y1; y += math.max(1, (y1 - y0) ~/ 11)) {
        for (var x = x0; x < x1; x += math.max(1, (x1 - x0) ~/ 11)) {
          total++;
          final d = meters[y * cols + x];
          if (usable(d)) values.add(d);
        }
      }
      if (total < (small ? 3 : 6)) {
        reason = 'insufficientPixels';
        return null;
      }
      if (values.length < (small ? 3 : 6) || values.length < total * .65) {
        reason = 'unsupportedOrInvalidDepth';
        return null;
      }
      values.sort();
      final seed = values[(values.length * .30).floor()];
      final tolerance = math.max(.15, seed * .18);
      final group = values.where((d) => (d - seed).abs() <= tolerance).toList();
      if (group.length < (small ? .85 : .52) * values.length ||
          values[(values.length * .13).floor()] < seed - 2 * tolerance) {
        reason = 'mixedSurfaces';
        return null;
      }
      return (
        depth: group[group.length ~/ 2],
        nearest: group[group.length ~/ 5],
        support:
            group.length /
            total *
            (small ? .65 : 1.0) *
            (alternate ? .85 : 1.0),
        alternate: alternate,
      );
    }

    final central = probe(.18, false);
    if (central != null) return central;
    // An ambiguous silhouette needs stronger central evidence. An undersampled
    // box instead needs all of its own pixels. Never enlarge beyond its edges.
    final fallback = reason == 'mixedSurfaces'
        ? probe(.32, true)
        : probe(0, true);
    if (fallback == null) reject?.call(reason);
    return fallback;
  }
}

ProximityLevel _proximity(double d, ObstacleSensitivity sensitivity) {
  final k = switch (sensitivity) {
    ObstacleSensitivity.low => .85,
    ObstacleSensitivity.medium => 1.0,
    ObstacleSensitivity.high => 1.2,
  };
  if (d < .55 * k) return ProximityLevel.veryNear;
  if (d < 1.5 * k) return ProximityLevel.near;
  if (d < 3 * k) return ProximityLevel.medium;
  return ProximityLevel.far;
}

class MetricSceneTracker {
  List<DetectedObject> _previous = [];
  final Map<int, DepthView> _measuredViews = {};
  int _nextId = 0;
  DateTime? _stamp;

  void reset() {
    _previous = [];
    _measuredViews.clear();
    _stamp = null;
  }

  static double _overlap(Rect a, Rect b) {
    final r = a.intersect(b);
    if (r.isEmpty) return 0;
    final area = r.width * r.height;
    return area / (a.width * a.height + b.width * b.height - area);
  }

  // Exclude ambiguous associations, including two new boxes claiming one track.
  DetectedObject? _match(DetectedObject o, List<DetectedObject> current) {
    bool matches(DetectedObject a, DetectedObject b) =>
        a.className == b.className &&
        _overlap(a.boundingBox, b.boundingBox) > .62;
    final candidates = _previous.where((p) => matches(o, p)).toList();
    if (candidates.length != 1 ||
        current.where((n) => matches(n, candidates.first)).length != 1) {
      return null;
    }
    return candidates.first;
  }

  DetectedObject? _retain(
    DetectedObject obj,
    List<DetectedObject> all,
    DateTime at,
    DepthView? view,
    Duration limit,
    void Function(String)? reject,
  ) {
    final prev = _match(obj, all);
    if (prev == null || prev.depthObservedAt == null) {
      reject?.call('trackMismatch/${obj.className}');
      return null;
    }
    final age =
        Duration(microseconds: at.microsecondsSinceEpoch) -
        prev.depthObservedAt!;
    final a = obj.boundingBox, b = prev.boundingBox;
    if (age.isNegative || age > limit) {
      reject?.call('trackExpired/${obj.className}');
      return null;
    }
    final reference = _measuredViews[prev.depthTrackId];
    if (_overlap(a, b) < .75 ||
        (a.width / b.width - 1).abs() > .13 ||
        (a.height / b.height - 1).abs() > .13 ||
        reference != null &&
            (!reference.agrees(view) || !reference.agrees(view, a))) {
      reject?.call('viewOrBoxMoved/${obj.className}');
      return null;
    }
    return prev;
  }

  DetectedObject _held(DetectedObject obj, DetectedObject prev, bool metric) =>
      obj.copyWith(
        distanceMeters: metric ? prev.distanceMeters : null,
        distanceConfidence: (prev.distanceConfidence ?? 0) * .75,
        proximity: prev.proximity,
        depthTrackId: prev.depthTrackId,
        depthObservedAt: prev.depthObservedAt,
        distanceSource: DistanceSource.retained,
      );

  List<DetectedObject> between(
    List<DetectedObject> objects,
    DateTime at,
    bool metric, {
    DepthView? view,
    Duration retention = const Duration(milliseconds: 450),
    void Function(String)? reject,
  }) {
    final kept = <DetectedObject>[];
    final result = objects.map((obj) {
      final prev = _retain(obj, objects, at, view, retention, reject);
      if (prev == null) return obj;
      kept.add(prev);
      return _held(obj, prev, metric);
    }).toList();
    _save(kept);
    return result;
  }

  void _save(List<DetectedObject> tracks) {
    _previous = tracks;
    final ids = tracks.map((t) => t.depthTrackId).toSet();
    _measuredViews.removeWhere((id, _) => !ids.contains(id));
  }

  DepthScene analyze(
    MetricDepthMap map,
    List<DetectedObject> objects,
    DateTime at, {
    required bool metric,
    required ObstacleSensitivity sensitivity,
    required double cameraHeight,
    required double pitchDegrees,
    double? verticalTanHalfFov,
    DepthView? view,
    DepthView? liveView,
    DepthView? detectionView,
    DepthView? midwayView,
    bool allowObjects = true,
    Duration retention = const Duration(milliseconds: 450),
    void Function(String)? reject,
  }) {
    final elapsed = _stamp == null ? 0 : at.difference(_stamp!).inMilliseconds;
    if (elapsed <= 0 || elapsed > math.max(800, retention.inMilliseconds)) {
      reset();
    }
    // NYU labels are axial z. When the lens calibration is available,
    // back-project the sampled centre ray to get camera-to-surface range.
    double range(double z, Offset point) =>
        map.cameraRange(z, point, verticalTanHalfFov);

    final measured = <ObjectWithDepth>[];
    final enriched = <DetectedObject>[];
    final tracks = <DetectedObject>[];
    for (final detection in objects) {
      final box = detectionView != null && view != null
          ? detectionView.trackBox(
              view,
              detection.boundingBox,
              midway: midwayView,
            )
          : detection.boundingBox;
      if (!allowObjects ||
          box == null ||
          liveView != null &&
              view != null &&
              !view.agrees(liveView, box, true)) {
        enriched.add(detection);
        reject?.call('objectMoved/${detection.className}');
        continue;
      }
      final obj = box == detection.boundingBox
          ? detection
          : detection.copyWith(
              boundingBox: box,
              position: ObjectPosition.fromCenterX(box.center.dx),
            );
      var failure = '';
      final s = map.sample(
        obj.boundingBox,
        reject: (r) {
          failure = r;
          reject?.call('$r/${obj.className}');
        },
      );
      if (s == null) {
        // A transient sampling gap can retain a stable track. Conflicting
        // surfaces or out-of-range readings explicitly invalidate old evidence.
        final prev = failure == 'insufficientPixels'
            ? _retain(obj, objects, at, view, retention, reject)
            : null;
        if (prev != null) tracks.add(prev);
        // A failed cross-frame probe has no measurement at the shifted box.
        // Keep the detector coordinates for sampling its exact exposure.
        enriched.add(prev == null ? detection : _held(obj, prev, metric));
        continue;
      }
      final candidate = _match(obj, objects);
      final reference = _measuredViews[candidate?.depthTrackId];
      final matched =
          reference == null || reference.agrees(view, obj.boundingBox)
          ? candidate
          : null;
      final previous = matched?.distanceMeters;
      final id = matched?.depthTrackId ?? ++_nextId;
      if (view != null) _measuredViews[id] = view;
      final source = s.alternate
          ? DistanceSource.alternateRegion
          : DistanceSource.fastDepth;
      final observed = Duration(microseconds: at.microsecondsSinceEpoch);
      var depth = range(
        s.depth,
        obj.boundingBox.intersect(const Rect.fromLTWH(0, 0, 1, 1)).center,
      );
      var proximity = _proximity(s.nearest, sensitivity);
      if (previous != null &&
          elapsed > 0 &&
          (previous - depth).abs() <= math.max(.6, previous * .5)) {
        final change = (depth - previous).abs();
        final gain = change < math.max(.15, .06 * depth)
            ? .30
            : depth < previous
            ? .88
            : .68;
        // A rapidly closing, already nearby surface receives early warning.
        if (previous - depth > .4 &&
            (previous - depth) * 1000 / elapsed > 1 &&
            s.nearest < 2 &&
            proximity == ProximityLevel.medium) {
          proximity = ProximityLevel.near;
        }
        depth = previous + gain * (depth - previous);
      }
      tracks.add(
        obj.copyWith(
          depthTrackId: id,
          depthObservedAt: observed,
          distanceSource: source,
          distanceMeters: depth,
          proximity: proximity,
          distanceConfidence: s.support,
        ),
      );
      final result = obj.copyWith(
        depthTrackId: id,
        depthObservedAt: observed,
        distanceSource: source,
        distanceMeters: metric ? depth : null,
        proximity: proximity,
        distanceConfidence: s.support,
      );
      enriched.add(result);
      measured.add(
        ObjectWithDepth(
          object: result,
          depth: DepthResult(
            relativeDepth: 1 / (1 + depth),
            normalizedDepth: 1 / (1 + depth),
            proximity: proximity,
            confidence: s.support,
            estimatedDistance: result.distanceMeters,
          ),
        ),
      );
    }

    final regions = <PathRegionAssessment>[];
    for (final region in PathRegion.values) {
      final x = region.index / 3;
      final box = Rect.fromLTWH(x + .045, .30, 1 / 3 - .09, .37);
      final upper = map.sample(Rect.fromLTRB(box.left, .30, box.right, .47));
      final lower = map.sample(Rect.fromLTRB(box.left, .50, box.right, .67));
      // A near, vertically coherent surface above the bottom floor band.
      // A receding floor usually has substantially different depths by row.
      final coherent =
          upper != null &&
          lower != null &&
          (upper.depth - lower.depth).abs() <
              math.max(.15, upper.depth * .15) &&
          _proximity(lower.nearest, sensitivity).index >=
              ProximityLevel.near.index;
      var floor = false;
      if (coherent && verticalTanHalfFov != null) {
        final pitch = pitchDegrees * math.pi / 180;
        final belowCamera =
            lower.depth *
            (math.sin(pitch) + .17 * verticalTanHalfFov * math.cos(pitch));
        floor = belowCamera >= cameraHeight * .82;
      }
      final surface =
          coherent &&
          !floor &&
          (liveView == null ||
              view != null && view.agrees(liveView, box, true));
      final support = surface ? math.min(upper.support, lower.support) : 0.0;
      regions.add(
        PathRegionAssessment(
          region: region,
          openRatio: 0,
          nearestDepth: surface ? 1 / (1 + lower.depth) : 0,
          blockLevel: surface
              ? DepthBlockLevel.blocked
              : DepthBlockLevel.unknown,
          confidence: support,
        ),
      );
      if (!surface ||
          enriched.any(
            (o) => o.proximity != null && o.boundingBox.contains(box.center),
          )) {
        continue;
      }
      enriched.add(
        DetectedObject(
          className: 'obstacle',
          confidence: support,
          boundingBox: box,
          position: ObjectPosition.fromCenterX(box.center.dx),
          proximity: _proximity(lower.nearest, sensitivity),
          distanceMeters: metric ? range(lower.depth, box.center) : null,
          distanceConfidence: support,
        ),
      );
    }
    _save(tracks);
    _stamp = at;
    return DepthScene(
      depthMap: map,
      engineType: DepthEngineType.fastDepth,
      usedFallback: false,
      objectsWithDepth: measured,
      enrichedObjects: enriched,
      regions: regions,
      unknownObstacleDetected: enriched.length > objects.length,
      overallConfidence: measured.isEmpty
          ? 0
          : measured.map((m) => m.depth.confidence).reduce((a, b) => a + b) /
                measured.length,
    );
  }
}
