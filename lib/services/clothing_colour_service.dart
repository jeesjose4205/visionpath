import 'dart:math' as math;
import 'dart:typed_data';

class ClothingColourResult {
  const ClothingColourResult(
    this.primary,
    this.secondary,
    this.meanLight,
    this.sharpness,
  );
  final String primary;
  final String? secondary;
  final double meanLight;
  final double sharpness;
  String get description =>
      secondary == null ? primary : '$primary with $secondary details';
}

/// Analyses a user-directed central region, not the whole frame. This is not
/// segmentation; the result is only valid when the garment fills the guide.
ClothingColourResult? analyseClothingRegion(
  Uint8List rgba,
  int width,
  int height,
) {
  if (width < 20 || height < 20 || rgba.length < width * height * 4)
    return null;
  final counts = <String, int>{};
  double light = 0, edge = 0;
  var samples = 0, edges = 0;
  final step = math.max(1, math.min(width, height) ~/ 100);
  for (var y = height * 3 ~/ 10; y < height * 7 ~/ 10; y += step) {
    for (var x = width * 3 ~/ 10; x < width * 7 ~/ 10; x += step) {
      final i = (y * width + x) * 4;
      final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
      final maxC = math.max(r, math.max(g, b));
      final minC = math.min(r, math.min(g, b));
      final v = maxC / 255.0;
      final sat = maxC == 0 ? 0.0 : (maxC - minC) / maxC;
      light += (r * .299 + g * .587 + b * .114) / 255;
      samples++;
      if (x + step < width * 7 ~/ 10) {
        final j = (y * width + x + step) * 4;
        edge +=
            ((r - rgba[j]).abs() +
                (g - rgba[j + 1]).abs() +
                (b - rgba[j + 2]).abs()) /
            (3 * 255);
        edges++;
      }
      // Near-white fabric remains eligible for the dominant colour.
      String name;
      if (v < .13) {
        name = 'black';
      } else if (sat < .16) {
        name = v > .78 ? 'white' : (v < .35 ? 'black' : 'grey');
      } else {
        double h;
        final delta = maxC - minC;
        if (maxC == r) {
          h = ((g - b) / delta) % 6;
        } else if (maxC == g) {
          h = (b - r) / delta + 2;
        } else {
          h = (r - g) / delta + 4;
        }
        h *= 60;
        if (h < 0) h += 360;
        if (h < 15 || h >= 345) {
          name = v < .48 ? 'maroon' : 'red';
        } else if (h < 40) {
          name = v < .48 ? 'brown' : (sat < .4 ? 'beige' : 'orange');
        } else if (h < 70) {
          name = sat < .35 ? 'cream' : 'yellow';
        } else if (h < 165) {
          name = v < .5 ? 'dark green' : 'green';
        } else if (h < 255) {
          name = v < .38
              ? 'navy blue'
              : (v > .75 && sat < .6 ? 'light blue' : 'blue');
        } else if (h < 300) {
          name = 'purple';
        } else {
          name = 'pink';
        }
      }
      counts[name] = (counts[name] ?? 0) + 1;
    }
  }
  if (samples == 0 || counts.isEmpty) return null;
  final sorted = counts.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final total = counts.values.fold<int>(0, (a, b) => a + b);
  return ClothingColourResult(
    sorted.first.key,
    sorted.length > 1 && sorted[1].value / total >= .2 ? sorted[1].key : null,
    light / samples,
    edges == 0 ? 0 : edge / edges,
  );
}

bool isClothingCommand(String text) {
  final s = text.trim().toLowerCase();
  return s == 'clothing' ||
      s.contains('clothing assistant') ||
      s.contains('open clothing') ||
      s.contains('identify my clothes') ||
      s.contains('what type of clothing') ||
      s == 'what color is this' ||
      s == 'what colour is this';
}

String clothingMatchSuggestion(String first, String second) {
  const neutrals = {
    'black',
    'white',
    'grey',
    'beige',
    'cream',
    'navy blue',
    'brown',
  };
  final a = first.split(' with ').first;
  final b = second.split(' with ').first;
  if (a == b)
    return '$a and $b can make a coordinated outfit. This is a subjective suggestion.';
  if (neutrals.contains(a) || neutrals.contains(b))
    return '$a and $b often work well together. This is a subjective suggestion.';
  return '$a and $b create a colourful combination. Whether they match is a personal preference.';
}
