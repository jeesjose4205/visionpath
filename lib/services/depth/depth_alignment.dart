import 'dart:math' as math;
import 'dart:typed_data';

/// Maps a square prediction back into the original upright frame. Pixels
/// outside the centre crop are unknown (NaN), never extrapolated.
Float32List alignSquareDepth(
  Float32List output,
  int width,
  int height, {
  int resolution = 256,
}) {
  if (width <= 0 || height <= 0 || output.length != resolution * resolution) {
    throw ArgumentError('invalid depth dimensions');
  }
  var min = double.infinity, max = double.negativeInfinity;
  for (final v in output) {
    if (!v.isFinite) throw ArgumentError('nonfinite depth');
    min = math.min(min, v);
    max = math.max(max, v);
  }
  if (max - min < 1e-6) throw ArgumentError('constant depth');
  final side = math.min(width, height);
  final left = (width - side) ~/ 2, top = (height - side) ~/ 2;
  final aligned = Float32List(resolution * resolution)
    ..fillRange(0, resolution * resolution, double.nan);
  for (var y = 0; y < resolution; y++) {
    final py = (y + .5) * height / resolution;
    if (py < top || py >= top + side) continue;
    final sy = ((py - top) * resolution / side).floor().clamp(
      0,
      resolution - 1,
    );
    for (var x = 0; x < resolution; x++) {
      final px = (x + .5) * width / resolution;
      if (px < left || px >= left + side) continue;
      final sx = ((px - left) * resolution / side).floor().clamp(
        0,
        resolution - 1,
      );
      aligned[y * resolution + x] =
          (output[sy * resolution + sx] - min) / (max - min);
    }
  }
  return aligned;
}
