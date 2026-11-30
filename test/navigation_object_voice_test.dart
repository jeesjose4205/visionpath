import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/models/detected_object.dart';
import 'package:visionpath/models/navigation_decision.dart';
import 'package:visionpath/models/path_analysis.dart';
import 'package:visionpath/models/proximity_level.dart';
import 'package:visionpath/services/instruction_manager.dart';
import 'package:visionpath/services/navigation_service.dart';

void main() {
  for (final label in ['chair', 'person', 'table', 'bicycle']) {
    test('STOP identifies $label', () {
      final object = DetectedObject(
        className: label,
        confidence: .9,
        boundingBox: const Rect.fromLTRB(.35, .2, .65, .9),
        proximity: ProximityLevel.veryNear,
      );
      final nav = NavigationService();
      nav.decide(
        PathAnalysisResult(
          analysis: PathAnalysis.obstacleCenter,
          leftMargin: .1,
          rightMargin: .1,
          primaryBlocker: object,
        ),
        [object],
      );
      expect(nav.lastDecision, NavigationDecision.stop);
      expect(nav.lastSpokenMessage, contains(label));
      expect(nav.lastSpokenMessage, isNot(contains('possible obstacle')));
    });
  }
  test('unchanged hazard is quiet and escalation is eligible', () {
    final manager = InstructionManager();
    expect(
      manager.shouldSpeakHazard('chair|center', NavigationDecision.slow),
      isTrue,
    );
    manager.noteHazardSpoken('chair|center', NavigationDecision.slow);
    expect(
      manager.shouldSpeakHazard('chair|center', NavigationDecision.slow),
      isFalse,
    );
    expect(
      manager.shouldSpeakHazard('chair|center', NavigationDecision.stop),
      isTrue,
    );
    expect(
      manager.shouldSpeakHazard('chair|left', NavigationDecision.slow),
      isTrue,
    );
  });
}
