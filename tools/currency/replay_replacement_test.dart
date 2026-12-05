// Run with the observations produced by evaluate_continuous.py --observations.
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/item_appearance.dart';

void main() {
  test('replay relative texture and detection geometry from validation photos', () {
    final data = jsonDecode(
      File(const String.fromEnvironment('OBSERVATIONS')).readAsStringSync(),
    ) as List;
    for (final blanks in [0, 2]) {
      final tracker = ItemReplacement();
      int? previous;
      int opportunities = 0, recognized = 0, duplicates = 0;
      for (final row in data) {
        if (row['confirmed'] != true) {
          tracker.uncertain();
          previous = null;
          continue;
        }
        final box = List<double>.from(row['box']);
        final view = ItemAppearance(
          List<double>.from(row['values']),
          Rect.fromLTRB(box[0], box[1], box[2], box[3]),
        );
        if (previous == row['expected']) {
          opportunities++;
          for (int i = 0; i < blanks; i++) {
            tracker.absent();
          }
          tracker.observe(view);
          if (tracker.observe(view)) recognized++;
        }
        // Each pair has known ground truth; assess the next pair independently.
        tracker.accept(view);
        for (int i = 0; i < 5; i++) {
          if (tracker.observe(view)) duplicates++;
        }
        previous = row['expected'] as int;
      }
      // ignore: avoid_print
      print(
        'Blank frames $blanks: $recognized/$opportunities adjacent same-denomination replacements; $duplicates unchanged reannouncements.',
      );
      expect(duplicates, 0);
      if (blanks == 2) expect(recognized, opportunities);
    }
  });
}
