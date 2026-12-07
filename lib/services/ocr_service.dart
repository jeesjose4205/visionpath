import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../models/ocr_result.dart';
import '../utils/portrait_rgba.dart' as portrait_rgba;

/// OcrService wraps the ML Kit text recognizer and converts camera frames and
/// captured photos into usable [OcrResult]s.
///
/// Orientation pipeline (matches CameraService docs):
/// - Guidance frames arrive as a CameraImage in sensor coordinates (landscape
///   on Android rear cameras). The frame is rotated clockwise by
///   [quarterTurns] to produce an upright portrait RGBA buffer, which is given
///   to ML Kit as an InputImage.fromBitmap. Recognized boxes are therefore
///   already in upright-portrait pixel space and are normalized to 0..1.
/// - Captures are decoded through Flutter's image decoder (which honours EXIF)
///   to a portrait raw-RGBA buffer with a known width/height, so the
///   coordinate space is again portrait and unambiguous.
///
/// IMPORTANT: Logging never includes recognized document contents; only
/// lengths and block counts are logged.
class OcrService {
  TextRecognizer? _recognizer;
  bool _isActive = false;
  bool _closed = false;

  /// The script the current recognizer was built with.
  ///
  /// Tracked so a language change can rebuild the recognizer instead of
  /// silently continuing with the previous script, which would make the
  /// setting look connected while doing nothing.
  TextRecognitionScript? _recognizerScript;

  /// Guards the per-analysis guidance log so it prints at most ~once a
  /// second instead of once per recognized frame.
  int _lastGuidanceLogAt = 0;

  bool get isActive => _isActive;

  /// The script currently in use, or Latin before the first recognition.
  TextRecognitionScript get script =>
      _recognizerScript ?? TextRecognitionScript.latin;

  /// Switch the recognition script.
  ///
  /// Returns true when the script actually changed. A no-op change does not
  /// tear the recognizer down, so re-selecting the same language is free.
  /// The next recognition rebuilds the recognizer with [script].
  Future<bool> setScript(TextRecognitionScript script) async {
    if (_recognizerScript == script) return false;
    _recognizerScript = script;
    await close();
    return true;
  }

  /// The scripts this app actually supports.
  ///
  /// Latin is the only one the Settings screen offers, because it is the only
  /// one the app has verified end to end. The map exists so adding another
  /// script later is a data change rather than a code change — and so the
  /// stored setting can be validated against reality instead of being trusted.
  static const Map<String, TextRecognitionScript> supportedScripts =
      <String, TextRecognitionScript>{'latin': TextRecognitionScript.latin};

  /// Maps a persisted `ocrLanguage` value onto a real ML Kit script.
  ///
  /// An unknown or unsupported stored value falls back to Latin rather than
  /// failing, so a corrupted preference can never make OCR unusable.
  static TextRecognitionScript scriptForSetting(String value) {
    return supportedScripts[value] ?? TextRecognitionScript.latin;
  }

  Future<TextRecognizer> _ensureRecognizer() async {
    final TextRecognitionScript script =
        _recognizerScript ?? TextRecognitionScript.latin;
    // A closed recognizer must be rebuilt even if one is still referenced, and
    // a script change invalidates the existing recognizer.
    if (_recognizer != null && !_closed && _recognizerScript == script) {
      return _recognizer!;
    }
    print('OCR_INIT_START script=${script.name}');
    _recognizer = TextRecognizer(script: script);
    _recognizerScript = script;
    _closed = false;
    _isActive = true;
    print('OCR_INIT_DONE');
    return _recognizer!;
  }

  /// Convert a YUV CameraImage frame into an upright portrait RGBA buffer.
  /// Delegates to the shared [convertFrameToPortraitRgba] utility so every
  /// consumer of the live stream uses identical pixel math.
  ({Uint8List rgba, int width, int height})? convertFrameToPortraitRgba(
    CameraImage image,
    int quarterTurns, {
    int? maxDimension,
  }) {
    return portrait_rgba.convertFrameToPortraitRgba(
      image,
      quarterTurns,
      maxDimension: maxDimension,
    );
  }

  /// OCR needs luminance only. Write in display-row order even for a rotated
  /// sensor so portrait analysis avoids strided writes and chroma conversion.
  ({Uint8List rgba, int width, int height})? guidanceFrame(
    CameraImage frame,
    int turns,
  ) {
    if (frame.format.group != ImageFormatGroup.yuv420 || frame.planes.isEmpty) {
      return convertFrameToPortraitRgba(frame, turns, maxDimension: 960);
    }
    final plane = frame.planes.first;
    final scale = math.min(1.0, 960 / math.max(frame.width, frame.height));
    final sw = math.max(1, (frame.width * scale).round());
    final sh = math.max(1, (frame.height * scale).round());
    final w = turns.isOdd ? sh : sw, h = turns.isOdd ? sw : sh;
    final pixelStride = plane.bytesPerPixel ?? 1;
    if ((frame.height - 1) * plane.bytesPerRow +
            (frame.width - 1) * pixelStride >=
        plane.bytes.length)
      return null;
    final xs = List.generate(sw, (i) => (i * frame.width ~/ sw) * pixelStride);
    final ys = List.generate(
      sh,
      (i) => (i * frame.height ~/ sh) * plane.bytesPerRow,
    );
    final columns = switch (turns) {
      1 => ys.reversed.toList(),
      2 => xs.reversed.toList(),
      3 => ys,
      _ => xs,
    };
    final rows = switch (turns) {
      1 => xs,
      2 => ys.reversed.toList(),
      3 => xs.reversed.toList(),
      _ => ys,
    };
    final pixels = Uint8List(w * h * 4);
    final packed = pixels.buffer.asUint32List();
    for (var y = 0; y < h; y++) {
      final base = rows[y];
      for (var x = 0; x < w; x++) {
        final light = plane.bytes[base + columns[x]];
        packed[y * w + x] = 0xff000000 | light * 0x010101;
      }
    }
    return (rgba: pixels, width: w, height: h);
  }

  /// Sample local luminance and edge strength in the upright OCR region.
  static ({bool dark, bool blurred}) frameQuality(
    Uint8List rgba,
    int w,
    int h,
    Rect region,
  ) {
    int light(int x, int y) {
      final i = (y * w + x) * 4;
      return (77 * rgba[i] + 150 * rgba[i + 1] + 29 * rgba[i + 2]) >> 8;
    }

    if (w < 3 || h < 3) return (dark: false, blurred: true);
    final left = (region.left * w).floor().clamp(0, w - 2),
        right = (region.right * w).ceil().clamp(left + 1, w - 1);
    final top = (region.top * h).floor().clamp(0, h - 2),
        bottom = (region.bottom * h).ceil().clamp(top + 1, h - 1);
    var sum = 0, count = 0, edges = 0;
    for (var y = top; y < bottom; y += 1 + (bottom - top) ~/ 96) {
      for (var x = left; x < right; x += 1 + (right - left) ~/ 96) {
        final v = light(x, y);
        sum += v;
        count++;
        if ((v - light(x + 1, y)).abs() + (v - light(x, y + 1)).abs() > 12)
          edges++;
      }
    }
    return (
      dark: sum / count < 23 && edges / count < .03,
      blurred: edges / count < .005,
    );
  }

  /// Run text recognition on an upright portrait RGBA buffer and return the
  /// normalized result, or null if recognition failed.
  Future<OcrResult?> recognizeRgba(
    Uint8List rgba,
    int width,
    int height,
  ) async {
    final TextRecognizer recognizer;
    try {
      recognizer = await _ensureRecognizer();
      final input = InputImage.fromBitmap(
        bitmap: rgba,
        width: width,
        height: height,
      );
      printRateLimited('GUIDANCE_OCR_START ${width}x$height');
      final result = await recognizer.processImage(input);
      final region = _contentRegion(result, width, height);
      final blocks = _blocksFromRecognized(result, width, height, region);
      printRateLimited('GUIDANCE_OCR_BLOCKS: ${blocks.length}');
      printRateLimited(
        'GUIDANCE_OCR_TEXT_LENGTH: ${result.text.trim().length}',
      );
      return OcrResult(
        text: _clean(
          region == null ? result.text : blocks.map((b) => b.text).join('\n\n'),
        ),
        blocks: blocks,
        imageWidth: width,
        imageHeight: height,
      );
    } catch (e) {
      print('GUIDANCE_OCR_ERROR: $e');
      return null;
    }
  }

  /// Emit [message] to the console at most ~once per second.
  ///
  /// OCR runs repeatedly while the guidance loop scans live frames; logging
  /// every pass flooded the terminal at camera frame rate.
  void printRateLimited(String message) {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    if (nowMs - _lastGuidanceLogAt < 1000) return;
    _lastGuidanceLogAt = nowMs;
    print(message);
  }

  /// Decode an image file to an upright portrait RGBA buffer (EXIF honoured).
  Future<({Uint8List rgba, int width, int height})?> decodeFileToPortraitRgba(
    String path,
  ) async {
    try {
      final bytes = await File(path).readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      final ui.Image image = frame.image;
      final ByteData? data = await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final w = image.width;
      final h = image.height;
      image.dispose();
      if (data == null) return null;
      return (rgba: data.buffer.asUint8List(), width: w, height: h);
    } catch (e) {
      print('CAPTURE_OCR_DECODE_FAILED: $e');
      return null;
    }
  }

  /// Recognize text in a captured image file.
  Future<OcrResult> recognizePath(String path) async {
    try {
      final recognizer = await _ensureRecognizer();
      final decoded = await decodeFileToPortraitRgba(path);
      if (decoded == null) {
        print('CAPTURE_OCR_DECODE_NULL');
        return const OcrResult.empty();
      }
      print('CAPTURE_OCR_START ${decoded.width}x${decoded.height}');
      final input = InputImage.fromBitmap(
        bitmap: decoded.rgba,
        width: decoded.width,
        height: decoded.height,
      );
      var result = await recognizer.processImage(input);
      try {
        final enhanced = await compute(_enhanceContrast, decoded.rgba);
        if (enhanced != null) {
          final retry = await recognizer.processImage(
            InputImage.fromBitmap(
              bitmap: enhanced,
              width: decoded.width,
              height: decoded.height,
            ),
          );
          if (_extendsReading(result.text, retry.text)) result = retry;
        }
      } on PlatformException {
        // The original full-resolution reading is still usable.
      }
      final region = _contentRegion(result, decoded.width, decoded.height);
      final blocks = _blocksFromRecognized(
        result,
        decoded.width,
        decoded.height,
        region,
      );
      if (blocks.isNotEmpty &&
          blocks.every((block) {
            final quality = frameQuality(
              decoded.rgba,
              decoded.width,
              decoded.height,
              block.region,
            );
            return quality.dark || quality.blurred;
          }))
        return const OcrResult.empty();
      var rectifications = 0;
      final paragraphs = <String>[];
      for (final block in result.blocks) {
        final lines = <String>[];
        for (final line in block.lines) {
          if (region != null && !region.contains(line.boundingBox.center))
            continue;
          var words = line.text;
          final q = line.cornerPoints;
          // Rectify slanted line quadrilaterals individually on the original
          // pixels. Neighbouring paragraphs remain in ML Kit's reading order.
          if (rectifications < 6 &&
              q.length == 4 &&
              (q[1].x - q[0].x).abs() > 30 &&
              ((q[1].y - q[0].y).abs() > .08 * (q[1].x - q[0].x).abs() ||
                  ((q[3].y - q[0].y) - (q[2].y - q[1].y)).abs() >
                      .2 * line.boundingBox.height)) {
            rectifications++;
            try {
              final patch = await compute(_rectifyLine, (
                decoded.rgba,
                decoded.width,
                decoded.height,
                q,
              ));
              if (patch != null) {
                final retry = await recognizer.processImage(
                  InputImage.fromBitmap(
                    bitmap: patch.$1,
                    width: patch.$2,
                    height: patch.$3,
                  ),
                );
                if (retry.blocks.length == 1 &&
                    retry.blocks.first.lines.length == 1 &&
                    _extendsReading(words, retry.text))
                  words = retry.text;
              }
            } on PlatformException {
              // Retain the original line when an optional refinement fails.
            }
          }
          lines.add(words);
        }
        if (lines.isNotEmpty) paragraphs.add(lines.join('\n'));
      }
      var text = _clean(paragraphs.join('\n\n'));
      if (region != null) {
        final x = region.left.floor(), y = region.top.floor();
        final w = region.right.ceil() - x, h = region.bottom.ceil() - y;
        final pixels = Uint8List(w * h * 4);
        for (var row = 0; row < h; row++) {
          pixels.setRange(
            row * w * 4,
            (row + 1) * w * 4,
            decoded.rgba,
            ((y + row) * decoded.width + x) * 4,
          );
        }
        try {
          final cropped = await recognizer.processImage(
            InputImage.fromBitmap(bitmap: pixels, width: w, height: h),
          );
          final candidate = _clean(
            cropped.blocks.map((b) => b.text).join('\n\n'),
          );
          if (_extendsReading(text, candidate)) text = candidate;
        } on PlatformException {
          // Retain the already recognized lines within the same bounds.
        }
      }
      print('CAPTURE_OCR_BLOCKS: ${blocks.length}');
      print('CAPTURE_OCR_TEXT_LENGTH: ${text.length}');
      return OcrResult(
        text: text,
        blocks: blocks,
        imageWidth: decoded.width,
        imageHeight: decoded.height,
      );
    } catch (e) {
      print('CAPTURE_OCR_ERROR: $e');
      return const OcrResult.empty();
    }
  }

  Rect? _contentRegion(RecognizedText result, int width, int height) =>
      documentRegion([
        for (final block in result.blocks)
          for (final line in block.lines) (line.boundingBox, line.text),
      ], Size(width.toDouble(), height.toDouble()));

  /// Look for an isolated viewer strip beside a substantial, aligned body.
  /// Without independent spatial and interface evidence, keep the whole view.
  static Rect? documentRegion(List<(Rect, String)> lines, Size frame) {
    final sorted =
        lines.where((l) => !l.$1.isEmpty && l.$2.trim().isNotEmpty).toList()
          ..sort((a, b) => a.$1.top.compareTo(b.$1.top));
    if (sorted.length < 4) return null;
    final heights = sorted.map((l) => l.$1.height).toList()..sort();
    final em = heights[heights.length ~/ 2];
    final groups = <List<(Rect, String)>>[];
    var bottom = -double.infinity;
    for (final line in sorted) {
      if (line.$1.top - bottom > math.max(em * 1.15, frame.height * .012)) {
        groups.add([]);
      }
      groups.last.add(line);
      bottom = math.max(bottom, line.$1.bottom);
    }
    if (groups.length < 2) return null;
    final controls = RegExp(r'^(?:\d+\s*/\s*\d+|\d+(?:\.\d+)?\s*%|[+-])$');
    final path = RegExp(
      r'(?:file:///|[A-Za-z]:[\/]|https?://|\.pdf\b)',
      caseSensitive: false,
    );
    bool viewerStrip(List<(Rect, String)> band, bool above) {
      final bounds = band
          .map((l) => l.$1)
          .reduce((a, b) => a.expandToInclude(b));
      if ((above
              ? bounds.bottom > frame.height * .40
              : bounds.top < frame.height * .70) ||
          bounds.height > frame.height * .23)
        return false;
      if (band.length > 48) return false;
      final markers = band
          .where((l) => controls.hasMatch(l.$2.trim()) || path.hasMatch(l.$2))
          .length;
      final scattered = band.any(
        (a) => band.any(
          (b) =>
              (a.$1.center.dy - b.$1.center.dy).abs() < em &&
              b.$1.left - a.$1.right > math.max(em * 2, frame.width * .055),
        ),
      );
      return markers >= 2 ||
          (markers >= 1 && scattered) ||
          (scattered &&
              band.length >= 4 &&
              bounds.width > frame.width * .6 &&
              band.every((l) => l.$2.trim().length <= 18));
    }

    int first = 0, last = groups.length - 1;
    // A tab title or file path may sit in a separate row above the controls.
    for (var i = 0; i < last; i++) {
      if (viewerStrip(groups[i], true)) {
        first = i + 1;
        continue;
      }
      if (groups[i].any((l) => l.$2.length > 40 && !path.hasMatch(l.$2)) ||
          groups[i].map((l) => l.$1.top).reduce(math.min) > frame.height * .28)
        break;
    }
    while (last > first && viewerStrip(groups[last], false)) {
      last--;
    }
    if (first == 0 && last == groups.length - 1) return null;
    final body = groups.sublist(first, last + 1).expand((v) => v).toList();
    final prose = body.where((l) => l.$2.trim().length >= 22).take(40).toList();
    if (!prose.any(
      (a) => prose.any(
        (b) =>
            b.$1.top > a.$1.center.dy &&
            (a.$1.left - b.$1.left).abs() <
                math.max(2 * em, frame.width * .075),
      ),
    ))
      return null;
    final box = body.map((l) => l.$1).reduce((a, b) => a.expandToInclude(b));
    if (box.width < frame.width * .22) return null;
    return box.inflate(em * .55).intersect(Offset.zero & frame);
  }

  List<OcrTextBlock> _blocksFromRecognized(
    RecognizedText result,
    int width,
    int height,
    Rect? content,
  ) {
    final blocks = <OcrTextBlock>[];
    for (final block in result.blocks) {
      var bounds = block.boundingBox;
      var text = block.text;
      if (content != null) {
        final lines = block.lines
            .where((l) => content.contains(l.boundingBox.center))
            .toList();
        if (lines.isEmpty) continue;
        bounds = lines
            .map((l) => l.boundingBox)
            .reduce((a, b) => a.expandToInclude(b));
        text = lines.map((l) => l.text).join('\n');
      }
      if (bounds.isEmpty) continue;
      blocks.add(
        OcrTextBlock(
          region: Rect.fromLTRB(
            (bounds.left / width).clamp(0, 1).toDouble(),
            (bounds.top / height).clamp(0, 1).toDouble(),
            (bounds.right / width).clamp(0, 1).toDouble(),
            (bounds.bottom / height).clamp(0, 1).toDouble(),
          ),
          text: text,
        ),
      );
    }
    // Reading order: top to bottom, then left to right.
    blocks.sort((a, b) {
      final byY = a.region.top.compareTo(b.region.top);
      return byY != 0 ? byY : a.region.left.compareTo(b.region.left);
    });
    return blocks;
  }

  /// Light text cleaning: trims lines, collapses runs of whitespace, keeps
  /// punctuation and paragraph breaks. No aggressive autocorrection.
  String _clean(String raw) {
    if (raw.trim().isEmpty) return '';
    final kept = <String>[];
    for (final line in raw.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) {
        // Preserve a paragraph break only when one already exists.
        if (kept.isNotEmpty && kept.last.isNotEmpty) kept.add('');
        continue;
      }
      kept.add(trimmed.replaceAll(RegExp(r'\s{2,}'), ' '));
    }
    while (kept.isNotEmpty && kept.last.isEmpty) {
      kept.removeLast();
    }
    return kept.join('\n');
  }

  /// Release the recognizer. Safe to call multiple times.
  Future<void> close() async {
    _isActive = false;
    final r = _recognizer;
    _recognizer = null;
    _closed = true;
    if (r == null) return;
    try {
      await r.close();
    } catch (_) {}
  }
}

// Keep every original token in order, including punctuation and digits.
// A second OCR pass can recover omitted words but cannot rewrite a price.
bool _extendsReading(String original, String candidate) {
  final before = original
      .split(RegExp(r'\s+'))
      .where((s) => s.isNotEmpty)
      .toList();
  final after = candidate.split(RegExp(r'\s+')).where((s) => s.isNotEmpty);
  if (after.length <= before.length) return false;
  var i = 0;
  for (final token in after) {
    if (i < before.length && token == before[i]) i++;
  }
  return i == before.length;
}

Uint8List? _enhanceContrast(Uint8List rgba) {
  final bins = List.filled(256, 0);
  int luma(int i) => (77 * rgba[i] + 150 * rgba[i + 1] + 29 * rgba[i + 2]) >> 8;
  var samples = 0;
  for (var i = 0; i < rgba.length; i += 4 * 83) {
    bins[luma(i)]++;
    samples++;
  }
  int percentile(double fraction) {
    var n = 0;
    for (var i = 0; i < 256; i++) {
      n += bins[i];
      if (n >= samples * fraction) return i;
    }
    return 255;
  }

  final lo = percentile(.01), hi = percentile(.99);
  if (hi - lo > 125 || hi - lo < 8) return null;
  final gain = math.min(2.2, 220 / (hi - lo));
  final out = Uint8List(rgba.length);
  for (var i = 0; i < out.length; i += 4) {
    var value = luma(i);
    // Suppress isolated impulse noise only when both neighbours agree.
    if (i >= 4 && i + 7 < rgba.length) {
      final a = luma(i - 4), b = luma(i + 4);
      if ((a - b).abs() < 8 && (value - a).abs() > 100) value = (a + b) ~/ 2;
    }
    final v = ((value - lo) * gain + 16).round().clamp(0, 255);
    out[i] = out[i + 1] = out[i + 2] = v;
    out[i + 3] = 255;
  }
  return out;
}

(Uint8List, int, int)? _rectifyLine(
  (Uint8List, int, int, List<math.Point<int>>) input,
) {
  final (rgba, w, h, q) = input;
  final width = math.max(q[0].distanceTo(q[1]), q[3].distanceTo(q[2])).ceil();
  final height = math.max(q[0].distanceTo(q[3]), q[1].distanceTo(q[2])).ceil();
  if (width < 8 || height < 4 || width * height > w * h) return null;
  final pad = math.max(3, (height * .12).ceil()),
      sw = width + 2 * pad,
      sh = height + 2 * pad;
  final out = Uint8List(sw * sh * 4)..fillRange(0, sw * sh * 4, 255);
  for (var y = 0; y < sh; y++) {
    final v = (y - pad + .5) / height;
    for (var x = 0; x < sw; x++) {
      final u = (x - pad + .5) / width;
      final sx =
          (1 - v) * ((1 - u) * q[0].x + u * q[1].x) +
          v * ((1 - u) * q[3].x + u * q[2].x);
      final sy =
          (1 - v) * ((1 - u) * q[0].y + u * q[1].y) +
          v * ((1 - u) * q[3].y + u * q[2].y);
      final ix = sx.floor(), iy = sy.floor();
      if (ix < 0 || iy < 0 || ix + 1 >= w || iy + 1 >= h) continue;
      final at = (iy * w + ix) * 4, fx = sx - ix, fy = sy - iy;
      for (var k = 0; k < 3; k++) {
        out[(y * sw + x) * 4 + k] =
            ((1 - fy) * ((1 - fx) * rgba[at + k] + fx * rgba[at + 4 + k]) +
                    fy *
                        ((1 - fx) * rgba[at + 4 * w + k] +
                            fx * rgba[at + 4 * w + 4 + k]))
                .round()
                .clamp(0, 255);
      }
    }
  }
  return (out, sw, sh);
}
