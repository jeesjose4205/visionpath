import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/clothing_colour_service.dart';
import 'package:visionpath/services/money_session.dart';

void main() {
  test('received banknotes compare in exact paise and disclose exclusions', () {
    final t = ChangeTransaction()
      ..purchasePaise = 35000
      ..paymentPaise = 50000;
    expect(
      t.describeVerification(15000),
      contains('equal to the expected change'),
    );
    expect(t.describeVerification(10000), contains('50 rupees less'));
    expect(t.describeVerification(20000), contains('50 rupees more'));
    expect(t.describeVerification(15000), contains('Coins and unsupported'));
    t.paymentPaise = 10000;
    expect(t.describeVerification(0), contains('insufficient'));
  });
  test('reset and manual correction do not clear the removal latch', () {
    final session = MoneySession();
    expect(session.addConfirmed(500), isTrue);
    session.reset();
    expect(session.addConfirmed(500), isFalse);
    expect(session.addManual(100), isTrue);
    expect(session.addConfirmed(500), isFalse);
  });
  test('guided colour analysis ignores an outside red background', () {
    const w = 100, h = 100;
    final data = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final i = (y * w + x) * 4;
        final center = x >= 30 && x < 70 && y >= 30 && y < 70;
        data[i] = center ? 0 : 255;
        data[i + 2] = center ? 180 : 0;
        data[i + 3] = 255;
      }
    }
    expect(analyseClothingRegion(data, w, h)!.primary, 'blue');
    expect(isClothingCommand('Clothing'), isTrue);
  });
}
