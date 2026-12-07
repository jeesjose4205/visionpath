import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ultralytics_yolo/ultralytics_yolo.dart';
import 'package:camera/camera.dart';

import '../models/detected_object.dart';
import '../models/rgb_frame.dart';

/// ObjectDetectionService wraps the ultralytics_yolo plugin for YOLO26n inference.
/// It manages model loading, inference on CameraImage frames, and result processing.
class ObjectDetectionService with ChangeNotifier {
  YOLO? _yolo;
  bool _isInitializing = false;
  bool _isModelLoaded = false;
  String? _errorMessage;
  List<DetectedObject> _currentObjects = [];
  double _confidenceThreshold = 0.40;
  Size? _detectionInputSize;
  RgbFrame? _lastRgbFrame;

  ObjectDetectionService();

  /// Confidence threshold for accepting detections (0.0-1.0).
  double get confidenceThreshold => _confidenceThreshold;

  /// Update the confidence threshold. Valid range 0.0-1.0.
  set confidenceThreshold(double value) {
    _confidenceThreshold = value.clamp(0.0, 1.0);
  }

  /// Check if model is loaded
  bool get isModelLoaded => _isModelLoaded;

  /// Check if model is initializing
  bool get isInitializing => _isInitializing;

  /// Get any error message
  String? get errorMessage => _errorMessage;

  /// Get current detected objects (with position info)
  List<DetectedObject> get currentResults => _currentObjects;

  /// Size of the frame the [currentResults] bounding boxes are normalized to.
  ///
  /// This is the CameraImage after the sensor rotation is applied (the same
  /// orientation the camera preview is shown in). Null until the first frame
  /// has been processed.
  Size? get detectionInputSize => _detectionInputSize;

  /// The upright, sensor-rotated RGB frame of the MOST RECENT processed
  /// camera image — exactly what [currentResults] bounding boxes are
  /// normalized against. Set synchronously when the frame is converted, so it
  /// is available to depth analysis the moment inference returns.
  RgbFrame? get lastRgbFrame => _lastRgbFrame;

  /// Load the YOLO26n model
  Future<bool> initialize() async {
    if (_isModelLoaded) return true;

    if (_isInitializing) {
      // Wait for initialization to complete
      while (_isInitializing) {
        await Future.delayed(const Duration(milliseconds: 100));
      }
      return _isModelLoaded;
    }

    _isInitializing = true;

    try {
      // Load official YOLO26n model
      final modelId = YOLO.defaultOfficialModel() ?? 'yolo26n';
      print('YOLO_MODEL_ID: $modelId');
      _yolo = YOLO(modelPath: modelId);
      await _yolo!.loadModel();

      _isModelLoaded = true;
      _errorMessage = null;
      _isInitializing = false;
      print('YOLO_MODEL_INITIALIZED');
      notifyListeners();
      return true;
    } on Exception catch (e) {
      _isModelLoaded = false;
      _errorMessage = 'Failed to load model: $e';
      _isInitializing = false;
      print('YOLO_MODEL_INIT_FAILED: $e');
      notifyListeners();
      return false;
    }
  }

  /// Run inference on image bytes
  Future<List<DetectedObject>> detect(
    Uint8List imageBytes, {
    bool publish = true,
    Size? sourceSize,
  }) async {
    if (!_isModelLoaded || _yolo == null) {
      return [];
    }

    try {
      final results = await _yolo!.predict(
        imageBytes,
        confidenceThreshold: _confidenceThreshold,
      );

      final objects = <DetectedObject>[];
      final detections = results['detections'];
      if (detections is List) {
        for (final d in detections.whereType<Map>()) {
          objects.add(
            DetectedObject(
              className: d['className'] as String? ?? 'unknown',
              confidence: (d['confidence'] as num?)?.toDouble() ?? 0,
              boundingBox: inputBox(d, sourceSize),
            ),
          );
        }
      }
      if (publish) setResults(objects);
      return objects;
    } catch (e, stack) {
      print('YOLO_INFERENCE_ERROR: $e');
      print('YOLO_INFERENCE_STACK: $stack');
      return [];
    }
  }

  /// The plugin already undoes model letterboxing. Both box representations
  /// refer to its input bitmap, never the scaled screen preview.
  static Rect inputBox(Map detection, Size? source) {
    Rect? read(Object? box, double w, double h) {
      if (box is! Map) return null;
      final coords = [box['left'], box['top'], box['right'], box['bottom']];
      if (!coords.every((v) => v is num && v.isFinite)) return null;
      final rect = Rect.fromLTRB(
        coords[0] / w,
        coords[1] / h,
        coords[2] / w,
        coords[3] / h,
      ).intersect(const Rect.fromLTWH(0, 0, 1, 1));
      return rect.isEmpty ? null : rect;
    }

    return read(detection['normalizedBox'], 1, 1) ??
        (source == null || source.isEmpty
            ? null
            : read(detection['boundingBox'], source.width, source.height)) ??
        Rect.zero;
  }

  /// Run inference on CameraImage
  Future<List<DetectedObject>> detectCameraImage(
    CameraImage image, {
    int inputRotationQuarterTurns = 0,
    void Function(RgbFrame)? onRgbReady,
    bool publish = true,
  }) async {
    _lastRgbFrame = null;
    final bytes = await _convertCameraImageToBytes(
      image,
      inputRotationQuarterTurns: inputRotationQuarterTurns,
      onRgbReady: onRgbReady,
    );
    if (bytes == null) {
      print('INFERENCE_CONVERSION_FAILED');
      return [];
    }

    final results = await detect(
      bytes,
      publish: publish,
      sourceSize: _detectionInputSize,
    );
    return results;
  }

  /// Convert CameraImage to decodable model input bytes.
  ///
  /// The ultralytics_yolo native side decodes the bytes with
  /// BitmapFactory.decodeByteArray, which only accepts encoded images
  /// (JPEG/PNG/WebP/BMP). Raw RGB is not decodable and caused predict() to
  /// fail silently. The frame is therefore encoded as PNG before inference.
  Future<Uint8List?> _convertCameraImageToBytes(
    CameraImage image, {
    int inputRotationQuarterTurns = 0,
    void Function(RgbFrame)? onRgbReady,
  }) async {
    if (image.format.group != ImageFormatGroup.yuv420) {
      print('YUV_FORMAT_UNEXPECTED: ${image.format.group}');
      return null;
    }

    final (frame, rgba) = onRgbReady == null
        ? _prepareYuv((image, inputRotationQuarterTurns))
        : await compute(_prepareYuv, (image, inputRotationQuarterTurns));
    final rgbWidth = frame.width, rgbHeight = frame.height;
    _detectionInputSize = Size(rgbWidth.toDouble(), rgbHeight.toDouble());
    onRgbReady?.call(frame);

    final Completer<ui.Image> completer = Completer<ui.Image>();
    try {
      ui.decodeImageFromPixels(
        rgba,
        rgbWidth,
        rgbHeight,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
    } catch (e) {
      print('YOLO_ENCODE_DECODE_FAILED: $e');
      return null;
    }

    final ui.Image uiImage = await completer.future;
    final ByteData? pngData = await uiImage.toByteData(
      format: ui.ImageByteFormat.png,
    );
    uiImage.dispose();

    if (pngData == null) {
      print('YOLO_ENCODE_FAILED: null png data');
      return null;
    }
    // Hand the already-rotated RGB buffer (no second conversion, no copy) to
    // the depth pipeline so depth cells share the EXACT coordinate space of
    // the YOLO boxes.
    _lastRgbFrame = frame;

    return pngData.buffer.asUint8List();
  }

  /// Clear current results
  void clearResults() {
    _currentObjects.clear();
    notifyListeners();
  }

  /// Replace the current results with a derived (enriched) list — e.g. the
  /// detections that came out of position/depth/path analysis. Keeps the
  /// overlay in sync with the final objects that the pipeline actually used.
  void setResults(List<DetectedObject> results) {
    _currentObjects = List<DetectedObject>.of(results);
    notifyListeners();
  }

  /// Stop inference (clears current results)
  void stop() {
    _lastRgbFrame = null;
    clearResults();
  }

  /// Dispose resources
  @override
  void dispose() {
    _currentObjects.clear();
    _yolo = null;
    _isModelLoaded = false;
    _errorMessage = null;
    super.dispose();
  }
}

/// Both models consume this upright image. Navigation performs the conversion
/// outside the UI isolate and starts depth before PNG encoding for YOLO.
(RgbFrame, Uint8List) _prepareYuv((CameraImage, int) args) {
  final image = args.$1;
  final yPlane = image.planes[0];
  final uPlane = image.planes[1];
  final vPlane = image.planes[2];

  // Convert YUV to RGB
  final width = image.width;
  final height = image.height;
  final turns = args.$2 % 4;
  final rgbWidth = turns.isOdd ? height : width;
  final rgbHeight = turns.isOdd ? width : height;
  final rgb = Uint8List(width * height * 3);
  final uStride = uPlane.bytesPerPixel ?? 1;
  final vStride = vPlane.bytesPerPixel ?? 1;
  final yStride = yPlane.bytesPerPixel ?? 1;
  final step = [1, height, -1, -height][turns] * 3;
  for (int y = 0; y < height; y++) {
    var dest =
        switch (turns) {
          0 => y * width,
          1 => height - 1 - y,
          2 => (height - y) * width - 1,
          _ => (width - 1) * height + y,
        } *
        3;
    for (int x = 0; x < width; x++, dest += step) {
      final int yValue = yPlane.bytes[y * yPlane.bytesPerRow + x * yStride];
      final int uvX = x ~/ 2;
      final int uvY = y ~/ 2;

      final int uValue =
          uPlane.bytes[uvY * uPlane.bytesPerRow + uvX * uStride] - 128;
      final int vValue =
          vPlane.bytes[uvY * vPlane.bytesPerRow + uvX * vStride] - 128;

      final int r = (yValue + 1.370705 * vValue).toInt().clamp(0, 255);
      final int g = (yValue - 0.337633 * uValue - 0.698001 * vValue)
          .toInt()
          .clamp(0, 255);
      final int b = (yValue + 1.732446 * uValue).toInt().clamp(0, 255);

      rgb[dest] = r;
      rgb[dest + 1] = g;
      rgb[dest + 2] = b;
    }
  }

  // Pad RGB -> RGBA so the frame can be handed to the engine as a pixels
  // buffer, then encode PNG for the native BitmapFactory decoder.
  final Uint8List rgba = Uint8List(rgbWidth * rgbHeight * 4);
  for (int i = 0, j = 0; i < rgb.length; i += 3, j += 4) {
    rgba[j] = rgb[i];
    rgba[j + 1] = rgb[i + 1];
    rgba[j + 2] = rgb[i + 2];
    rgba[j + 3] = 255;
  }

  return (RgbFrame(rgb: rgb, width: rgbWidth, height: rgbHeight), rgba);
}
