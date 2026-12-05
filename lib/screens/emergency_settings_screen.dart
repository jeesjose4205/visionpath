import 'dart:io';
import 'dart:async';

import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/vibration_service.dart';

import '../models/app_settings.dart';
import '../services/settings_service.dart';
import '../widgets/settings_widgets.dart';
import '../widgets/sos_gesture.dart';
import 'emergency_screen.dart';
import 'fall_confirmation_screen.dart';
import '../services/sos_service.dart';

/// Emergency settings: contact management entry, SOS hold duration and SOS
/// confirmation. Emergency access must stay simple and fast — none of these
/// settings remove emergency functionality.
class EmergencySettingsScreen extends StatelessWidget {
  const EmergencySettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: SettingsService.instance,
      builder: (context, _) {
        final s = SettingsService.instance;
        return SettingsScaffold(
          title: 'Emergency',
          subtitle:
              'Emergency stays simple and fast. These options tune how SOS '
              'behaves without removing it.',
          body: ListView(
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              const SettingsSectionTitle('Contacts'),
              SettingsCard(
                child: SettingsLink(
                  title: 'Manage Emergency Contacts',
                  description:
                      'Add, edit, delete and view up to 5 contacts. '
                      'Fire existing contact management.',
                  icon: Icons.contacts_outlined,
                  accent: settingsRed,
                  onTap: () {
                    VibrationService.instance.selectionClick();
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        settings: const RouteSettings(name: kSosRouteName),
                        builder: (_) => const EmergencyScreen(),
                      ),
                    );
                  },
                ),
              ),
              const SettingsSectionTitle('SOS'),
              SettingsCard(
                child: Column(
                  children: [
                    SettingsChoice(
                      title: 'SOS Hold Duration',
                      selected: '${s.sosHoldDurationSeconds} seconds',
                      description:
                          'How long the SOS button must be held before it '
                          'activates. Prevents accidental activation.',
                      choices: const [
                        (label: '3 seconds', value: '3'),
                        (label: '5 seconds', value: '5'),
                        (label: '7 seconds', value: '7'),
                      ],
                      onSelected: (v) => s.setSosHoldDuration(int.parse(v)),
                    ),
                    _divider(),
                    SettingsToggle(
                      title: 'SOS Alert Sound',
                      description:
                          'Repeating alarm while SOS runs, so you can still '
                          'hear it in your pocket. The call, your location and '
                          'the message are sent either way.',
                      value: s.sosAlertSoundEnabled,
                      onChanged: (v) {
                        VibrationService.instance.selectionClick();
                        s.setSosAlertSoundEnabled(v);
                      },
                    ),
                    _divider(),
                    SettingsChoice(
                      title: 'SOS Alert Tone',
                      selected: s.sosAlertTone.label,
                      description: 'Which repeating alarm SOS plays.',
                      choices: [
                        for (final SosAlertTone tone in SosAlertTone.values)
                          (label: tone.label, value: tone.name),
                      ],
                      onSelected: (v) {
                        VibrationService.instance.selectionClick();
                        s.setSosAlertTone(SosAlertTone.fromName(v));
                      },
                    ),
                  ],
                ),
              ),
              const SettingsSectionTitle('Permissions'),
              const SettingsCard(
                child: SettingsNote(
                  'The first time you activate SOS, the app asks for phone, '
                  'location and message permission so it can call, share your '
                  'position and text your contact without extra taps. Denying '
                  'any of them is reported on the SOS screen instead of '
                  'silently failing.',
                ),
              ),
              const SettingsNote(
                'Disabling close-obstacle warnings or adjusting SOS behavior '
                'does not create a fully safe environment. VisionPath is an '
                'assistive tool, not a safety guarantee.',
              ),
            ],
          ),
        );
      },
    );
  }
}

Widget _divider() => const Divider(height: 1, color: settingsBorder);

class FallDetectionSettingsScreen extends StatelessWidget {
  const FallDetectionSettingsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final s = SettingsService.instance;
    return ListenableBuilder(
      listenable: s,
      builder: (context, _) => SettingsScaffold(
        title: 'Fall Detection',
        subtitle: 'Possible phone drops and emergency confirmation',
        body: ListView(
          children: [
            const _MonitoringStatus(),
            SettingsCard(
              child: Column(
                children: [
                  SettingsToggle(
                    title: 'Enable Fall Detection',
                    description: 'Uses acceleration and rotation to detect possible phone drops while the app is open.',
                    value: s.fallEnabled,
                    onChanged: (v) => s.setFallEnabled(v),
                  ),
                  _divider(),
                  if (Platform.isAndroid)
                    SettingsToggle(
                      title: 'Enable Background Monitoring',
                      description: 'Keeps sensors active with an ongoing Android notification. Uses more battery. Tap a drop notification to open confirmation.',
                      value: s.smart(SmartOption.backgroundFall),
                      onChanged: (v) async {
                        if (v &&
                            !await Permission.notification
                                .request()
                                .isGranted) {
                          if (context.mounted)
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Allow notifications to enable background monitoring.',
                                ),
                              ),
                            );
                          return;
                        }
                        if (v) await s.setFallEnabled(true);
                        await s.setSmart(SmartOption.backgroundFall, v);
                      },
                    ),
                  SettingsChoice(
                    title: 'Motion sensitivity',
                    description:
                        'Changes the impact threshold after free fall.',
                    selected: s.fallSensitivity,
                    choices: const [
                      (label: 'low', value: 'low'),
                      (label: 'standard', value: 'standard'),
                      (label: 'high', value: 'high'),
                    ],
                    onSelected: s.setFallSensitivity,
                  ),
                  SettingsToggle(
                    title: 'Voice cancellation',
                    description: 'Listen for “I am okay” during confirmation. Requires microphone permission.',
                    value: s.smart(SmartOption.fallVoice),
                    onChanged: (v) async {
                      if (v && !await Permission.microphone.request().isGranted)
                        return;
                      await s.setSmart(SmartOption.fallVoice, v);
                    },
                  ),
                  SettingsToggle(
                    title: 'Vibrate on possible drop',
                    description: 'Vibrate when confirmation opens.',
                    value: s.smart(SmartOption.fallVibrate),
                    onChanged: (v) => s.setSmart(SmartOption.fallVibrate, v),
                  ),
                  SettingsToggle(
                    title: 'Audible drop warning',
                    description:
                        'Play the warning and speak the confirmation prompt.',
                    value: s.smart(SmartOption.fallSound),
                    onChanged: (v) => s.setSmart(SmartOption.fallSound, v),
                  ),
                  SettingsToggle(
                    title: 'Automatic SOS after countdown',
                    description: 'Requires a saved emergency contact. A possible phone drop may be a false alarm.',
                    value: s.fallAutoSos,
                    onChanged: (v) async {
                      if (v && SosService.instance.primaryContact == null) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Add an emergency contact first.'),
                          ),
                        );
                        return;
                      }
                      if (v && Platform.isAndroid) {
                        await Permission.sms.request();
                        await Permission.locationWhenInUse.request();
                      }
                      await s.setFallAutoSos(v);
                    },
                  ),
                  _divider(),
                  SettingsChoice(
                    title: 'Confirmation countdown',
                    selected: '${s.fallCountdown} seconds',
                    description: 'Time to cancel a possible emergency.',
                    choices: const [
                      (label: '15 seconds', value: '15'),
                      (label: '30 seconds', value: '30'),
                      (label: '60 seconds', value: '60'),
                    ],
                    onSelected: (v) => s.setFallCountdown(int.parse(v)),
                  ),
                  _divider(),
                  SettingsToggle(
                    title: 'Safe Test Mode',
                    description: 'Simulate confirmation without calling or sending messages.',
                    value: s.smart(SmartOption.fallTestMode),
                    onChanged: (value) =>
                        s.setSmart(SmartOption.fallTestMode, value),
                  ),
                  ListTile(
                    title: const Text('Test fall confirmation'),
                    subtitle: const Text(
                      'Safe test: never calls or sends messages.',
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) =>
                            const FallConfirmationScreen(testMode: true),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MonitoringStatus extends StatefulWidget {
  const _MonitoringStatus();
  @override
  State<_MonitoringStatus> createState() => _MonitoringStatusState();
}

class _MonitoringStatusState extends State<_MonitoringStatus> {
  String _status = 'Checking background service';
  Timer? _timer;
  @override
  void initState() {
    super.initState();
    _refresh();
    if (Platform.isAndroid)
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refresh());
  }

  Future<void> _refresh() async {
    var status = 'Background service unavailable';
    if (Platform.isAndroid) {
      try {
        final running = await const MethodChannel('visionpath/fall')
            .invokeMethod<bool>('status');
        final details = await const MethodChannel('visionpath/fall').invokeMethod<String>('dispatchStatus');
        status = running == true
            ? 'Background monitoring active'
            : 'Background monitoring stopped';
        if (details != null) status += '\n$details';
      } on PlatformException {
        status = 'Background service status unavailable';
      } on MissingPluginException {
        status = 'Background monitoring unsupported';
      }
    }
    if (mounted && status != _status) setState(() => _status = status);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ListTile(title: const Text('Monitoring status'), subtitle: Text(_status));
}
