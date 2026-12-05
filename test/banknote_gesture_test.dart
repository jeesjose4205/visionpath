import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/banknote_gesture.dart';

void main() {
  late BanknoteGesture plus;
  const due = Duration(seconds: 2);
  const left = Offset(.2, .4),
      right = Offset(.6, .4),
      top = Offset(.4, .2),
      bottom = Offset(.4, .6);
  setUp(() {
    plus = BanknoteGesture()..current = CountOpportunity(500, due);
  });
  int? stroke(Offset a, Offset b, {int ms = 300}) {
    final t = Duration(milliseconds: ms);
    plus.down(1, a, t);
    return plus.up(1, b, t + const Duration(milliseconds: 50));
  }

  for (final reverse in [false, true]) {
    test('crossed strokes and duplicate prevention, reversed $reverse', () {
      expect(stroke(reverse ? bottom : left, reverse ? top : right), isNull);
      expect(stroke(reverse ? right : top, reverse ? left : bottom), 500);
      expect(stroke(left, right), isNull);
      expect(stroke(top, bottom), isNull);
    });
  }
  test('bound note survives replacement during the completion interval', () {
    stroke(left, right, ms: 1900);
    plus.current = CountOpportunity(200, const Duration(seconds: 4));
    expect(stroke(top, bottom, ms: 2500), 500);
    expect(plus.current!.counted, isFalse);
  });
  test('late starts, taps, parallel lines and late completion are ignored', () {
    expect(stroke(left, right, ms: 2200), isNull);
    expect(stroke(top, bottom, ms: 2250), isNull);
    expect(stroke(left, left), isNull);
    expect(stroke(left, right), isNull);
    expect(stroke(left, right), isNull);
    expect(stroke(left, right), isNull);
    expect(stroke(top, bottom, ms: 2300), isNull);
  });
  test('curved uneven crosses in all quadrants versus incomplete, parallel and separated strokes', () {
    var accepted = 0, invalid = 0, firstPulses = 0;
    for (var i = 0; i < 40; i++) {
      plus = BanknoteGesture(onFirstStroke: () => firstPulses++)
        ..current = CountOpportunity(50, due);
      final origin = Offset(.1 + .28 * (i % 3), .2 + .32 * (i % 4));
      final h = Offset(.065 + .012 * (i % 8), .009 * (i % 2));
      final v = Offset(-.009, .08 + .012 * (i % 10));
      void curved(Offset a, Offset b) {
        plus.down(1, a, Duration.zero);
        plus.move(1, (a + b) / 2 + const Offset(.008, .009));
        if (plus.up(1, b, const Duration(milliseconds: 350)) != null)
          accepted++;
      }

      if (i.isEven) {
        curved(origin - h, origin + h);
        curved(origin + v, origin - v);
      } else {
        curved(origin - v, origin + v);
        curved(origin + h, origin - h);
      }
      plus = BanknoteGesture()..current = CountOpportunity(50, due);
      if (stroke(origin, origin) != null) invalid++;
      if (stroke(origin - h, origin + h) != null) invalid++;
      if (stroke(origin - h + v * 3, origin + h + v * 3) != null) invalid++;
    }
    expect(accepted, 40);
    expect(firstPulses, 40);
    expect(invalid, 0);
  });
  test('multi-touch invalidates both strokes', () {
    stroke(left, right);
    plus.down(1, top, Duration.zero);
    plus.down(2, left, Duration.zero);
    plus.cancel(2);
    expect(plus.up(1, bottom, Duration.zero), isNull);
  });
}
