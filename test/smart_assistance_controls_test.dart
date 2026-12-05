import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visionpath/services/money_session.dart';
import 'package:visionpath/services/settings_service.dart';
import 'package:visionpath/screens/fall_confirmation_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('only complete cancellation phrases resolve confirmation', () {
    expect(isFallCancellation('I’m okay.'), isTrue);
    expect(isFallCancellation('cancel SOS'), isTrue);
    expect(isFallCancellation('cancel eso es'), isTrue);
    expect(isFallCancellation('cancel emergency.'), isTrue);
    expect(isFallCancellation('I am not okay'), isFalse);
    expect(isFallCancellation("don't cancel"), isFalse);
  });
  test('spoken amounts keep paise and reject conflicting or partial amounts', () {
    expect(
      amountFromSpeech(
        'purchase amount is two hundred and thirty-five rupees and five paise',
      ),
      23505,
    );
    expect(amountFromSpeech('I am paying five hundred'), 50000);
    expect(amountFromSpeech('one lakh twenty thousand'), 12000000);
    expect(amountFromSpeech('add a fifty rupee note'), 5000);
    expect(amountFromSpeech('purchase amount -20'), isNull);
    expect(amountFromSpeech('twenty or thirty'), isNull);
    expect(amountFromSpeech('10.999'), isNull);
  });
  test('smart preferences round-trip and history requires opt-in', () async {
    SharedPreferences.setMockInitialValues({});
    final s = SettingsService.instance;
    await s.load();
    await s.saveMoneyRecord('10 rupees');
    expect(s.moneyRecords, isEmpty);
    for (final option in SmartOption.values) {
      await s.setSmart(option, !option.defaultValue);
    }
    await s.setFallSensitivity('high');
    await s.saveMoneyRecord('50 rupees');
    await s.load();
    for (final option in SmartOption.values) {
      expect(s.smart(option), !option.defaultValue);
    }
    expect(s.fallSensitivity, 'high');
    expect(s.moneyRecords.single, contains('50 rupees'));
    await s.resetToDefaults();
    expect(s.moneyRecords, hasLength(1));
    expect(s.fallSensitivity, 'standard');
    await s.clearHistory();
    expect(s.moneyRecords, isEmpty);
  });
}
