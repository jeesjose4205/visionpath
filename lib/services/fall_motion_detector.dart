import 'dart:math' as math;

/// Experimental motion sequence detector. It makes no claim of detecting a
/// human fall and must not directly trigger emergency actions.
class FallMotionDetector {
  double impactThreshold = 22;
  DateTime? _freeFall;
  DateTime? _impact;
  double _rotation = 0;
  int _quietSamples = 0;
  DateTime? _lastGyro;
  DateTime? _cooldownUntil;

  /// Discard a partial sequence when sensor subscriptions are stopped.
  /// Keep the cooldown so a restart cannot immediately repeat an alert.
  void resetSequence() {
    _clear();
    _lastGyro = null;
  }

  /// Acceleration magnitude in m/s², including gravity, with sensor timestamp.
  /// True means only that a possible drop-like sequence merits confirmation.
  bool acceleration(DateTime time, double x, double y, double z) {
    if (_cooldownUntil != null && time.isBefore(_cooldownUntil!)) return false;
    final magnitude = math.sqrt(x * x + y * y + z * z);
    if (!magnitude.isFinite) return false;
    if (_impact != null) {
      final elapsed = time.difference(_impact!);
      if (elapsed > const Duration(seconds: 4)) {
        _clear();
        return false;
      }
      if ((magnitude - 9.81).abs() < 2) {
        _quietSamples++;
      } else {
        _quietSamples = 0;
      }
      if (elapsed >= const Duration(seconds: 1) &&
          _quietSamples >= 10 &&
          _rotation >= 0.5) {
        _clear();
        _cooldownUntil = time.add(const Duration(seconds: 30));
        return true;
      }
      return false;
    }
    if (_freeFall != null &&
        time.difference(_freeFall!) > const Duration(milliseconds: 900))
      _clear();
    if (magnitude < 4) {
      _freeFall ??= time;
      return false;
    }
    if (_freeFall != null && magnitude > impactThreshold) {
      _impact = time;
      _quietSamples = 0;
    }
    return false;
  }

  /// Angular velocity in radians/second.
  void gyroscope(DateTime time, double x, double y, double z) {
    final prior = _lastGyro;
    _lastGyro = time;
    if (prior == null || _freeFall == null) return;
    final seconds = time.difference(prior).inMicroseconds / 1000000;
    if (seconds <= 0 || seconds > 0.2) return;
    final speed = math.sqrt(x * x + y * y + z * z);
    if (speed.isFinite) _rotation += speed * seconds;
  }

  void _clear() {
    _freeFall = null;
    _impact = null;
    _rotation = 0;
    _quietSamples = 0;
  }
}
