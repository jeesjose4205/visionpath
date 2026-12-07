import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/environment/adaptive_model_schedule.dart';

void main() {
  test('slow work backs off optional models without stopping the detector', () {
    final schedule = AdaptiveModelSchedule();
    final baseline = schedule.depthInterval;
    schedule.observeDetector(const Duration(milliseconds: 700));
    expect(schedule.depthInterval, greaterThan(baseline));
    expect(
      schedule.segmentationInterval,
      greaterThan(const Duration(seconds: 3)),
    );
    for (var i = 0; i < 20; i++) {
      schedule.observeOptional(const Duration(seconds: 3));
    }
    expect(schedule.pressure, 5);
    for (var i = 0; i < 10; i++) {
      schedule.observeDetector(const Duration(milliseconds: 100));
    }
    expect(schedule.pressure, 4);
    schedule.reset();
    expect(schedule.pressure, 0);
  });
}
