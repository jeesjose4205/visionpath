import 'dart:typed_data';

enum SurfaceObservation { unknown, visible, partiallyObstructed, obstructed }

class SegmentationRegion {
  const SegmentationRegion({
    required this.surfaceFraction,
    required this.obstacleFraction,
    required this.observation,
  });
  final double surfaceFraction;
  final double obstacleFraction;

  /// Visual evidence only: never a determination that an area is safe to walk.
  final SurfaceObservation observation;
}

class SegmentationSummary {
  const SegmentationSummary({
    required this.regions,
    required this.wallFraction,
    required this.floorFraction,
    required this.doorFraction,
    required this.possiblePassage,
    this.outdoorFraction = 0,
  });
  final List<SegmentationRegion> regions;
  final double wallFraction, floorFraction, doorFraction, outdoorFraction;

  /// Tentative image pattern, not a confirmed corridor or safe route.
  final bool possiblePassage;
}

/// Entry point for background processing of the fixed-size model output.
SegmentationSummary analyzeSegmentationFrame(Uint8List mask) =>
    analyzeSegmentation(mask);

/// Class IDs are the original one-based ADE20K IDs 1..31; 0 is not a
/// trustworthy environmental class. Stairs are not a supported class.
SegmentationSummary analyzeSegmentation(
  Uint8List mask, {
  int width = 512,
  int height = 512,
}) {
  if (width <= 0 || height <= 0 || mask.length != width * height)
    throw ArgumentError('invalid segmentation mask');
  const surface = {4, 7, 10, 12, 14, 29, 30};
  const obstacle = {8, 11, 13, 16, 20, 21, 24, 31};
  const outdoor = {
    3,
    7,
    10,
    12,
    14,
    17,
    27,
    30,
  }; // ADE sky, road, grass, pavement, earth, mountain, sea, field.
  var outside = 0;
  var wall = 0, floor = 0, door = 0;
  for (final id in mask) {
    if (outdoor.contains(id)) outside++;
    if (id == 1) wall++;
    if (id == 4) floor++;
    if (id == 15) door++;
  }
  final regions = <SegmentationRegion>[];
  var leftWall = 0, rightWall = 0, centerFloor = 0, middleCount = 0;
  for (var y = height ~/ 5; y < height * 3 ~/ 5; y++) {
    for (var x = 0; x < width ~/ 3; x++) {
      middleCount++;
      if (mask[y * width + x] == 1) leftWall++;
      if (mask[y * width + (width - 1 - x)] == 1) rightWall++;
      if (mask[y * width + (width ~/ 3 + x)] == 4) centerFloor++;
    }
  }
  for (var region = 0; region < 3; region++) {
    var s = 0, o = 0, total = 0;
    for (var y = height ~/ 2; y < height; y++) {
      for (var x = region * width ~/ 3; x < (region + 1) * width ~/ 3; x++) {
        final id = mask[y * width + x];
        total++;
        if (surface.contains(id)) s++;
        if (obstacle.contains(id)) o++;
      }
    }
    final sf = total == 0 ? 0.0 : s / total, of = total == 0 ? 0.0 : o / total;
    final state = of >= .35
        ? SurfaceObservation.obstructed
        : of >= .12
        ? SurfaceObservation.partiallyObstructed
        : sf >= .25
        ? SurfaceObservation.visible
        : SurfaceObservation.unknown;
    regions.add(
      SegmentationRegion(
        surfaceFraction: sf,
        obstacleFraction: of,
        observation: state,
      ),
    );
  }
  return SegmentationSummary(
    regions: regions,
    wallFraction: wall / mask.length,
    floorFraction: floor / mask.length,
    doorFraction: door / mask.length,
    outdoorFraction: outside / mask.length,
    possiblePassage:
        middleCount > 0 &&
        leftWall / middleCount >= .35 &&
        rightWall / middleCount >= .35 &&
        centerFloor / middleCount >= .08 &&
        regions[1].surfaceFraction >= .3,
  );
}
