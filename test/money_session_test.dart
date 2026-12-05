import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/money_session.dart';

void main() {
  test(
    'latches notes until sustained absence and permits same denomination',
    () {
      final s = MoneySession();
      final t = DateTime(2026);
      expect(s.addConfirmed(500), isTrue);
      expect(s.addConfirmed(500), isFalse);
      s.observeAbsence(t);
      s.observePresenceOrUncertainty();
      for (var i = 0; i < 3; i++) {
        expect(s.observeAbsence(t.add(Duration(seconds: i))), isFalse);
      }
      expect(s.observeAbsence(t.add(const Duration(seconds: 3))), isTrue);
      expect(s.addConfirmed(500), isTrue);
      expect(s.totalRupees, 1000);
      expect(s.breakdown[500], 2);
      expect(s.undo(), 500);
      s.reset();
      expect(s.totalRupees, 0);
    },
  );
  test('parses paise exactly and rejects invalid amounts', () {
    expect(parseRupees('350.05'), 35005);
    expect(parseRupees('500'), 50000);
    expect(parseRupees('-1'), isNull);
    expect(parseRupees('1.234'), isNull);
  });
}
