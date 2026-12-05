import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/speech_capture_service.dart';

import '../services/settings_service.dart';
import '../services/sos_service.dart';
import '../services/vibration_service.dart';
import '../services/voice_service.dart';
import 'emergency_screen.dart';

bool isFallCancellation(String transcript) {
  final words = transcript
      .toLowerCase()
      .replaceAll(RegExp("[’']"), '')
      .replaceAll(RegExp(r'[^a-z ]'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
  return const {
    'cancel',
    'cancel sos',
    'cancel s o s',
    'cancel eso es',
    'cancel emergency',
    'i am okay',
    'im okay',
    'i am ok',
    'im ok',
    'i am fine',
    'im fine',
  }.contains(words);
}

/// Foreground-only confirmation. Test mode cannot invoke the SOS service.
class FallConfirmationScreen extends StatefulWidget {
  const FallConfirmationScreen({
    super.key,
    this.testMode = false,
    this.nativeEvent,
  });
  final int? nativeEvent;
  static final cancelled = ValueNotifier<int>(0);
  final bool testMode;
  static int visibleCount = 0;
  @override
  State<FallConfirmationScreen> createState() => _FallConfirmationScreenState();
}

class _FallConfirmationScreenState extends State<FallConfirmationScreen>
    with WidgetsBindingObserver {
  final _voice = VoiceService()..setEnabled(true);
  Timer? _timer;
  late int _remaining;
  bool _resolved = false;
  bool _listening = false, _ownsCapture = false;
  final _capture = SpeechCaptureService.instance;

  void _onNotificationCancel() {
    if (widget.nativeEvent == FallConfirmationScreen.cancelled.value)
      unawaited(_finish(activate: false));
  }

  void _onSpeech() {
    if (_ownsCapture &&
        _capture.finalTranscript &&
        isFallCancellation(_capture.capturedText)) {
      unawaited(_finish(activate: false));
    }
  }

  Future<void> _prompt() async {
    final s = SettingsService.instance;
    try {
      if (s.smart(SmartOption.fallSound)) {
        await SystemSound.play(SystemSoundType.alert);
        if (!mounted || _resolved) return;
        await _voice.emergencyPrompt('Possible phone drop. Are you okay?');
      }
      if (!mounted ||
          _resolved ||
          !s.smart(SmartOption.fallVoice) ||
          !await Permission.microphone.isGranted)
        return;
      if (!mounted || _resolved) return;
      await _capture.cancelCapture();
      if (!mounted || _resolved) return;
      _ownsCapture = true;
      final listening = await _capture.startCapture();
      if (mounted && !_resolved) setState(() => _listening = listening);
    } on PlatformException {
      // Touch cancellation stays available if a platform service is unavailable.
    } on MissingPluginException {
      return;
    }
  }

  void _closeCapture() {
    _capture.removeListener(_onSpeech);
    if (_ownsCapture) {
      _ownsCapture = false;
      unawaited(_capture.cancelCapture());
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    FallConfirmationScreen.cancelled.addListener(_onNotificationCancel);
    final elapsed = widget.nativeEvent == null
        ? 0
        : (DateTime.now().millisecondsSinceEpoch - widget.nativeEvent!) ~/ 1000;
    _remaining = (SettingsService.instance.fallCountdown - elapsed).clamp(
      1,
      60,
    );
    VoiceService.setRoutineSpeechBlocked(true);
    FallConfirmationScreen.visibleCount++;
    _capture.addListener(_onSpeech);
    unawaited(_prompt());
    if (SettingsService.instance.smart(SmartOption.fallVibrate)) {
      VibrationService.instance.vibrateSOS();
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || _resolved) return;
      setState(() => _remaining--);
      if (_remaining <= 0) {
        if (widget.nativeEvent == null) {
          unawaited(_finish(activate: SettingsService.instance.fallAutoSos));
        } else {
          // The service owns expiration and dispatch, even when this route is visible.
          unawaited(_finish(activate: false, handBack: true));
        }
      }
    });
  }

  Future<void> _finish({required bool activate, bool handBack = false}) async {
    if (_resolved) return;
    setState(() => _resolved = true);
    _closeCapture();
    _timer?.cancel();
    VibrationService.instance.stopVibration();
    _voice.stop();
    if (widget.nativeEvent != null && !handBack) {
      final claimed = await const MethodChannel('visionpath/fall')
          .invokeMethod<bool>('claim', widget.nativeEvent);
      activate = activate && claimed == true;
    }
    if (activate &&
        SettingsService.instance.fallEnabled &&
        !SettingsService.instance.smart(SmartOption.fallTestMode) &&
        !widget.testMode &&
        SosService.instance.primaryContact != null) {
      await SosService.instance.activate();
      if (mounted) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute<void>(
            settings: const RouteSettings(name: '/emergency'),
            builder: (_) => const EmergencyScreen(),
          ),
        );
      }
    } else {
      if (!SosService.instance.isActive)
        VoiceService.setRoutineSpeechBlocked(false);
      if (!handBack && widget.nativeEvent == null)
        _voice.enqueueSpeech(
          widget.testMode
              ? 'Test complete. No emergency actions were performed.'
              : (activate
                    ? 'No emergency contact is available. SOS was not activated.'
                    : 'Emergency assistance cancelled.'),
        );
      if (mounted) Navigator.of(context).pop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && !_resolved) {
      unawaited(_finish(activate: false, handBack: widget.nativeEvent != null));
    }
  }

  @override
  void dispose() {
    FallConfirmationScreen.cancelled.removeListener(_onNotificationCancel);
    FallConfirmationScreen.visibleCount--;
    _closeCapture();
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    VibrationService.instance.stopVibration();
    if (!SosService.instance.isActive)
      VoiceService.setRoutineSpeechBlocked(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    child: Scaffold(
      backgroundColor: const Color(0xFFFFF5F5),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(
                Icons.warning_amber_rounded,
                color: Colors.red,
                size: 76,
              ),
              const SizedBox(height: 20),
              const Text(
                'Possible Fall Detected',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Text(
                '$_remaining',
                semanticsLabel: '$_remaining seconds remaining',
                style: const TextStyle(
                  fontSize: 64,
                  fontWeight: FontWeight.bold,
                  color: Colors.red,
                ),
              ),
              Text(
                widget.testMode
                    ? 'Safe test. No emergency actions will be performed.'
                    : 'A fall or phone drop may have occurred. Are you okay?',
                textAlign: TextAlign.center,
              ),
              if (_listening)
                const Text('Listening. Say “I am okay” or “cancel SOS”.'),
              const SizedBox(height: 24),
              SizedBox(
                width: double.infinity,
                height: 64,
                child: FilledButton(
                  onPressed: () => _finish(activate: false),
                  child: const Text("I'm Okay"),
                ),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 64,
                child: OutlinedButton(
                  onPressed: () => _finish(activate: true),
                  child: Text(
                    widget.testMode ? 'Finish safe test' : 'Activate SOS Now',
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
