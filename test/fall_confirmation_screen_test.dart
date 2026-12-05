import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visionpath/services/emergency_contact_service.dart';
import 'package:visionpath/services/sos_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visionpath/screens/fall_confirmation_screen.dart';
import 'package:visionpath/services/settings_service.dart';
import 'package:visionpath/services/sos_platform.dart';
import 'package:visionpath/services/voice_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];

  setUp(() async {
    calls.clear();
    SosPlatform.debugPermission = (_) => true;
    SosPlatform.debugHandler = (call) async {
      calls.add(call.method);
      return null;
    };
    SharedPreferences.setMockInitialValues({
      'setting.fallEnabled': true,
      'setting.fallSound': false,
      'setting.fallVibrate': false,
      'setting.fallVoice': false,
      'setting.fallAutoSos': true,
    });
    await SettingsService.instance.load();
    await EmergencyContactService.instance.load();
  });
  tearDown(() {
    SosPlatform.debugPermission = null;
    SosPlatform.debugHandler = null;
  });

  Future<void> open(WidgetTester tester, {bool safeTest = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => FallConfirmationScreen(testMode: safeTest),
                  ),
                ),
                child: const Text('Open confirmation'),
              ),
            );
          },
        ),
      ),
    );
    await tester.tap(find.text('Open confirmation'));
    await tester.pumpAndSettle();
    expect(find.text('Possible Fall Detected'), findsOneWidget);
    expect(VoiceService.routineSpeechBlocked, isTrue);
  }

  testWidgets(
    'touch cancellation dismisses and disarms the pending countdown',
    (tester) async {
      await open(tester);
      await tester.tap(find.text("I'm Okay"));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 20));
      expect(find.text('Open confirmation'), findsOneWidget);
      expect(VoiceService.routineSpeechBlocked, isFalse);
      expect(calls, isEmpty);
    },
  );

  testWidgets('enabled countdown dispatches a single mocked emergency', (
    tester,
  ) async {
    await EmergencyContactService.instance.addContact(
      'Test contact',
      '5550100123',
    );
    await open(tester);
    await tester.pump(const Duration(seconds: 16));
    await tester.pump(const Duration(seconds: 20));
    expect(calls.where((method) => method == 'placeDirectCall'), hasLength(1));
    await SosService.instance.reset();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'safe confirmation times out without invoking the emergency platform',
    (tester) async {
      await open(tester, safeTest: true);
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(find.text('Open confirmation'), findsOneWidget);
      expect(FallConfirmationScreen.visibleCount, 0);
      expect(calls, isEmpty);
    },
  );
}
