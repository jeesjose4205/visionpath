import 'dart:math' as math;

import 'package:flutter/services.dart';

class ClothingClassifier {
  static const _channel = MethodChannel('visionpath/clothing');
  static const labels = [
    'blazer',
    'blouse',
    'cardigan',
    'dress',
    'hoodie',
    'jacket',
    'jeans',
    'nightgown',
    'outerwear',
    'pajamas',
    'rain jacket',
    'rain trousers',
    'robe',
    'shirt',
    'shorts',
    'skirt',
    'sweater',
    'T-shirt',
    'tank top',
    'tights',
    'top',
    'training top',
    'trousers',
    'tunic',
    'vest',
    'winter jacket',
    'winter trousers',
  ];

  static Future<String?> type(
    Uint8List rgb, {
    bool reportErrors = false,
  }) async {
    try {
      final logits = await _channel.invokeListMethod<double>('type', rgb);
      if (logits == null || logits.length != labels.length) return null;
      final peak = logits.reduce(math.max);
      final confidence =
          1 / logits.fold<double>(0, (sum, v) => sum + math.exp(v - peak));
      return confidence >= .55 ? labels[logits.indexOf(peak)] : null;
    } on PlatformException {
      if (reportErrors) rethrow;
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<({String label, double confidence, Rect box})?> locate(
    Uint8List rgb,
  ) async {
    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'locate',
        rgb,
      );
      if (result == null) return null;
      return (
        label: result['type'] as String,
        confidence: result['score'] as double,
        box: Rect.fromLTRB(
          result['left'],
          result['top'],
          result['right'],
          result['bottom'],
        ),
      );
    } on MissingPluginException {
      return null;
    }
  }

  static const garmentTemperature = 2.5, garmentThreshold = 0.95;
  static const garmentAgreement = 0.8;
  static bool compatibleSubtype(String? group, String? leaf) => switch (group) {
    'shirt or blouse' => leaf == 'shirt' || leaf == 'blouse',
    'top' => leaf == 'T-shirt' || leaf == 'training top',
    'trousers' => leaf == 'jeans',
    _ => false,
  };
  static const garments = [
    'shirt or blouse',
    'top',
    'sweater',
    'cardigan',
    'jacket',
    'vest',
    'trousers',
    'shorts',
    'skirt',
    'coat',
    'dress',
    'unknown',
  ];
  static const families = [0, 0, 0, 0, 2, 0, 1, 1, 1, 2, 3, 4];

  static String? garmentDecision(
    List<double> scene,
    List<double> crop, {
    required double temperature,
    required double threshold,
  }) {
    final winner = _garmentPosterior(scene, crop, temperature);
    return winner != null &&
            winner.label != 'unknown' &&
            winner.score >= threshold
        ? winner.label
        : null;
  }

  static ({String label, double score})? _garmentPosterior(
    List<double> scene,
    List<double> crop,
    double temperature,
  ) {
    if (scene.length != 16 ||
        crop.length != 16 ||
        !scene.every((v) => v.isFinite) ||
        !crop.every((v) => v.isFinite)) {
      return null;
    }
    final logits = List.generate(
      12,
      (i) => (.3 * scene[i] + .7 * crop[i]) / temperature,
    );
    final peak = logits.reduce(math.max), best = logits.indexOf(peak);
    final masses = List.filled(5, 0.0);
    for (var i = 0; i < 12; i++) {
      masses[families[i]] += math.exp(logits[i] - peak);
    }
    final confidence = 1 / masses.reduce((a, b) => a + b);
    return masses[families[best]] == masses.reduce(math.max)
        ? (label: garments[best], score: confidence)
        : null;
  }

  static Future<({String? label, String? corroborate, Rect? region})?>
  specialist(Uint8List rgba, int w, int h) async {
    Future<List<double>?> run(Rect? region) =>
        _channel.invokeListMethod<double>(
          'garment',
          clothingPixels(rgba, w, h, 160, region: region, letterbox: true),
        );
    final List<double>? scene;
    try {
      scene = await run(null);
    } on MissingPluginException {
      return null;
    }
    if (scene == null) return null;
    if (scene.length != 16 || !scene.every((v) => v.isFinite)) {
      return (label: null, corroborate: null, region: null);
    }
    final side = math.max(w, h);
    double coord(double value, int dim) =>
        (value * side - (side - dim) / 2).round().clamp(0, dim) / dim;
    final box = Rect.fromLTRB(
      coord(scene[12], w),
      coord(scene[13], h),
      coord(scene[14], w),
      coord(scene[15], h),
    );
    if (box.width * w < 12 || box.height * h < 12) {
      return (label: null, corroborate: null, region: null);
    }
    final crop = await run(box);
    final winner = crop == null
        ? null
        : _garmentPosterior(scene, crop, garmentTemperature);
    if (winner?.label == 'unknown' && winner!.score >= .80) {
      return (label: null, corroborate: null, region: null);
    }
    final supported = winner != null && winner.label != 'unknown';
    return (
      label: supported && winner.score >= garmentThreshold
          ? winner.label
          : null,
      corroborate:
          supported && garmentAgreement < 1 && winner.score >= garmentAgreement
          ? winner.label
          : null,
      region: box,
    );
  }

  static Future<void> release() async {
    try {
      await _channel.invokeMethod<void>('release');
    } on MissingPluginException {
      return;
    }
  }

  static Future<String?> pattern(Uint8List pixels) async {
    const names = [
      'solid',
      'striped',
      'checked',
      'floral',
      'dotted print',
      'zigzag print',
    ];
    try {
      final scores = await _channel.invokeListMethod<double>('pattern', pixels);
      if (scores == null || scores.length != names.length) return null;
      final peak = scores.reduce(math.max);
      return peak >= .65 ? names[scores.indexOf(peak)] : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}

class ClothingItem {
  const ClothingItem(this.colour, this.type, this.pattern);
  final String colour;
  final String? type;
  final String? pattern;

  String get description {
    const plural = {
      'jeans',
      'pajamas',
      'rain trousers',
      'shorts',
      'tights',
      'trousers',
      'winter trousers',
    };
    final noun = type == null
        ? 'a clothing item'
        : plural.contains(type)
        ? 'a pair of $type'
        : type == 'outerwear'
        ? 'outerwear'
        : 'a $type';
    final surface = switch (pattern) {
      null => '',
      'solid' => ' in a solid colour',
      'dotted print' || 'zigzag print' => ' with a $pattern',
      _ => ' with a $pattern pattern',
    };
    return 'It looks like $noun$surface. The colour appears $colour.';
  }
}

/// Bilinear sample in the upright frame. Whole-item models see the whole view.
Uint8List clothingPixels(
  Uint8List rgba,
  int width,
  int height,
  int side, {
  double fraction = 1,
  Rect? region,
  bool letterbox = false,
}) {
  final result = Uint8List(side * side * 3);
  final w = width * (region?.width ?? fraction),
      h = height * (region?.height ?? fraction);
  final spanW = letterbox ? math.max(w, h) : w;
  final spanH = letterbox ? math.max(w, h) : h;
  final left = region == null ? (width - w) / 2 : width * region.left;
  final top = region == null ? (height - h) / 2 : height * region.top;
  for (var y = 0; y < side; y++) {
    final py = (y + .5) * spanH / side - (spanH - h) / 2;
    final sy = (top + py - .5).clamp(0.0, height - 1.0);
    final y0 = sy.floor(), y1 = math.min(height - 1, y0 + 1);
    for (var x = 0; x < side; x++) {
      final px = (x + .5) * spanW / side - (spanW - w) / 2;
      if (letterbox && (px < 0 || py < 0 || px >= w || py >= h)) {
        final i = (y * side + x) * 3;
        result.fillRange(i, i + 3, 127);
        continue;
      }
      final sx = (left + px - .5).clamp(0.0, width - 1.0);
      final x0 = sx.floor(), x1 = math.min(width - 1, x0 + 1);
      final fx = sx - x0, fy = sy - y0;
      for (var c = 0; c < 3; c++) {
        final top =
            rgba[(y0 * width + x0) * 4 + c] * (1 - fx) +
            rgba[(y0 * width + x1) * 4 + c] * fx;
        final bottom =
            rgba[(y1 * width + x0) * 4 + c] * (1 - fx) +
            rgba[(y1 * width + x1) * 4 + c] * fx;
        result[(y * side + x) * 3 + c] = (top * (1 - fy) + bottom * fy).round();
      }
    }
  }
  return result;
}
