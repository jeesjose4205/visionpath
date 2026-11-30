import 'scene_worker.dart';

class ConfirmedScene {
  const ConfirmedScene(this.label, this.confidence, this.observedAt);
  final String label;
  final double confidence;
  final DateTime observedAt;
}

/// Confirmation suppresses isolated predictions; confidence is model softmax,
/// not a calibrated probability of safety.
class SceneMemory {
  int? _candidate;
  int _votes = 0;
  DateTime? _last;
  ConfirmedScene? confirmed;
  void reset() {
    _candidate = null;
    _votes = 0;
    _last = null;
    confirmed = null;
  }

  ConfirmedScene? update(
    ScenePrediction prediction,
    List<String> labels,
    DateTime observedAt,
    DateTime now,
  ) {
    if (prediction.index < 0 ||
        prediction.index >= labels.length ||
        prediction.probability < .65 ||
        now.difference(observedAt) < Duration.zero ||
        now.difference(observedAt) > const Duration(seconds: 2)) {
      _candidate = null;
      _votes = 0;
      confirmed = null;
      return null;
    }
    if (_last == null ||
        observedAt.difference(_last!) > const Duration(seconds: 25) ||
        !observedAt.isAfter(_last!)) {
      _candidate = null;
      _votes = 0;
    }
    _last = observedAt;
    if (_candidate == prediction.index) {
      _votes++;
    } else {
      _candidate = prediction.index;
      _votes = 1;
      confirmed = null;
    }
    if (_votes < 2) return null;
    return confirmed = ConfirmedScene(
      labels[prediction.index],
      prediction.probability,
      observedAt,
    );
  }

  /// Scene labels are not eligible as context after their freshness window.
  ConfirmedScene? freshAt(DateTime now) {
    final scene = confirmed;
    if (scene == null ||
        now.difference(scene.observedAt) < Duration.zero ||
        now.difference(scene.observedAt) > const Duration(seconds: 4))
      return null;
    return scene;
  }
}
