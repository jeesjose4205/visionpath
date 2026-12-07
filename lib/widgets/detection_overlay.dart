import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/detected_object.dart';

/// DetectionOverlay draws bounding boxes and labels on the camera preview.
class DetectionOverlay extends StatelessWidget {
  /// The camera preview size
  final Size previewSize;

  /// Size of the upright-frame the normalized [DetectedObject] boxes are
  /// relative to, in DISPLAY space (matches what the preview shows; see
  /// [camera_preview_fit.dart]'s displayPreviewSize). When null, falls back to
  /// the rotated [previewSize].
  final Size? inputSize;

  /// Detected objects to draw
  final List<DetectedObject> results;

  /// Show the confidence percentage on the label (default true).
  final bool showConfidence;

  /// Append the horizontal position (LEFT / CENTER / RIGHT) to the label.
  final bool showPosition;

  /// Create a DetectionOverlay
  const DetectionOverlay({
    required this.previewSize,
    this.inputSize,
    required this.results,
    this.showConfidence = true,
    this.showPosition = false,
  });

  @override
  Widget build(BuildContext context) {
    if (results.isEmpty) {
      return const SizedBox.shrink();
    }

    return CustomPaint(
      painter: _DetectionPainter(
        previewSize: previewSize,
        inputSize: inputSize,
        results: results,
        showConfidence: showConfidence,
        showPosition: showPosition,
      ),
    );
  }
}

/// Painter that draws detection bounding boxes and labels.
class _DetectionPainter extends CustomPainter {
  final Size previewSize;
  final Size? inputSize;
  final List<DetectedObject> results;
  final bool showConfidence;
  final bool showPosition;

  _DetectionPainter({
    required this.previewSize,
    this.inputSize,
    required this.results,
    this.showConfidence = true,
    this.showPosition = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (results.isEmpty) return;

    final paint = Paint()
      ..color = const Color(0xFF1769E0)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.0;

    final style = const TextStyle(
      fontFamily: 'Roboto',
      fontSize: 14,
      fontWeight: FontWeight.w600,
      color: Colors.white,
    );

    // Normalized boxes are relative to the upright detection frame, whose
    // display size is [sourceSize] (see camera_preview_fit.dart). The overlay
    // canvas covers the same area as the preview widget, which fills that area
    // with a uniform cover fit: both axes scaled by the same factor and the
    // overflow cropped symmetrically. Applying the same scale + offset here
    // keeps every box glued to the visible video geometry.
    final Size sourceSize =
        inputSize ?? Size(previewSize.height, previewSize.width);

    final double scale = math.max(
      size.width / sourceSize.width,
      size.height / sourceSize.height,
    );
    final double fittedWidth = sourceSize.width * scale;
    final double fittedHeight = sourceSize.height * scale;
    final double offsetX = (size.width - fittedWidth) / 2;
    final double offsetY = (size.height - fittedHeight) / 2;

    for (final result in results) {
      final box = result.boundingBox;

      final left = offsetX + box.left * fittedWidth;
      final top = offsetY + box.top * fittedHeight;
      final right = offsetX + box.right * fittedWidth;
      final bottom = offsetY + box.bottom * fittedHeight;

      // Draw bounding box
      canvas.drawRect(
        Rect.fromLTWH(left, top, right - left, bottom - top),
        paint,
      );

      // Draw label below bounding box (not above)
      final String posLabel = showPosition && result.position != null
          ? '   ${result.position!.label}'
          : '';
      final String confLabel = showConfidence
          ? ' ${(_formatConfidence(result.confidence))}'
          : '';
      final String label = '${result.displayName}$posLabel$confLabel';

      final textPainter = TextPainter(
        text: TextSpan(text: label, style: style),
        textAlign: TextAlign.left,
        textDirection: TextDirection.ltr,
      );

      textPainter.layout();

      // Optional second line with this object's OWN calibrated distance.
      // Only rendered when the depth pipeline attached a metric value — it is
      // never invented here. Low-confidence reads carry an "≈" prefix.
      TextPainter? distancePainter;
      final String? distanceText =
          result.distanceLabel ??
          (result.distanceUnavailable ? 'Distance unavailable' : null);
      if (distanceText != null) {
        distancePainter = TextPainter(
          text: TextSpan(
            text: distanceText,
            style: const TextStyle(
              fontFamily: 'Roboto',
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: Color(0xFFFFD166),
            ),
          ),
          textAlign: TextAlign.left,
          textDirection: TextDirection.ltr,
        )..layout();
      }

      final double distanceHeight = distancePainter?.height ?? 0;
      final double labelWidth =
          math.max(textPainter.width, distancePainter?.width ?? 0) + 12;
      final double labelHeight =
          (textPainter.height + (distanceHeight > 0 ? distanceHeight + 4 : 0)) +
          8;

      // Draw label background BELOW the bounding box
      canvas.drawRect(
        Rect.fromLTWH(left, bottom + 2, labelWidth, labelHeight),
        Paint()..color = const Color(0xFF1769E0),
      );

      // Draw label text
      textPainter.paint(canvas, Offset(left + 6, bottom + 6));

      // Draw distance line under the label
      if (distancePainter != null) {
        distancePainter.paint(
          canvas,
          Offset(left + 6, bottom + 6 + textPainter.height + 2),
        );
      }
    }
  }

  /// Format confidence as percentage
  String _formatConfidence(double confidence) {
    return '${(confidence * 100).toInt()}%';
  }

  @override
  bool shouldRepaint(_DetectionPainter oldDelegate) {
    return oldDelegate.results != results || oldDelegate.inputSize != inputSize;
  }
}
