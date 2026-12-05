import 'dart:typed_data';
import 'dart:ui';

/// Box-relative samples retain coarse texture and chroma while reducing
/// sensitivity to uniform illumination changes. No camera frame is retained.
class ItemAppearance {
  ItemAppearance(this.values, this.box);
  final List<double> values;
  final Rect box;
  factory ItemAppearance.sample(
    Uint8List pixels,
    int width,
    int height,
    Rect box,
  ) {
    final values = <double>[];
    double sum = 0;
    for (var y = 0; y < 6; y++) {
      for (var x = 0; x < 6; x++) {
        final col = ((box.left + box.width * (.1 + .8 * (x + .5) / 6)) * width)
            .floor()
            .clamp(0, width - 1);
        final row = ((box.top + box.height * (.1 + .8 * (y + .5) / 6)) * height)
            .floor()
            .clamp(0, height - 1);
        final offset = 4 * (row * width + col);
        final r = pixels[offset],
            g = pixels[offset + 1],
            b = pixels[offset + 2];
        final light = (r + 2 * g + b) / 4;
        sum += light;
        values.addAll([light, (r - g) * .7, (b - g) * .7]);
      }
    }
    for (var i = 0; i < values.length; i += 3) {
      values[i] -= sum / 36;
    }
    return ItemAppearance(values, box);
  }
  double difference(ItemAppearance other) {
    double sum = 0;
    for (var i = 0; i < values.length; i++) {
      sum += (values[i] - other.values[i]).abs();
    }
    return sum / values.length;
  }
}

/// An absent frame alone never repeatedly rearms a held item. Strong appearance
/// change needs two consistent views; a short blank followed by two confirmed
/// views can also indicate removal and re-presentation.
class ItemReplacement {
  ItemAppearance? _reference, _candidate;
  int _absent = 0;
  bool changed = false;
  bool get ambiguous => _candidate != null;
  void absent() {
    _absent++;
    _candidate = null;
    changed = false;
  }

  void uncertain() {
    _candidate = null;
    _absent = 0;
    changed = false;
  }

  void accept(ItemAppearance sample) {
    _reference = sample;
    uncertain();
  }

  void reset() {
    _reference = null;
    uncertain();
  }

  bool observe(ItemAppearance sample) {
    final reference = _reference;
    if (reference == null) return false;
    final delta = reference.difference(sample);
    final moved =
        (reference.box.center - sample.box.center).distance > .12 ||
        (reference.box.width - sample.box.width).abs() > .18;
    final novel =
        _absent >= 2 || delta > 32 || (delta > 17 && (moved || _absent > 0));
    if (!novel) {
      uncertain();
      return false;
    }
    if (_candidate != null &&
        _candidate!.difference(sample) < 12 &&
        (_candidate!.box.center - sample.box.center).distance < .10) {
      accept(sample);
      changed = true;
      return true;
    }
    _candidate = sample;
    return false;
  }
}
