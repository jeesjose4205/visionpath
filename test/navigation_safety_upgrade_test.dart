import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/models/detected_object.dart';
import 'package:visionpath/models/path_analysis.dart';
import 'package:visionpath/services/navigation_service.dart';
import 'package:visionpath/services/scene_announcer.dart';

void main() {
  test('absence of detections does not produce a movement instruction', () {
    final nav = NavigationService();
    nav.decide(
      const PathAnalysisResult(
        analysis: PathAnalysis.clear,
        leftMargin: 1,
        rightMargin: 1,
      ),
      [],
    );
    expect(nav.lastSpokenMessage, isEmpty);
  });

  test('ordinary object is described with its visible side', () {
    final announcer = SceneAnnouncer();
    final result = announcer.compose(
      detections: [
        DetectedObject(
          className: 'chair',
          confidence: .9,
          boundingBox: const Rect.fromLTWH(.05, .2, .2, .4),
        ),
      ],
    );
    expect(result!.sentences.single, "There's a chair to your left.");
    announcer.commit();
    expect(
      announcer
          .compose(
            detections: [
              DetectedObject(
                className: 'chair',
                confidence: .9,
                boundingBox: const Rect.fromLTWH(.05, .2, .2, .4),
              ),
            ],
          )!
          .sentences,
      isEmpty,
    );
  });
}
