import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';

/// Low-resolution luminance samples in the same upright coordinates as YOLO.
/// Used to reject old measurements, never to estimate metres.
class DepthView {
  DepthView(this.width, this.height, this.turns, this.luma);
  final int width, height, turns;
  final Uint8List luma;
  static const cols = 32, rows = 24;

  static DepthView? capture(CameraImage image, int turns) {
    if (image.format.group != ImageFormatGroup.yuv420 || image.planes.isEmpty) {
      return null;
    }
    final y = image.planes.first, w = image.width, h = image.height;
    final stride = y.bytesPerPixel ?? 1;
    if (w < 1 ||
        h < 1 ||
        (h - 1) * y.bytesPerRow + (w - 1) * stride >= y.bytes.length) {
      return null;
    }
    final samples = Uint8List(cols * rows);
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < cols; i++) {
        final u = (i + .5) / cols, v = (j + .5) / rows;
        final (sx, sy) = switch (turns % 4) {
          1 => (v, 1 - u),
          2 => (1 - u, 1 - v),
          3 => (1 - v, u),
          _ => (u, v),
        };
        final x = (sx * w).floor(), row = (sy * h).floor();
        final dx = math.min(w ~/ (cols * 6), math.min(x, w - x - 1)) * stride;
        final dy =
            math.min(h ~/ (rows * 6), math.min(row, h - row - 1)) *
            y.bytesPerRow;
        final k = row * y.bytesPerRow + x * stride;
        samples[j * cols + i] =
            (y.bytes[k] * 2 +
                y.bytes[k - dx - dy] +
                y.bytes[k + dx - dy] +
                y.bytes[k - dx + dy] +
                y.bytes[k + dx + dy]) ~/
            6;
      }
    }
    return DepthView(w, h, turns, samples);
  }

  bool sameGeometry(DepthView other) =>
      width == other.width && height == other.height && turns == other.turns;

  bool hasStableRegion(DepthView? other) {
    if (other == null || identical(this, other) || !sameGeometry(other))
      return false;
    for (var i = 0; i < 3; i++) {
      if (agrees(other, Rect.fromLTWH(i / 3, .15, 1 / 3, .7), true))
        return true;
    }
    return false;
  }

  /// Locate a textured detection in a nearby frame. Compare normalized
  /// patches around the object, require a unique translation and never
  /// extrapolate an occluded or off-screen box.
  Rect? trackBox(DepthView target, Rect box, {DepthView? midway}) {
    final direct = _locate(target, box);
    if (direct != null || midway == null) return direct;
    final middle = _locate(midway, box);
    if (middle == null) return null;
    final end = midway._locate(target, middle);
    if (end == null) return null;
    // Use the intermediate frame to find the search area. The original
    // object's texture must still verify directly against the final image.
    final shift = end.center - box.center;
    final verified = _locate(
      target,
      box,
      dxHint: (shift.dx * cols).round(),
      dyHint: (shift.dy * rows).round(),
    );
    if (verified == null ||
        (verified.center.dx - end.center.dx).abs() > .25 / cols ||
        (verified.center.dy - end.center.dy).abs() > .25 / rows)
      return null;
    return verified;
  }

  Rect? _locate(DepthView target, Rect box, {int dxHint = 0, int dyHint = 0}) {
    if (!sameGeometry(target) || box.isEmpty) return null;
    if (agrees(target, box)) return box;
    final x0 = (box.left * cols).floor().clamp(0, cols - 1);
    final y0 = (box.top * rows).floor().clamp(0, rows - 1);
    final x1 = (box.right * cols).ceil().clamp(x0 + 1, cols);
    final y1 = (box.bottom * rows).ceil().clamp(y0 + 1, rows);
    final n = (x1 - x0) * (y1 - y0);
    if (x1 - x0 < 3 || y1 - y0 < 3 || n < 16) return null;
    double best = -1, runnerUp = -1;
    int bestX = 0, bestY = 0;
    for (var dy = dyHint - 2; dy <= dyHint + 2; dy++) {
      for (var dx = dxHint - 3; dx <= dxHint + 3; dx++) {
        if (x0 + dx < 0 || x1 + dx > cols || y0 + dy < 0 || y1 + dy > rows)
          continue;
        int a = 0, b = 0, aa = 0, bb = 0, ab = 0;
        for (var y = y0; y < y1; y++) {
          for (var x = x0; x < x1; x++) {
            final v = luma[y * cols + x],
                w = target.luma[(y + dy) * cols + x + dx];
            a += v;
            b += w;
            aa += v * v;
            bb += w * w;
            ab += v * w;
          }
        }
        final av = aa * n - a * a, bv = bb * n - b * b;
        if (av < 64 * n * n || bv < 64 * n * n || (a - b).abs() > 32 * n)
          continue;
        final score = (ab * n - a * b) / math.sqrt(av.toDouble() * bv);
        if (score > best) {
          runnerUp = best;
          best = score;
          bestX = dx;
          bestY = dy;
        } else if (score > runnerUp) {
          runnerUp = score;
        }
      }
    }
    if (best < .90 || best - runnerUp < .07) return null;
    return box
        .shift(Offset(bestX / cols, bestY / rows))
        .intersect(const Rect.fromLTWH(0, 0, 1, 1));
  }

  bool agrees(
    DepthView? other, [
    Rect box = const Rect.fromLTWH(0, 0, 1, 1),
    bool allowSmallPan = false,
  ]) {
    if (other == null ||
        other.width != width ||
        other.height != height ||
        other.turns != turns) {
      return false;
    }
    if (identical(this, other)) return true;
    // Use a few boundary landmarks for motion comparison on a small or
    // uniformly coloured object. Depth sampling stays strictly inside the box.
    box = Rect.fromCenter(
      center: box.center,
      width: math.max(box.width * 1.10, 4 / cols),
      height: math.max(box.height * 1.10, 4 / rows),
    );
    final x0 = (cols * box.left - .5).ceil().clamp(0, cols),
        x1 = (cols * box.right - .5).floor().clamp(-1, cols - 1);
    final y0 = (rows * box.top - .5).ceil().clamp(0, rows),
        y1 = (rows * box.bottom - .5).floor().clamp(-1, rows - 1);
    bool fits(int dx, int dy) {
      final left = math.max(x0, -dx), right = math.min(x1, cols - 1 - dx);
      final top = math.max(y0, -dy), bottom = math.min(y1, rows - 1 - dy);
      final count = (right - left + 1) * (bottom - top + 1);
      if (right < left || bottom < top || count < 4) return false;
      int shift = 0;
      if (allowSmallPan) {
        for (var y = top; y <= bottom; y++) {
          for (var x = left; x <= right; x++) {
            shift += luma[y * cols + x] - other.luma[(y + dy) * cols + x + dx];
          }
        }
        // A bounded common-mode exposure change is not object motion.
        shift = (shift / count).round().clamp(-20, 20);
      }
      int sum = 0, changed = 0, lo = 255, hi = 0;
      for (var y = top; y <= bottom; y++) {
        for (var x = left; x <= right; x++) {
          final v = luma[y * cols + x];
          final delta = (v - other.luma[(y + dy) * cols + x + dx] - shift)
              .abs();
          sum += delta;
          if (delta > 24) changed++;
          lo = math.min(lo, v);
          hi = math.max(hi, v);
        }
      }
      return hi - lo >= 10 && sum <= 12 * count && changed <= .12 * count;
    }

    if (fits(0, 0)) return true;
    // Only newly paired results may tolerate a one-cell translation. Held
    // distances require the unshifted scene and box to continue matching.
    if (allowSmallPan && x1 - x0 >= 6 && y1 - y0 >= 6) {
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if ((dx != 0 || dy != 0) && fits(dx, dy)) return true;
        }
      }
    }
    return false;
  }
}

/// Bound how old a paired observation can be, based on measured end-to-end
/// latency. Longer delays also require agreement with a newer camera view.
class DepthTiming {
  double _latencyMs = 300;
  void observe(Duration elapsed) {
    final ms = elapsed.inMicroseconds / 1000;
    if (ms <= 0) return;
    _latencyMs = math.max(ms * .9, .75 * _latencyMs + .25 * ms);
  }

  Duration get maxAge => Duration(
    milliseconds: (1.45 * _latencyMs + 180).round().clamp(420, 1800),
  );
  Duration get retention =>
      Duration(milliseconds: (_latencyMs * 1.5 + 220).round().clamp(450, 1100));
  bool current(Duration age, DepthView? source, DepthView? latest) =>
      !age.isNegative &&
      age <= maxAge &&
      (age.inMilliseconds < 180 ||
          source != null &&
              latest != null &&
              !identical(source, latest) &&
              source.agrees(latest, const Rect.fromLTWH(0, 0, 1, 1), true));
}
