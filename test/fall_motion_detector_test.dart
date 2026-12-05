import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/fall_motion_detector.dart';

void main() {
  test('simulated walking, sitting and turning the phone remain ordinary handling', () {
    final detector = FallMotionDetector();
    for (var i=0; i<200; i++) {
      final time = DateTime(2026).add(Duration(milliseconds: i*50));
      detector.gyroscope(time, 0, i%4==0 ? 3 : .4, 0);
      final z = i<100 ? [8.1,10.2,13.5,9.8][i%4] : i==100 ? 17.0 : 9.8;
      expect(detector.acceleration(time, .8, 1, z),isFalse);
    }
  });
  test('ordinary motion and an isolated impact do not trigger', () {
    final d = FallMotionDetector();
    final t = DateTime(2026);
    for (var i = 0; i < 100; i++) {
      expect(
        d.acceleration(
          t.add(Duration(milliseconds: i * 50)),
          0,
          0,
          i == 20 ? 25 : 9.8,
        ),
        isFalse,
      );
    }
  });
  test(
    'free fall, rotation, impact and quiet period produce one candidate',
    () {
      final d = FallMotionDetector();
      final t = DateTime(2026);
      d.acceleration(t, 0, 0, 2);
      for (var i = 0; i < 8; i++) {
        d.gyroscope(t.add(Duration(milliseconds: i * 50)), 0, 0, 2);
      }
      d.acceleration(t.add(const Duration(milliseconds: 400)), 0, 0, 25);
      var events = 0;
      for (var i = 1; i <= 30; i++) {
        if (d.acceleration(
          t.add(Duration(milliseconds: 400 + i * 50)),
          0,
          0,
          9.8,
        ))
          events++;
      }
      expect(events, 1);
    },
  );
  test('a stale free-fall sample cannot produce an impact candidate', () {
    final d = FallMotionDetector();
    final t = DateTime(2026);
    d.acceleration(t, 0, 0, 2);
    d.acceleration(t.add(const Duration(seconds: 2)), 0, 0, 25);
    for (var i = 1; i <= 30; i++) {
      expect(
        d.acceleration(
          t.add(Duration(seconds: 2, milliseconds: i * 50)),
          0,
          0,
          9.8,
        ),
        isFalse,
      );
    }
  });
  test('restarting monitoring discards an incomplete sequence', () {
    final d = FallMotionDetector();
    final t = DateTime(2026);
    d.acceleration(t, 0, 0, 2);
    d.resetSequence();
    d.acceleration(t.add(const Duration(milliseconds: 100)), 0, 0, 25);
    for (var i = 1; i <= 30; i++) {
      expect(
        d.acceleration(t.add(Duration(milliseconds: 100 + i * 50)), 0, 0, 9.8),
        isFalse,
      );
    }
  });
  test('free fall and impact without rotation do not trigger', () {
    final d = FallMotionDetector();
    final t = DateTime(2026);
    d.acceleration(t, 0, 0, 2);
    d.acceleration(t.add(const Duration(milliseconds: 100)), 0, 0, 25);
    for (var i = 1; i <= 30; i++) {
      expect(
        d.acceleration(t.add(Duration(milliseconds: 100 + i * 50)), 0, 0, 9.8),
        isFalse,
      );
    }
  });
}
