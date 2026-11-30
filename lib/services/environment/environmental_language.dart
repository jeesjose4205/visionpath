import 'environmental_fusion.dart';

/// Answers only from a fresh fused snapshot. No inferred routes or clearance.
String? answerEnvironmentalCommand(
  String utterance,
  EnvironmentalState? state,
  DateTime now,
) {
  final command = utterance.trim().toLowerCase();
  final describe =
      command.contains('describe my surroundings') ||
      command.contains('what is in front') ||
      command.contains('what objects are ahead') ||
      command.contains('what is on my left') ||
      command.contains('what is on my right');
  if (command.contains('corridor'))
    return "I can't reliably confirm a corridor from what I can see.";
  if (command.contains('doorway') || command.contains('door'))
    return "I can't reliably confirm a doorway from what I can see.";
  if (command.contains('blocking the passage'))
    return "I can't reliably determine what is blocking a passage.";
  if (!describe) return null;
  if (state == null ||
      now.difference(state.stamp.capturedAt) < Duration.zero ||
      now.difference(state.stamp.capturedAt) > const Duration(seconds: 4))
    return "I can't clearly describe the surroundings right now.";
  final objects = state.objects
      .where(
        (o) =>
            o.observations >= 2 &&
            o.detection.confidence >= .65 &&
            (o.semanticSupport ?? 0) >= .35,
      )
      .where((o) {
        final x = o.detection.centerX;
        if (command.contains('on my left')) return x < .33;
        if (command.contains('on my right')) return x > .67;
        if (command.contains('in front')) return x >= .33 && x <= .67;
        return true;
      })
      .take(2)
      .toList();
  if (objects.isEmpty)
    return "I can't clearly identify an object in that area right now.";
  if (objects.length == 2 &&
      objects[0].detection.className == 'person' &&
      objects[1].detection.className == 'person' &&
      objects.every(
        (o) => o.detection.centerX >= .33 && o.detection.centerX <= .67,
      )) {
    return 'I can see two people ahead.';
  }
  final parts = objects.map((o) {
    final name = o.detection.className.toLowerCase();
    final article = RegExp(r'^[aeiou]').hasMatch(name) ? 'an' : 'a';
    final x = o.detection.centerX;
    final where = x < .33
        ? 'on your left'
        : x > .67
        ? 'on your right'
        : 'ahead';
    return '$article $name $where';
  }).toList();
  if (parts.length == 1) return "I can see ${parts[0]}.";
  final first = objects[0], second = objects[1];
  final a = first.depth?.score, b = second.depth?.score;
  if (a != null &&
      b != null &&
      (a - b).abs() >= .2 &&
      first.detection.className != second.detection.className) {
    final nearer = a > b
        ? first.detection.className
        : second.detection.className;
    return "I can see ${parts[0]} and ${parts[1]}. The $nearer appears closer.";
  }
  return "I can see ${parts[0]} and ${parts[1]}.";
}
