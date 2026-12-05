import 'dart:typed_data';

import 'package:camera/camera.dart';

/// Converts a YUV420 [CameraImage] into an upright portrait RGBA buffer using
/// identical pixel math across every consumer (object detection, OCR, face
/// detection).
///
/// Orientation: frames arrive in sensor coordinates (landscape on Android
/// rear cameras) and are rotated clockwise by [quarterTurns] so the result is
/// an upright portrait buffer with a known width/height. Normalized coordinates
/// derived from [width]/[height] are therefore always portrait and unambiguous.
({Uint8List rgba, int width, int height})? convertFrameToPortraitRgba(
  CameraImage image,
  int quarterTurns, {
  int? maxDimension,
}) {
  if (image.format.group != ImageFormatGroup.yuv420) {
    print('FRAME_YUV_FORMAT_UNEXPECTED: ${image.format.group}');
    return null;
  }
  if (image.planes.length < 3) {
    print('FRAME_YUV_PLANES_UNEXPECTED: ${image.planes.length}');
    return null;
  }

  final yPlane = image.planes[0];
  final uPlane = image.planes[1];
  final vPlane = image.planes[2];
  final width = image.width;
  final height = image.height;
  if (yPlane.bytes.isEmpty || uPlane.bytes.isEmpty || vPlane.bytes.isEmpty) {
    print('FRAME_YUV_PLANES_EMPTY');
    return null;
  }

  final yStride = yPlane.bytesPerPixel ?? 1;
  final uStride = uPlane.bytesPerPixel ?? 1;
  final vStride = vPlane.bytesPerPixel ?? 1;

  final longest = width > height ? width : height;
  final scale = maxDimension == null || longest <= maxDimension
      ? 1.0
      : maxDimension / longest;
  final sampledW = (width * scale).round().clamp(1, width);
  final sampledH = (height * scale).round().clamp(1, height);
  final rotation = quarterTurns % 4;
  final w = rotation.isOdd ? sampledH : sampledW;
  final h = rotation.isOdd ? sampledW : sampledH;
  final rgba = Uint8List(w * h * 4);
  for (var iy = 0; iy < sampledH; iy++) {
    final y = iy * height ~/ sampledH;
    final yRow = y * yPlane.bytesPerRow;
    final uRow = (y ~/ 2) * uPlane.bytesPerRow;
    final vRow = (y ~/ 2) * vPlane.bytesPerRow;
    for (var ix = 0; ix < sampledW; ix++) {
      final x = ix * width ~/ sampledW;
      final yIndex = (yRow + x * yStride).clamp(0, yPlane.bytes.length - 1);
      final uIndex = (uRow + (x ~/ 2) * uStride).clamp(
        0,
        uPlane.bytes.length - 1,
      );
      final vIndex = (vRow + (x ~/ 2) * vStride).clamp(
        0,
        vPlane.bytes.length - 1,
      );
      final yv = yPlane.bytes[yIndex];
      final u = uPlane.bytes[uIndex] - 128;
      final v = vPlane.bytes[vIndex] - 128;

      final pixel = switch (rotation) {
        1 => ix * w + sampledH - 1 - iy,
        2 => (sampledH - 1 - iy) * w + sampledW - 1 - ix,
        3 => (sampledW - 1 - ix) * w + iy,
        _ => iy * w + ix,
      };
      final out = pixel * 4;
      rgba[out] = (yv + 1.370705 * v).round().clamp(0, 255);
      rgba[out + 1] = (yv - 0.337633 * u - 0.698001 * v).round().clamp(0, 255);
      rgba[out + 2] = (yv + 1.732446 * u).round().clamp(0, 255);
      rgba[out + 3] = 255;
    }
  }
  return (rgba: rgba, width: w, height: h);
}
