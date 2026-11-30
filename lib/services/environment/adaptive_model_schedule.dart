/// Adjusts optional inference cadence using observed durations. The detector
/// itself is never slowed, queued, or gated by this scheduler.
class AdaptiveModelSchedule {
  int _pressure = 0;
  int _fastSamples = 0;
  int get pressure => _pressure;
  Duration get depthInterval => Duration(milliseconds: 1000 + _pressure * 500);
  Duration get segmentationInterval => Duration(seconds: 3 + _pressure * 2);
  Duration get sceneInterval => Duration(seconds: 12 + _pressure * 4);
  void observeDetector(Duration elapsed) =>
      _observe(elapsed, const Duration(milliseconds: 500));
  void observeOptional(Duration elapsed) =>
      _observe(elapsed, const Duration(milliseconds: 1200));
  void _observe(Duration elapsed, Duration budget) {
    if (elapsed.isNegative) return;
    if (elapsed > budget) {
      _fastSamples = 0;
      if (_pressure < 5) _pressure++;
    } else if (elapsed < budget ~/ 2 && _pressure > 0) {
      _fastSamples++;
      if (_fastSamples >= 10) {
        _pressure--;
        _fastSamples = 0;
      }
    } else {
      _fastSamples = 0;
    }
  }

  void reset() {
    _pressure = 0;
    _fastSamples = 0;
  }
}
