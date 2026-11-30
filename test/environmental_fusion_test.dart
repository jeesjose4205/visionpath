import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/models/depth_map.dart';
import 'package:visionpath/models/detected_object.dart';
import 'package:visionpath/services/environment/environmental_fusion.dart';
import 'package:visionpath/services/environment/scene_memory.dart';
import 'package:visionpath/services/environment/scene_worker.dart';
import 'package:visionpath/services/environment/environmental_language.dart';
import 'package:visionpath/services/segmentation/segmentation_analysis.dart';

void main() {
  final now = DateTime.utc(2026);
  FrameStamp stamp(int frame, {int session = 1, int rotation = 0}) =>
      FrameStamp(
        session: session,
        frame: frame,
        capturedAt: now.add(Duration(milliseconds: frame * 100)),
        rotation: rotation,
        width: 512,
        height: 512,
      );
  final object = DetectedObject(
    className: 'chair',
    confidence: .9,
    boundingBox: const Rect.fromLTRB(.25, .2, .65, .7),
  );
  final mask = Uint8List.fromList(List.filled(512 * 512, 4));
  for (var y = 102; y < 358; y++) {
    for (var x = 128; x < 333; x++) {
      mask[y * 512 + x] = 20;
    }
  }
  final depth = DepthMap(cols: 16, rows: 16, cells: List.filled(256, .6));
  final summary = analyzeSegmentation(mask);
  EnvironmentalState? fuse(
    EnvironmentalFusion engine,
    FrameStamp a,
    FrameStamp b,
    DateTime time,
  ) => engine.fuse(
    detections: ModelResult(a, a.capturedAt, [object]),
    depth: ModelResult(a, a.capturedAt, depth),
    segmentation: ModelResult(b, b.capturedAt, mask),
    summary: summary,
    now: time,
  );
  test('rejects different frames and stale observations', () {
    final e = EnvironmentalFusion();
    expect(
      fuse(e, stamp(1), stamp(2), now.add(const Duration(seconds: 1))),
      isNull,
    );
    expect(
      fuse(e, stamp(1), stamp(1), now.add(const Duration(seconds: 3))),
      isNull,
    );
  });

  test('environmental questions reject missing and stale state', () {
    expect(
      answerEnvironmentalCommand('Describe my surroundings', null, now),
      "I can't clearly describe the surroundings right now.",
    );
    expect(
      answerEnvironmentalCommand('Can you see a doorway?', null, now),
      "I can't reliably confirm a doorway from what I can see.",
    );
    final e = EnvironmentalFusion();
    final a = stamp(1);
    final state = fuse(e, a, a, now.add(const Duration(milliseconds: 300)))!;
    expect(
      answerEnvironmentalCommand(
        'Describe my surroundings',
        state,
        now.add(const Duration(seconds: 6)),
      ),
      "I can't clearly describe the surroundings right now.",
    );
  });
  test('tracks objects, fuses actual samples and only emits once after confirmation', () {
    final e = EnvironmentalFusion();
    final a = stamp(1), b = stamp(2);
    final s1 = fuse(e, a, a, now.add(const Duration(milliseconds: 300)))!;
    expect(s1.objects.single.depth, isNotNull);
    expect(e.nextEvent(s1, now.add(const Duration(milliseconds: 300))), isNull);
    final s2 = fuse(e, b, b, now.add(const Duration(milliseconds: 400)))!;
    expect(s2.objects.single.id, s1.objects.single.id);
    final event = e.nextEvent(s2, now.add(const Duration(milliseconds: 400)))!;
    expect(event.sentence, contains('visible surface'));
    e.markAnnounced(event);
    expect(e.nextEvent(s2, now.add(const Duration(milliseconds: 400))), isNull);
  });
  test('camera session change drops tracking memory', () {
    final e = EnvironmentalFusion();
    final a = stamp(1), b = stamp(2, session: 2);
    final s1 = fuse(e, a, a, now.add(const Duration(milliseconds: 300)))!;
    final s2 = fuse(e, b, b, now.add(const Duration(milliseconds: 400)))!;
    expect(s1.objects.single.id, isNot(s2.objects.single.id));
    expect(s2.objects.single.observations, 1);
  });
  test('scene labels require repeated timely high confidence predictions', () {
    final m = SceneMemory();
    final labels = ['corridor'];
    expect(m.update(const ScenePrediction(0, .8), labels, now, now), isNull);
    final later = now.add(const Duration(seconds: 1));
    expect(
      m.update(const ScenePrediction(0, .8), labels, later, later)?.label,
      'corridor',
    );
    expect(m.freshAt(later.add(const Duration(seconds: 5))), isNull);
    final newer = later.add(const Duration(seconds: 1));
    expect(
      m.update(const ScenePrediction(0, .3), labels, newer, newer),
      isNull,
    );
    expect(m.confirmed, isNull);
    m.reset();
    expect(
      m.update(const ScenePrediction(0, .3), labels, later, later),
      isNull,
    );
  });
}
