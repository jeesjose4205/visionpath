import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visionpath/main.dart';
import 'package:visionpath/services/settings_service.dart';

void main() {
  testWidgets(
    'background opt-in configures the Android service, pause keeps it and disabling stops it',
    (tester) async {
      const channel = MethodChannel('visionpath/fall');
      final commands = <MethodCall>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        commands.add(call);
        return switch (call.method) {
          'enable' => true,
          'pending' => 0,
          _ => null,
        };
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({});
      final settings = SettingsService.instance;
      await settings.load();
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const VisionPathApp(androidMotion: true));
      await tester.pump();
      expect(commands.map((c) => c.method), ['disable']);
      await settings.setSmart(SmartOption.backgroundFall, true);
      await settings.setFallEnabled(true);
      await tester.pump();
      expect(
        commands.where((c) => c.method == 'enable').single.arguments,
        containsPair('allowAuto', false),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(commands.where((c) => c.method == 'disable'), hasLength(1));
      await settings.setFallEnabled(false);
      await tester.pump();
      expect(commands.last.method, 'disable');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
