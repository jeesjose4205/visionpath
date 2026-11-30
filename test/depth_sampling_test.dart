import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/models/depth_map.dart';
import 'package:visionpath/services/depth/depth_sampling.dart';

void main() {
  test('samples the object interior and rejects invalid values', () {
    final cells = List<double>.filled(100, .2);
    for (var y = 2; y < 8; y++) {
      for (var x = 2; x < 8; x++) {
        cells[y * 10 + x] = .8;
      }
    }
    cells[44] = double.nan;
    cells[45] = 2;
    final map = DepthMap(cols: 10, rows: 10, cells: cells);
    expect(
      sampleObjectDepth(map, const Rect.fromLTRB(.2, .2, .8, .8)),
      closeTo(.8, 1e-6),
    );
  });
  test('unknown or insufficient observations never produce depth', () {
    final map = DepthMap(
      cols: 10,
      rows: 10,
      cells: List.filled(100, double.nan),
    );
    expect(sampleObjectDepth(map, const Rect.fromLTRB(0, 0, 1, 1)), isNull);
    expect(sampleObjectDepth(map, Rect.zero), isNull);
  });
}
