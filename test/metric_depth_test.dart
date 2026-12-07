import 'dart:typed_data';
import 'dart:ui';

import 'package:camera/camera.dart';
// Construct the same federated YUV planes the camera plugin delivers on Android.
// ignore: depend_on_referenced_packages
import 'package:camera_platform_interface/camera_platform_interface.dart';
import 'package:visionpath/services/object_detection_service.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/models/app_settings.dart';
import 'package:visionpath/models/depth_scene.dart';
import 'package:visionpath/models/detected_object.dart';
import 'package:visionpath/models/navigation_decision.dart';
import 'package:visionpath/services/depth/metric_depth.dart';
import 'package:visionpath/services/depth/depth_view.dart';
import 'package:visionpath/services/depth/depth_diagnostics.dart';
import 'package:visionpath/services/navigation_service.dart';
import 'package:visionpath/services/path_analysis_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'navigation YUV stream respects chroma stride and all sensor rotations',
    () async {
      final cameraImage = CameraImage.fromPlatformInterface(
        CameraImageData(
          format: const CameraImageFormat(ImageFormatGroup.yuv420, raw: 35),
          width: 4,
          height: 2,
          planes: [
            CameraImagePlane(
              bytes: Uint8List.fromList([
                60,
                70,
                80,
                90,
                0,
                100,
                110,
                120,
                130,
                0,
              ]),
              bytesPerRow: 5,
              bytesPerPixel: 1,
            ),
            CameraImagePlane(
              bytes: Uint8List.fromList([128, 0, 158]),
              bytesPerRow: 4,
              bytesPerPixel: 2,
            ),
            CameraImagePlane(
              bytes: Uint8List.fromList([128, 0, 128]),
              bytesPerRow: 4,
              bytesPerPixel: 2,
            ),
          ],
        ),
      );
      final detector = ObjectDetectionService();
      var paired = 0;
      for (var turns = 0; turns < 4; turns++) {
        await detector.detectCameraImage(
          cameraImage,
          inputRotationQuarterTurns: turns,
          publish: false,
          onRgbReady: (frame) {
            paired++;
            expect(detector.lastRgbFrame, isNull);
          },
        );
        final frame = detector.lastRgbFrame!;
        expect((frame.width, frame.height), turns.isOdd ? (2, 4) : (4, 2));
        // Source pixel (3,0) has Y=90 and U=158. Padding is never sampled.
        final xy = [(3, 0), (1, 3), (0, 1), (0, 0)][turns];
        final index = 3 * (xy.$2 * frame.width + xy.$1);
        expect(frame.rgb.sublist(index, index + 3), [90, 79, 141]);
      }
      expect(paired, 4);
      detector.dispose();
    },
  );

  const box = Rect.fromLTRB(.08, .20, .52, .85);
  final chair = DetectedObject(
    className: 'chair',
    confidence: .9,
    boundingBox: box,
  );
  final at = DateTime.utc(2026);
  MetricDepthMap map(int w, int h, double Function(double, double) depth) =>
      MetricDepthMap.validated(
        w,
        h,
        Float32List.fromList(
          List.generate(
            w * h,
            (i) => depth((i % w + .5) / w, (i ~/ w + .5) / h),
          ),
        ),
      )!;
  MetricDepthMap chairMap(int w, int h, double depth) =>
      map(w, h, (x, y) => box.contains(Offset(x, y)) ? depth : 4.0);
  DepthScene analyze(
    MetricSceneTracker tracker,
    MetricDepthMap m,
    DateTime time, {
    bool metric = true,
    List<DetectedObject>? objects,
  }) => tracker.analyze(
    m,
    objects ?? [chair],
    time,
    metric: metric,
    sensitivity: ObstacleSensitivity.medium,
    cameraHeight: 1.5,
    pitchDegrees: 20,
  );

  test('reverses model padding and samples the original input box in either orientation', () {
    for (final size in [(640, 359), (359, 640)]) {
      final layout = DepthInputLayout(size.$1, size.$2);
      final tensor = Uint8List(224 * 224)..fillRange(0, 224 * 224, 255);
      final box = ObjectDetectionService.inputBox({
        'boundingBox': {
          'left': -10,
          'top': size.$2 * .23,
          'right': size.$1 * .27,
          'bottom': size.$2 * .79,
        },
      }, Size(size.$1.toDouble(), size.$2.toDouble()));
      for (var y = 0; y < layout.rows; y++) {
        for (var x = 0; x < layout.cols; x++) {
          final inside = box.contains(
            Offset((x + .5) / layout.cols, (y + .5) / layout.rows),
          );
          tensor[layout.index(x, y)] = inside ? 20 : 62;
        }
      }
      final decoded = layout.decode(tensor, .05, 2);
      final m = MetricDepthMap.validated(layout.cols, layout.rows, decoded)!;
      expect(m.sample(box)!.depth, closeTo(.9, .001));
      expect(
        m.sample(const Rect.fromLTRB(.7, .2, .9, .6))!.depth,
        closeTo(3, .001),
      );
      expect(m.maximum, closeTo(3, .001));
    }
  });
  test('stationary slow paired results and retained estimates expire on movement, age or loss', () {
    final pixels = Uint8List.fromList(
      List.generate(
        DepthView.cols * DepthView.rows,
        (i) => 25 + ((i * 47 + i * i * 13) % 171),
      ),
    );
    final old = DepthView(640, 480, 1, pixels);
    final current = DepthView(640, 480, 1, Uint8List.fromList(pixels));
    final moved = DepthView(
      640,
      480,
      1,
      Uint8List.fromList(pixels.map((v) => 230 - v).toList()),
    );
    final timing = DepthTiming()..observe(const Duration(milliseconds: 940));
    expect(
      timing.current(const Duration(milliseconds: 940), old, current),
      isTrue,
    );
    expect(
      timing.current(const Duration(milliseconds: 940), old, moved),
      isFalse,
    );
    final panned = DepthView(
      640,
      480,
      1,
      Uint8List.fromList(
        List.generate(
          pixels.length,
          (i) => pixels[i % DepthView.cols == 0 ? i : i - 1],
        ),
      ),
    );
    expect(
      timing.current(const Duration(milliseconds: 940), old, panned),
      isTrue,
    );
    expect(timing.current(const Duration(seconds: 3), old, current), isFalse);
    final tracker = MetricSceneTracker();
    final first = tracker
        .analyze(
          chairMap(80, 80, 1),
          [chair],
          at,
          metric: true,
          sensitivity: ObstacleSensitivity.medium,
          cameraHeight: 1.5,
          pitchDegrees: 20,
          view: old,
          liveView: current,
        )
        .enrichedObjects
        .first;
    expect(first.distanceSource, DistanceSource.fastDepth);
    DetectedObject next(int ms, DepthView v) => tracker
        .between(
          [chair],
          at.add(Duration(milliseconds: ms)),
          true,
          retention: timing.retention,
          view: v,
        )
        .single;
    final held = next(600, current);
    expect(held.distanceSource, DistanceSource.retained);
    expect(held.depthTrackId, first.depthTrackId);
    expect(held.depthObservedAt, first.depthObservedAt);
    expect(held.distanceMeters, first.distanceMeters);
    expect(next(700, moved).distanceMeters, isNull);
    expect(next(800, current).distanceMeters, isNull);
  });
  test('small partial object recovers its own three consistent pixels without sampling the wall', () {
    const b = Rect.fromLTRB(-.03, .2, .022, .23);
    final m = map(100, 100, (x, y) => b.contains(Offset(x, y)) ? 1 : 5);
    final s = m.sample(b)!;
    expect(s.depth, 1);
    expect(m.sample(const Rect.fromLTWH(.5, .5, .2, .2)), isNull);
    expect(s.support, lessThan(1));
    expect(m.sample(const Rect.fromLTWH(.10, .15, .001, .002)), isNull);
    final local = map(80, 80, (x, y) => x < .20 ? 1 + y : double.nan);
    expect(
      local.sample(const Rect.fromLTRB(.02, .2, .18, .52))!.depth,
      closeTo(1.36, .15),
    );
  });
  test('rejects constant, sparse, nonfinite and saturated predictions', () {
    for (final value in [double.nan, double.infinity, 0.0, 2.0, 18.0]) {
      expect(
        MetricDepthMap.validated(
          20,
          20,
          Float32List(400)..fillRange(0, 400, value),
        ),
        isNull,
      );
    }
    final m = map(60, 40, (x, y) => x < .30 ? double.nan : 1 + x);
    expect(m.sample(const Rect.fromLTRB(0, .20, .27, .80)), isNull);
    expect(m.sample(const Rect.fromLTWH(.7, .5, .001, .001)), isNull);
  });
  test('slow stationary pairs and short gaps have separately counted fresh and retained coverage', () {
    final t = MetricSceneTracker(),
        stats = DepthDiagnostics(),
        timing = DepthTiming();
    final pixels = Uint8List.fromList(
      List.generate(DepthView.cols * DepthView.rows, (i) => i.isOdd ? 80 : 130),
    );
    DepthView view() => DepthView(640, 480, 0, pixels);
    final m = chairMap(80, 80, 1.3);
    final objects = [
      chair,
      DetectedObject(
        className: 'bag',
        confidence: .8,
        boundingBox: const Rect.fromLTRB(.76, .18, 1.03, .63),
      ),
      DetectedObject(
        className: 'bottle',
        confidence: .8,
        boundingBox: const Rect.fromLTWH(.74, .76, .002, .003),
      ),
    ];
    for (var i = 0; i < 4; i++) {
      // A slow YOLO result formerly exhausted the 850 ms deadline before
      // already-paired depth could run. Alternating frames exercise retention.
      final fresh = i.isEven;
      final age = Duration(milliseconds: fresh ? 900 : 90);
      final source = Duration(
        milliseconds: (i ~/ 2) * 1900 + (fresh ? 0 : 920),
      );
      timing.observe(age);
      expect(timing.current(age, view(), view()), isTrue);
      final timestamp = DateTime.fromMicrosecondsSinceEpoch(
        source.inMicroseconds,
        isUtc: true,
      );
      final enriched = fresh
          ? t
                .analyze(
                  m,
                  objects,
                  timestamp,
                  metric: true,
                  sensitivity: ObstacleSensitivity.medium,
                  cameraHeight: 1.5,
                  pitchDegrees: 20,
                  view: view(),
                  liveView: view(),
                )
                .enrichedObjects
          : t.between(
              objects,
              timestamp.add(age),
              true,
              view: view(),
              retention: timing.retention,
            );
      stats.frame(
        now: source + age,
        sourceId: i,
        cameraFrames: i + 1,
        stamp: source,
        age: age,
        detector: age,
        attempted: fresh,
        invoke: Duration.zero,
        produced: fresh ? m : null,
        status: fresh ? 'mapReady' : 'betweenMaps',
        workerStatus: 'ready',
        metricEnabled: true,
        objects: enriched,
        cols: 80,
        rows: 80,
      );
    }
    expect((stats.eligibleValid, stats.eligible), (8, 8));
    expect((stats.fresh, stats.held, stats.overall), (4, 4, 12));
  });
  test(
    'parallel surfaces spanning adjacent output codes keep metric depths',
    () {
      final values = Float32List.fromList(
        List.generate(400, (i) => (i % 20 < 10 ? 24 : 25) * .071699813),
      );
      final m = MetricDepthMap.validated(20, 20, values)!;
      expect(m.validFraction, 1);
      expect(
        m.sample(const Rect.fromLTRB(.55, .1, 1, .9))!.depth,
        closeTo(25 * .071699813, .001),
      );
    },
  );

  test(
    'moving background and auto exposure do not invalidate a stable object',
    () {
      final a = Uint8List.fromList(
        List.generate(768, (i) => 40 + (i * 73) % 140),
      );
      final b = Uint8List.fromList(
        List.generate(768, (i) => i % 32 < 12 ? a[i] + 17 : 230 - a[i]),
      );
      final source = DepthView(720, 480, 1, a),
          live = DepthView(720, 480, 1, b);
      expect(source.agrees(live), isFalse);
      expect(source.hasStableRegion(live), isTrue);
      expect(
        source.agrees(live, const Rect.fromLTRB(0, .1, .3, .8), true),
        isTrue,
      );
      expect(
        source.agrees(live, const Rect.fromLTRB(.6, .1, .95, .8), true),
        isFalse,
      );
      expect(source.hasStableRegion(DepthView(720, 480, 0, b)), isFalse);
    },
  );

  test('camera displacement moves the sampling box only for a unique texture match', () {
    final a = Uint8List.fromList(
      List.generate(768, (i) => (i * 47 + i * i * 13) % 251),
    );
    const box = Rect.fromLTRB(.22, .2, .62, .7);
    final b = Uint8List.fromList(
      List.generate(768, (i) => i % 32 >= 2 ? a[i - 2] : 0),
    );
    final old = DepthView(720, 480, 1, a), updated = DepthView(720, 480, 1, b);
    expect(old.trackBox(updated, box), box.shift(const Offset(2 / 32, 0)));
    final later = DepthView(
      720,
      480,
      1,
      Uint8List.fromList(List.generate(768, (i) => i % 32 >= 4 ? a[i - 4] : 0)),
    );
    expect(old.trackBox(later, box), isNull);
    expect(
      old.trackBox(later, box, midway: updated),
      box.shift(const Offset(4 / 32, 0)),
    );
    expect(old.trackBox(DepthView(720, 480, 1, Uint8List(768)), box), isNull);
    final target = DetectedObject(
      className: 'chair',
      confidence: .9,
      boundingBox: box,
    );
    final noTargetDepth = map(
      80,
      80,
      (x, y) => x < .75 ? double.nan : 1 + 3 * y,
    );
    final result = MetricSceneTracker()
        .analyze(
          noTargetDepth,
          [target],
          at,
          metric: true,
          sensitivity: ObstacleSensitivity.medium,
          cameraHeight: 1.5,
          pitchDegrees: 20,
          detectionView: old,
          view: updated,
        )
        .enrichedObjects
        .first;
    expect(result.hasDistance, isFalse);
    expect(result.boundingBox, target.boundingBox);
  });

  test('an exact exposure can describe the detection without implying current proximity', () {
    final measured = chairMap(
      80,
      80,
      1.25,
    ).atDetection(chair, const Duration(seconds: 1), null)!;
    expect(measured.distanceMeters, 1.25);
    expect(measured.distanceLabel, contains('at detection'));
    expect(measured.depthObservedAt, const Duration(seconds: 1));
    expect(measured.proximity, isNull);
    expect(measured.depthTrackId, isNull);
    final nav = NavigationService();
    nav.decide(PathAnalysisService().analyze([measured]), [measured]);
    expect(nav.lastSpokenMessage, contains('when detected'));
    expect(nav.lastDecision, NavigationDecision.forward);
  });

  test('a YOLO box alone cannot establish clearance on the other side', () {
    final nav = NavigationService();
    nav.decide(PathAnalysisService().analyze([chair]), [chair]);
    expect(nav.lastReason, contains('clearance unknown'));
    expect(nav.lastDecision, NavigationDecision.forward);
  });

  test('isolated spikes on a flat map cannot release the plateau or a false target', () {
    final v = Float32List(10000)..fillRange(0, 10000, 4);
    for (var i = 0; i < 10000; i += 83) {
      v[i] = .5;
    }
    expect(MetricDepthMap.validated(100, 100, v), isNull);
  });

  test(
    'aligned object interior excludes distant background in both aspect ratios',
    () {
      for (final dims in [(120, 64), (64, 120)]) {
        final m = chairMap(dims.$1, dims.$2, .5);
        expect(m.sample(box)!.depth, .5);
        expect(m.sample(const Rect.fromLTRB(.7, .2, .95, .9))!.depth, 4);
      }
    },
  );
  test('each track follows approach and retreat, expires and respects metric switch', () {
    final t = MetricSceneTracker();
    double distance(double d, int ms) => analyze(
      t,
      chairMap(80, 80, d),
      at.add(Duration(milliseconds: ms)),
    ).enrichedObjects.first.distanceMeters!;
    expect(distance(3, 0), 3);
    expect(distance(1, 200), lessThan(1.5));
    expect(distance(3, 400), greaterThan(2));
    expect(
      t
          .between([chair], at.add(const Duration(milliseconds: 510)), false)
          .single
          .distanceMeters,
      isNull,
    );
    final shifted = DetectedObject(
      className: 'chair',
      confidence: .9,
      boundingBox: const Rect.fromLTRB(.62, .2, .96, .8),
    );
    expect(
      t
          .between([shifted], at.add(const Duration(milliseconds: 530)), true)
          .single
          .distanceMeters,
      isNull,
    );
    expect(
      t
          .between([chair], at.add(const Duration(seconds: 2)), true)
          .single
          .distanceMeters,
      isNull,
    );
    expect(
      analyze(
        t,
        chairMap(80, 80, 1),
        at,
        metric: false,
      ).enrichedObjects.first.distanceMeters,
      isNull,
    );
  });
  test(
    'central unknown surface warns immediately; receding floor stays unknown',
    () {
      final t = MetricSceneTracker();
      final surface = map(80, 80, (x, y) => x > .34 && x < .66 ? .43 : 4);
      final scene = analyze(t, surface, at, objects: []);
      expect(
        scene.regionOf(PathRegion.center).blockLevel,
        DepthBlockLevel.blocked,
      );
      final nav = NavigationService();
      nav.decide(
        PathAnalysisService().analyze(scene.enrichedObjects),
        scene.enrichedObjects,
      );
      expect(nav.lastDecision, NavigationDecision.stop);
      expect(nav.lastSpokenMessage, contains('half a metre ahead'));
      final floor = map(80, 80, (x, y) => .35 / (y + .05));
      expect(
        analyze(t, floor, at, objects: []).unknownObstacleDetected,
        isFalse,
      );
    },
  );
  test(
    'warning uses full width and raw proximity even when metres are muted',
    () {
      final scene = analyze(
        MetricSceneTracker(),
        chairMap(80, 80, .43),
        at,
        metric: false,
      );
      final nav = NavigationService();
      nav.decide(
        PathAnalysisService().analyze(scene.enrichedObjects),
        scene.enrichedObjects,
      );
      expect(nav.lastDecision, NavigationDecision.stop);
      expect(nav.lastSpokenMessage, isNot(contains('metre')));
    },
  );
}
