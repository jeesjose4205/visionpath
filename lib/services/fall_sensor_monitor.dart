import 'dart:async';

import 'package:sensors_plus/sensors_plus.dart';

import 'fall_motion_detector.dart';

/// Subscriptions are explicitly owned by the app root and stopped in background.
class FallSensorMonitor {
  FallSensorMonitor(this.onPossibleFall);
  final void Function() onPossibleFall;
  final FallMotionDetector _detector = FallMotionDetector();
  StreamSubscription<AccelerometerEvent>? _accel;
  StreamSubscription<GyroscopeEvent>? _gyro;
  set sensitivity(String value) {
    _detector.impactThreshold = switch (value) {
      'high' => 18,
      'low' => 26,
      _ => 22,
    };
  }

  bool get active => _accel != null;
  void start() {
    if (active) return;
    _gyro =
        gyroscopeEventStream(samplingPeriod: const Duration(milliseconds: 50))
            .listen(
              (e) => _detector.gyroscope(e.timestamp, e.x, e.y, e.z),
              onError: (Object _) {
                stop();
              },
            );
    _accel =
        accelerometerEventStream(
          samplingPeriod: const Duration(milliseconds: 50),
        ).listen(
          (e) {
            if (_detector.acceleration(e.timestamp, e.x, e.y, e.z))
              onPossibleFall();
          },
          onError: (Object _) {
            stop();
          },
        );
  }

  void stop() {
    unawaited(_accel?.cancel());
    unawaited(_gyro?.cancel());
    _accel = null;
    _gyro = null;
    _detector.resetSequence();
  }
}
