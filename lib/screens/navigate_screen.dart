import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/scheduler.dart' show SchedulerBinding;

import '../widgets/double_tap_start_region.dart';
import 'clothing_assistant_screen.dart';
import '../services/clothing_colour_service.dart';

import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/detected_object.dart';
import '../models/depth_scene.dart';
import '../models/navigation_decision.dart';
import '../models/app_settings.dart';
import '../models/rgb_frame.dart';
import '../services/camera_service.dart';
import '../services/currency_command_parser.dart';
import '../services/depth/metric_depth_worker.dart';
import '../services/depth/metric_depth.dart';
import '../services/depth/depth_view.dart';
import '../services/depth/depth_diagnostics.dart';
import '../services/segmentation/segmentation_worker.dart';
import '../services/segmentation/segmentation_analysis.dart';
import '../services/environment/environmental_fusion.dart';
import '../services/environment/scene_worker.dart';
import '../services/environment/scene_memory.dart';
import '../services/environment/environmental_language.dart';
import '../services/environment/adaptive_model_schedule.dart';
import '../services/instruction_manager.dart';
import '../services/navigation_service.dart';
import '../services/object_detection_service.dart';
import '../services/path_analysis_service.dart';
import '../services/position_detection_service.dart';
import '../services/scene_announcer.dart';
import '../services/settings_service.dart';
import '../services/speech_capture_service.dart';
import '../services/target_navigation_service.dart';
import '../services/vibration_service.dart';
import '../services/voice_service.dart';
import '../services/voice_command_controller.dart';
import '../widgets/camera_preview_fit.dart';
import '../widgets/depth_debug_overlay.dart';
import '../widgets/detection_overlay.dart';

import '../widgets/settings_scope.dart';
import '../widgets/sos_gesture.dart';
import '../widgets/scanning_header.dart';
import '../widgets/target_status_chip.dart';
import '../widgets/press_and_hold_voice_region.dart';
import '../widgets/voice_search_overlay.dart';
import 'currency_recognition_screen.dart';
import 'familiar_faces_screen.dart';
import 'read_text_screen.dart';

typedef _CapturedDepth = ({
  int id,
  int generation,
  Duration stamp,
  DepthView view,
  MetricDepthMap map,
});

/// Navigate screen - camera-based visual navigation assistance.
///
/// Pipeline per frame:
/// CameraImage -> frame sampling (5 FPS) -> YUV->RGB -> YOLO predict ->
/// DetectedObject -> position analysis -> depth analysis -> path analysis ->
/// navigation decision -> instruction manager -> voice -> UI.
enum _NavState {
  idle('Ready to navigate', 'Press START NAVIGATION'),
  starting('Starting navigation...', 'Preparing camera and model'),
  cameraReady('Camera ready', 'Scanning for objects...'),
  analyzing('Analyzing path', 'Monitoring your surroundings'),
  clear('Monitoring surroundings', 'Monitoring your surroundings'),
  obstacle('Obstacle detected', 'Use the instruction below'),
  danger('Danger - slow down', 'Proceed with extreme caution'),
  stopped('Navigation stopped', 'Press START NAVIGATION');

  const _NavState(this.status, this.instruction);

  final String status;
  final String instruction;
}

class NavigateScreen extends StatefulWidget {
  const NavigateScreen({super.key, @visibleForTesting this.voiceCommand});

  /// Overrides the press-and-hold assistant controller so widget tests can
  /// deliver a recognized transcript without a real microphone.
  @visibleForTesting
  final VoiceCommandController? voiceCommand;

  @override
  State<NavigateScreen> createState() => _NavigateScreenState();
}

class _NavigateScreenState extends State<NavigateScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  // Carousel paging transition: the route keeps these exact timings, and the
  // return-greeting below waits them out too — a shorter wait would let the
  // popped screen's dispose() -> _voice.stop() cut the greeting mid-word.
  static const _kPushDuration = Duration(milliseconds: 800);
  static const _kReverseDuration = Duration(milliseconds: 680);

  _NavState _navState = _NavState.idle;

  /// Set while [_stopNavigation] is tearing the run down.
  ///
  /// Its teardown is asynchronous (camera stream, depth reset), so BACK can be
  /// pressed again mid-flight. Without this guard a second press would start a
  /// second teardown on top of the first.
  bool _isStopping = false;

  /// Cached so dispose() can release the camera without touching BuildContext.
  CameraService? _cameraService;
  bool _voiceGuidance = true;
  DateTime _greetingGuardUntil = DateTime.fromMillisecondsSinceEpoch(0);

  // ------------------------------------------------------------
  // INTRODUCTORY TITLE CARD
  // ------------------------------------------------------------
  //
  // The title card covers the camera rectangle when the screen is opened and
  // again after each STOP NAVIGATION, and fades out to reveal the live
  // preview when START NAVIGATION is pressed.

  bool _showIntroCard = true;
  late final AnimationController _introController;

  String _detectionStatus = '';
  String _detectedObject = 'No objects detected';
  String _inferenceStatus = 'Initializing...';

  // Frame sampling
  Timer? _inferenceTimer;
  bool _inferenceInProgress = false;

  // Guards late in-flight inferences that are still awaiting when the user
  // stops navigation: a finished blob must never flip the UI back into a
  // running state, speak, or refresh results after STOP.
  int _runGeneration = 0;

  CameraImage? _latestCameraImage;
  DateTime? _latestFrameObservedAt;
  int _latestFrameId = 0;
  int _lastConsumedFrameId = -1;

  // Pipeline services (stateful pieces owned by this screen).
  final InstructionManager _instructionManager = InstructionManager();
  final VoiceService _voiceService = VoiceService();

  // Target Object Navigation ("find a chair"). Fed from the same analysed
  // frames as the obstacle pipeline; it only decides what to say about the
  // target and never touches the camera or the model.
  final TargetNavigationService _targetNavigation =
      TargetNavigationService.instance;

  /// Last target session this screen spoke for; a change means a new command
  /// arrived and the routine queue must yield to it.
  int _lastTargetSessionId = 0;

  /// Press-and-hold voice assistant. Owns the hold gesture, the microphone and
  /// the transcript; this screen only routes what was said. Tests may inject a
  /// controller through [NavigateScreen.voiceCommand].
  late final VoiceCommandController _voiceCommand =
      widget.voiceCommand ?? VoiceCommandController();

  /// True while the assistant is acting on the transcript a hold produced.
  bool _commandInFlight = false;
  bool _descriptionsPaused = false;

  /// Guards the one-way transition into Currency Recognition so a repeated
  /// command cannot push two copies of the screen while the first is opening.
  bool _currencyOpening = false;

  ObjectDetectionService? _objectDetectionService;
  NavigationService? _navigationService;
  final MetricDepthWorker _metricWorker = MetricDepthWorker();
  final EnvironmentalFusion _environment = EnvironmentalFusion();
  final AdaptiveModelSchedule _modelSchedule = AdaptiveModelSchedule();
  final SceneWorker _sceneWorker = SceneWorker();
  final SceneMemory _sceneMemory = SceneMemory();
  List<String> _sceneLabels = const [];
  bool _sceneReady = false;
  bool _sceneBusy = false;
  DateTime _lastSceneRequest = DateTime.fromMillisecondsSinceEpoch(0);
  final SegmentationWorker _segmentation = SegmentationWorker();
  bool _segmentationReady = false;
  bool _segmentationBusy = false;
  DateTime _lastSegmentation = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _segmentationObservedAt = DateTime.fromMillisecondsSinceEpoch(0);
  SegmentationSummary? _segmentationSummary;
  final MetricSceneTracker _depthTracks = MetricSceneTracker();
  int _depthGeneration = 0;
  final Stopwatch _depthClock = Stopwatch()..start();
  Duration _captureTick = Duration.zero;
  Duration? _lastAttemptTick;
  Duration? _depthOutage, _lastDepthNotice;
  DepthTiming _timing = DepthTiming();
  DepthDiagnostics _depthStats = DepthDiagnostics();
  CameraController? _captureController;
  bool _suspended = false;
  final Set<String> _pendingSceneKeys = {};
  (bool, bool)? _depthSettings;
  int _latestFrameRotation = 0;
  List<double>? _sensorFov;
  DateTime _lastDepthInit = DateTime.fromMillisecondsSinceEpoch(0);
  bool _depthReady = false;
  int _depthInitFailures = 0;
  int? _lastDepthRotation;
  _CapturedDepth? _latestDepth, _pairedDepth;
  final _motionViews = <(Duration, DepthView)>[];
  bool _depthInFlight = false;
  int? _reservedDepthId;
  Future<void>? _pendingDepth;
  final DepthTiming _workerTiming = DepthTiming();
  DepthView? _segmentationView;
  Completer<void>? _nextCameraFrame;
  String _depthStatusText = 'DEPTH OFF';
  DepthScene? _activeDepthScene;

  // ------------------------------------------------------------
  // SWIPE NAVIGATION (this screen is the main/centre page)
  // ------------------------------------------------------------
  //
  // Swipe LEFT  -> Familiar Faces
  // Swipe RIGHT -> Read Text
  // Both pages pop back here, and Android back returns to Home underneath.

  double _swipeDx = 0;
  bool _swipeNavLocked = false;

  /// True while the navigation process owns this screen.
  ///
  /// Derived from the existing [_navState] rather than a second flag, so it can
  /// never disagree with the state the UI is showing. `starting` counts as
  /// active: the user must not be able to swipe away while the camera and model
  /// are still being prepared, and neither may they during `stopped`'s async
  /// teardown.
  ///
  /// A target search can only run inside a live pipeline, so it is covered here
  /// too; the explicit check keeps that guarantee visible.
  bool get _navigationActive =>
      !(_navState == _NavState.idle || _navState == _NavState.stopped) ||
      _targetNavigation.isActive ||
      _isStopping;

  /// Horizontal paging is only for the carousel. While navigation is running the
  /// user must stay put, so the swipe is rejected and nothing is pushed.
  bool get _horizontalSwipeEnabled => !_navigationActive;

  void _onSwipeStart(DragStartDetails details) {
    _swipeDx = 0;
  }

  void _onSwipeUpdate(DragUpdateDetails details) {
    _swipeDx += details.delta.dx;
  }

  void _onSwipeEnd(DragEndDetails details) {
    // Rejected, not queued: the screen simply does not change and navigation
    // keeps running untouched.
    if (!_horizontalSwipeEnabled) return;
    if (_swipeNavLocked || SosGestureOverlay.sosSwipeActive || !mounted) return;

    final velocity = details.primaryVelocity ?? 0;
    final distance = _swipeDx;

    // Ignore tiny horizontal movements and accidental vertical gestures.
    if (velocity.abs() < 300 && distance.abs() < 80) return;

    final direction = velocity != 0 ? velocity : distance;
    _pushSide(direction < 0);
  }

  /// Opens the page on the chosen side with a subtle horizontal slide.
  /// Locked while a page is up so one swipe can never trigger twice.
  Future<void> _pushSide(bool fromRight) async {
    // Checked again here because this is the only path that actually leaves the
    // screen, and it can be reached from the drag handlers above.
    if (!_horizontalSwipeEnabled) return;
    if (_swipeNavLocked || SosGestureOverlay.sosSwipeActive || !mounted) return;

    final Widget screen = fromRight
        ? const FamiliarFacesScreen()
        : const ReadTextScreen();

    // Reduced Animations collapses the swipe transition to an instant cut. The
    // post-pop delay below is kept regardless, because it exists to let the
    // outgoing screen's TTS teardown finish, not to pace the animation.
    final bool reduceMotion = SettingsScope.of(context).reduceAnimations;
    final Duration pushDuration = reduceMotion ? Duration.zero : _kPushDuration;
    final Duration reverseDuration = reduceMotion
        ? Duration.zero
        : _kReverseDuration;

    _swipeNavLocked = true;
    await Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: pushDuration,
        reverseTransitionDuration: reverseDuration,
        pageBuilder: (context, animation, secondaryAnimation) => screen,
        // Carousel: the screens move together on a single horizontal track, like a
        // photo pager. The incoming screen tracks in from the swipe side while
        // the outgoing screen slides away in the same direction; the same
        // motion plays in reverse when swiping/backing out of the opened screen.
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final side = fromRight ? 1.0 : -1.0;
          return AnimatedBuilder(
            animation: Listenable.merge([animation, secondaryAnimation]),
            child: child,
            builder: (context, child) {
              final t = Curves.easeInOutCubic.transform(animation.value);
              final s = Curves.easeInOutCubic.transform(
                secondaryAnimation.value,
              );
              // Covered route (t=1): slides out opposite to the incoming side.
              // Incoming route (s=0): slides in from the incoming side to rest.
              final dx = side * (1 - t - s);
              return FractionalTranslation(
                translation: Offset(dx, 0),
                child: child,
              );
            },
          );
        },
      ),
    );
    // The pop future resolves the instant the route is popped, but the popped
    // screen is only unmounted (running dispose() -> _voice.stop()) after its
    // exit animation finishes. flutter_tts shares ONE native engine, so that
    // late stop would cut the greeting off mid-word ("nav..."). Hold the swipe
    // lock and announce only after the old screen has fully torn down.
    await Future<void>.delayed(reverseDuration);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    _swipeNavLocked = false;
    if (mounted) _speakNavigationGreeting();
  }

  void _speakNavigationGreeting() {
    // The greeting announces which screen is open. It follows the global
    // voice switch (and the on-screen speaker mute) exactly like Read Text
    // and Familiar Faces, NOT the Navigation/Detection voice sub-toggles.
    if (!_voiceService.enabled) return;
    // Give the greeting the floor briefly so live guidance can't cut it off
    // the instant the screen opens or is returned to.
    _greetingGuardUntil = DateTime.now().add(
      const Duration(milliseconds: 5000),
    );
    _voiceService.speak(
      'Navigation. Navigate safely with real-time obstacle detection '
      'and voice guidance.',
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _applySettings();
    SettingsService.instance.addListener(_applySettings);
    _targetNavigation.addListener(_onTargetNavigationChanged);
    // The controller reports the hold opening and closing, which is exactly when
    // the object announcements must stop and start again.
    _voiceCommand.addListener(_syncSceneVoiceSuppression);
    _initializeObjectDetection();
    _initializeDepthAnalysis();
    _initializeSegmentation();
    _initializeSceneModel();
    _introController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 460),
    )..forward();
    _initVoiceCommands();
    _startAlwaysOnListening();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Pre-warm the camera controller so START NAVIGATION reveals a live
      // preview immediately instead of a frozen black rectangle while the
      // camera wakes up (~1-2s on a cold start).
      unawaited(
        Provider.of<CameraService>(
          context,
          listen: false,
        ).initializeController(),
      );
      // Loading the offline recognizer does not open the microphone and need
      // not wait for camera initialization to finish.
      if (!Platform.environment.containsKey('FLUTTER_TEST')) {
        unawaited(SpeechCaptureService.instance.prepare());
      }
      _speakNavigationGreeting();
    });
  }

  // ------------------------------------------------------------
  // VOICE COMMANDS (press-and-hold + hidden web speech host)
  // ------------------------------------------------------------

  void _initVoiceCommands() {
    // Widget tests have no platform plugins and no native speech stack;
    // the loopback HTTP server for the hidden WebView also leaves timers
    // that fail the test harness. Skip the whole speech bootstrap there.
    if (Platform.environment['FLUTTER_TEST'] != null) return;
    // The hidden Google speech WebView (hosted at the bottom of the body)
    // must be bound to its loopback server once, or its recognizer never
    // becomes ready for a press-and-hold command.
    unawaited(
      SpeechCaptureService.instance.webEngine.start().then((_) {
        if (mounted) setState(() {});
      }),
    );
    // No wake-word or always-on listener here on purpose. Either would own a
    // second speech-recognition session and seize the microphone the instant a
    // hold ended, so the two engines would compete for the same audio.
  }

  /// Applies persisted settings to this screen's live services.
  void _applySettings() {
    final s = SettingsService.instance;
    final selection = (s.depthAnalysisEnabled, s.metricDistanceEnabled);
    if (_depthSettings != null && selection != _depthSettings) {
      _depthGeneration++;
      _latestDepth = null;
      _targetNavigation.clearDepthGuidance();
      if (_voiceService.activeSpeech?.contains('metre') ?? false) {
        _voiceService.stop();
      }
      _depthTracks.reset();
      _activeDepthScene = null;
      _environment.reset();
      _voiceService.clearSpeechQueue();
      _navigationService?.reset();
      _syncSceneVoiceSuppression();
      _objectDetectionService?.setResults([]);
    }
    _depthSettings = selection;
    // Navigation/Detection voice toggles gate LIVE obstacle guidance only.
    // The global Voice Guidance / Global Voice Mute combination is enforced
    // centrally by VoiceService, so it is deliberately NOT duplicated here.
    _voiceGuidance = s.navigationVoiceEnabled && s.detectionVoiceEnabled;
    setState(() {});
    // Feature intent only ("navigation wants to speak"), never the global
    // mute, so this screen cannot re-enable what the user turned off.
    _voiceService.setEnabled(true);
    final ods = _objectDetectionService;
    if (ods != null) {
      ods.confidenceThreshold = s.detectionConfidenceThreshold;
    }
    // Guidance Frequency (1.5/3/6 s) and Announcement Frequency (2/3/5/8 s) both
    // mean "don't interrupt faster than this", so the effective cooldown is the
    // more restrictive of the two. See [InstructionManager] for the rationale.
    final Duration guidanceCooldown;
    switch (s.guidanceMode) {
      case GuidanceMode.moreFrequent:
        guidanceCooldown = const Duration(milliseconds: 1500);
        break;
      case GuidanceMode.balanced:
        guidanceCooldown = const Duration(milliseconds: 3000);
        break;
      case GuidanceMode.minimal:
        guidanceCooldown = const Duration(milliseconds: 6000);
        break;
    }
    final Duration announcementCooldown = Duration(
      seconds: s.announcementCooldownSeconds,
    );
    _instructionManager.repeatCooldown = guidanceCooldown > announcementCooldown
        ? guidanceCooldown
        : announcementCooldown;
    _instructionManager.repeatEnabled = s.repeatInstruction;
    _depthStatusText = _depthStatusLabel();
  }

  /// Status text for the DEPTH chip over the camera preview.
  String _depthStatusLabel() {
    if (!SettingsService.instance.depthAnalysisEnabled) return 'DEPTH OFF';
    if (_currentDepth != null) return 'DEPTH ACTIVE';
    if (_navState == _NavState.idle || _navState == _NavState.stopped) {
      return _depthReady ? 'DEPTH READY' : 'DEPTH UNAVAILABLE';
    }
    if (_lastAttemptTick == null && _metricWorker.lastStatus == 'loading') {
      return 'DEPTH LOADING';
    }
    return 'DEPTH UNAVAILABLE';
  }

  /// Accent color for the DEPTH chip.
  Color get _depthStatusColor {
    switch (_depthStatusText) {
      case 'DEPTH ACTIVE':
        return const Color(0xFF198754);
      case 'DEPTH LOADING':
        return const Color(0xFF175CD3);
      case 'DEPTH OFF':
        return const Color(0xFF475467);
      default:
        return const Color(0xFFE8590C);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SettingsService.instance.removeListener(_applySettings);
    _targetNavigation.removeListener(_onTargetNavigationChanged);
    _voiceCommand.removeListener(_syncSceneVoiceSuppression);
    // The screen that owns the voice channel goes away with its target.
    _targetNavigation.setPipelineActive(false);
    _targetNavigation.drainMessages();
    // The hold gesture must not outlive the screen, and neither may the
    // microphone it opened.
    _voiceCommand.dispose();
    // Invalidate in-flight work before releasing anything, so a frame that
    // returns after the screen is gone cannot speak, vibrate, or revive the
    // pipeline. The PopScope above normally guarantees the route cannot be
    // disposed while a run is live; this is the backstop for any other removal.
    _runGeneration++;
    _latestDepth = null;
    _metricWorker.dispose();
    _segmentation.dispose();
    _sceneWorker.dispose();
    _sceneMemory.reset();
    _environment.reset();
    _depthTracks.reset();
    _inferenceTimer?.cancel();
    unawaited(_cameraService?.stopImageStream());
    _objectDetectionService?.stop();
    _introController.dispose();
    _instructionManager.reset();
    _voiceService.stop();
    super.dispose();
  }

  // ------------------------------------------------------------
  // TARGET OBJECT NAVIGATION
  // ------------------------------------------------------------
  //
  // "Find a chair" arrives by press-and-hold (or typed); this screen is the
  // only place that owns the voice channel, so it speaks the target lines and
  // repaints the small status chip over the preview.

  void _onTargetNavigationChanged() {
    if (!mounted) return;
    // Starting or ending a target run changes who owns the voice channel, so the
    // object announcements follow it.
    _syncSceneVoiceSuppression();
    // An explicit command outranks whatever the environment had queued, so the
    // answer to "find a chair" is the first thing heard.
    final int session = _targetNavigation.sessionId;
    if (session != _lastTargetSessionId) {
      _lastTargetSessionId = session;
      _voiceService.clearSpeechQueue();
    }
    // Live guidance obeys the same switches as obstacle guidance; the global
    // mute is already folded into `_voiceService.enabled`.
    if (_voiceGuidance && _voiceService.enabled) {
      for (final String message in _targetNavigation.drainMessages()) {
        // Queued, never interrupting: a target update waits for the sentence
        // before it instead of cutting it off. A refusal here means the
        // sentence is blank or already spoken, and there is deliberately no
        // fallback to speak() -- that path interrupts whatever is playing and
        // would reintroduce overlapping speech.
        _voiceService.enqueueSpeech(
          message,
          priority: 30,
          expiresAt: DateTime.now().add(const Duration(seconds: 2)),
        );
      }
    } else {
      _targetNavigation.drainMessages();
    }
    setState(() {});
  }

  // ------------------------------------------------------------
  // PRESS-AND-HOLD VOICE ASSISTANT
  // ------------------------------------------------------------
  //
  // The microphone belongs to the one session in the app. Press-and-hold is a
  // deliberate gesture, so nothing runs in the background between holds: the
  // recognizer is opened on press and closed on release.

  /// True from the moment a hold is recognized until the command it produced has
  /// been dealt with, and for the whole of a target search.
  ///
  /// The microphone owns the floor during a hold, and once a target is being
  /// tracked its guidance is the only thing the user needs to hear, so the
  /// generic object sentences stay out of the way until it is reached or
  /// cancelled.
  bool get _sceneAnnouncementsSuppressed =>
      _voiceCommand.isHolding ||
      _commandInFlight ||
      _targetNavigation.isActive ||
      _descriptionsPaused;

  /// The one place the detected-object voice is switched off.
  ///
  /// Kept as a single method because the rule has to hold no matter what starts
  /// or stops the hold. Target navigation keeps the generic object sentences
  /// suppressed for its whole run, which is what keeps its guidance audible.
  void _syncSceneVoiceSuppression() {
    // Nullable until the first frame resolves it from Provider.
    _navigationService?.sceneVoiceMuted = _sceneAnnouncementsSuppressed;
  }

  /// Routes hold transcripts from the moment the screen opens.
  ///
  /// The assistant is part of the main UI, not of a navigation run: currency
  /// commands must work before Start Navigation is ever pressed, so the
  /// callbacks stay registered for the whole life of the screen.
  void _startAlwaysOnListening() {
    _voiceCommand
      ..onCommand = _onVoiceCommand
      ..onFailure = _onVoiceCommandFailure;
  }

  // ------------------------------------------------------------
  // INITIALIZE OBJECT DETECTION
  // ------------------------------------------------------------

  Future<void> _initializeObjectDetection() async {
    print('NAVIGATE_INIT_OBJECT_DETECTION_START');

    _objectDetectionService = Provider.of<ObjectDetectionService>(
      context,
      listen: false,
    );
    _navigationService = Provider.of<NavigationService>(context, listen: false);
    // Cached rather than looked up during teardown: dispose() must not touch
    // BuildContext, and stopNavigation() runs after async gaps.
    _cameraService = Provider.of<CameraService>(context, listen: false);
    // A hold cannot have started yet, but the run's initial state still has to
    // be applied to the freshly resolved service.
    _syncSceneVoiceSuppression();

    if (_objectDetectionService == null || _navigationService == null) {
      print('NAVIGATE_INIT_SERVICES_MISSING');
      return;
    }

    // Apply the persisted Detection sensitivity to the YOLO confidence
    // threshold before the model processes any frame.
    _objectDetectionService!.confidenceThreshold =
        SettingsService.instance.detectionConfidenceThreshold;

    if (!mounted) return;
    setState(() {
      _inferenceStatus = 'Loading YOLO26n model...';
    });

    final bool success = await _objectDetectionService!.initialize();
    print('NAVIGATE_INIT_OBJECT_DETECTION_COMPLETE: success=$success');

    if (!mounted) return;
    setState(() {
      _inferenceStatus = success
          ? 'YOLO26n loaded'
          : 'Model load failed: ${_objectDetectionService!.errorMessage}';
    });
  }

  // ------------------------------------------------------------
  // INITIALIZE DEPTH ANALYSIS
  // ------------------------------------------------------------

  Future<void> _initializeDepthAnalysis() async {
    print('NAVIGATE_INIT_DEPTH_START');
    if (!SettingsService.instance.depthAnalysisEnabled) return;
    _lastDepthInit = DateTime.now();

    // The neural interpreter initializes on its own isolate. Detection can
    // continue while it loads; no geometric engine is presented as a model.
    final bool ok = await _metricWorker.initialize();
    print('NAVIGATE_INIT_DEPTH_COMPLETE: success=$ok');
    if (!mounted) return;
    setState(() {
      _depthReady = ok;
      _depthInitFailures = ok ? 0 : (_depthInitFailures + 1).clamp(0, 4);
      _depthStatusText = _depthStatusLabel();
    });
  }

  Future<void> _initializeSegmentation() async {
    final ready = await _segmentation.initialize();
    if (!mounted) return;
    setState(() => _segmentationReady = ready);
  }

  Future<void> _initializeSceneModel() async {
    bool ready = false;
    try {
      final labels = await rootBundle.loadString(
        'assets/ml/places365_labels.txt',
      );
      _sceneLabels = labels
          .trim()
          .split('\n')
          .map(
            (line) => line
                .trim()
                .split(RegExp(r'\s+'))
                .first
                .substring(3)
                .replaceAll('_', ' '),
          )
          .toList();
      if (_sceneLabels.length == 365) ready = await _sceneWorker.initialize();
    } catch (_) {
      ready = false;
    }
    if (!mounted) return;
    setState(() => _sceneReady = ready);
  }

  // ------------------------------------------------------------
  // START NAVIGATION
  // ------------------------------------------------------------

  /// Hides the introductory title card with a smooth fade + scale-down so the
  /// live camera preview is revealed beneath it. Guarded so a later
  /// [_presentIntroCard] during the fade-out is never cancelled afterwards.
  void _dismissIntroCard() {
    if (!_showIntroCard) return;
    // The card is removed in whenComplete, so the fade is load-bearing: it must
    // still run (or be skipped outright) for the camera to be revealed. Reduced
    // animations therefore skip the fade instead of muting its ticker.
    if (!SettingsScope.of(context).animationsEnabled) {
      setState(() => _showIntroCard = false);
      return;
    }
    _introController.reverse().whenComplete(() {
      // Only remove the card if no new appearance started while fading out.
      if (mounted && _showIntroCard) {
        setState(() => _showIntroCard = false);
      }
    });
  }

  /// Brings the introductory title card back (e.g. after STOP NAVIGATION)
  /// using the same fade + scale entrance as when the screen opens.
  void _presentIntroCard() {
    if (_showIntroCard) {
      _introController.forward();
      return;
    }
    setState(() => _showIntroCard = true);
    _introController.forward();
  }

  Future<void> _startNavigation() async {
    print('NAVIGATE_START_PRESSED');
    if (_navState != _NavState.idle && _navState != _NavState.stopped) return;
    // A previous teardown is still releasing the camera. Starting now would
    // race it and can leave two image streams behind.
    if (_isStopping) return;
    _dismissIntroCard();

    setState(() => _navState = _NavState.starting);
    _runGeneration++;
    _latestDepth = null;
    _depthTracks.reset();
    _pendingSceneKeys.clear();
    _environment.reset();
    _sceneMemory.reset();
    _modelSchedule.reset();
    _descriptionsPaused = false;
    _segmentationSummary = null;

    // 1. Ensure camera is initialized (single controller).
    final CameraService cameraService = Provider.of<CameraService>(
      context,
      listen: false,
    );

    if (!cameraService.isInitialized) {
      final bool ok = await cameraService.initializeController();
      if (!ok || !mounted) {
        _showError(
          'Camera could not be started: ${cameraService.errorMessage}',
        );
        setState(() => _navState = _NavState.idle);
        return;
      }
    }

    if (!mounted) return;

    if (!cameraService.isRearFacing) {
      if (!await cameraService.flipCamera() || !cameraService.isRearFacing) {
        if (mounted) {
          _showError('Rear camera unavailable for navigation.');
          setState(() => _navState = _NavState.idle);
        }
        return;
      }
      if (!mounted) return;
    }
    _sensorFov = null;
    final opticsSession = _runGeneration;
    const optics = MethodChannel('visionpath/cameraOptics');
    unawaited(
      optics
          .invokeListMethod<double>(
            'sensorFov',
            cameraService.controller?.description.name,
          )
          .then((v) {
            if (mounted &&
                opticsSession == _runGeneration &&
                v != null &&
                v.length == 2 &&
                v.every((n) => n.isFinite && n > 0)) {
              _sensorFov = v;
            }
          })
          .catchError((Object _) {}),
    );

    // 2. Attach the navigation frame callback BEFORE starting the stream so a
    //    frame can never arrive without a receiver.
    cameraService.setOnFrameAvailable(_onNavigateFrame);
    print('CAMERA_STREAM_START');
    final bool streamStarted = await cameraService.startImageStream();
    print('CAMERA_STREAM_STARTED: $streamStarted');
    if (!streamStarted) {
      _showError('Image stream failed: ${cameraService.errorMessage}');
      setState(() => _navState = _NavState.idle);
      return;
    }

    if (!mounted) return;

    // 3. Reset per-run pipeline state.
    _instructionManager.reset();
    _timing = DepthTiming();
    _depthStats = DepthDiagnostics();
    _depthOutage = null;
    _lastDepthNotice = null;
    _lastAttemptTick = null;
    cameraService.monitorScannerFrames();
    _latestCameraImage = null;
    // A new run starts from a clean scene: no pending announcement and no
    // object history carried over from the previous run.
    _navigationService?.reset();
    // Nothing from a previous run may still be waiting to be spoken.
    _voiceService.clearSpeechQueue();
    // A target request only makes sense while frames are being analysed.
    _targetNavigation.setPipelineActive(true, runId: _runGeneration);
    // "Find a chair" has to work out loud, with no button: the microphone
    // reopens by itself for as long as this run lasts. The main screen also
    // listens for currency commands when idle; keep callbacks active.
    _startAlwaysOnListening();

    setState(() {
      _navState = _NavState.cameraReady;
      _detectionStatus = '';
      _detectedObject = 'No objects detected';
      _activeDepthScene = null;
      _depthStatusText = _depthStatusLabel();
    });

    // 4. Begin the 5 FPS sampling loop with single-flight inference.
    _startInferenceLoop();
    print('NAVIGATE_INFERENCE_LOOP_STARTED');
  }

  // ------------------------------------------------------------
  // NAVIGATE FRAME CALLBACK
  // ------------------------------------------------------------

  int _rotation(CameraService camera) {
    final device = switch (camera.controller?.value.deviceOrientation) {
      DeviceOrientation.landscapeLeft => 1,
      DeviceOrientation.portraitDown => 2,
      DeviceOrientation.landscapeRight => 3,
      _ => 0,
    };
    return (camera.imageRotationQuarterTurns - device) % 4;
  }

  double? _verticalFov(CameraImage image, int rotation) {
    final sensor = _sensorFov;
    if (sensor == null) return null;
    final aspect = image.width / image.height;
    final h = sensor[0] / aspect < sensor[1] ? sensor[0] / aspect : sensor[1];
    return rotation.isOdd ? h * aspect : h;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final suspended = state != AppLifecycleState.resumed;
    if (suspended == _suspended) return;
    _suspended = suspended;
    _depthGeneration++;
    _latestDepth = null;
    _depthTracks.reset();
    _latestCameraImage = null;
    _activeDepthScene = null;
    _depthOutage = null;
    _lastAttemptTick = null;
    if (suspended &&
        _inferenceTimer?.isActive == true &&
        ModalRoute.of(context)?.isCurrent == true) {
      unawaited(_cameraService?.stopImageStream());
    }
    if (!suspended &&
        _inferenceTimer?.isActive == true &&
        ModalRoute.of(context)?.isCurrent == true) {
      final camera = _cameraService;
      if (camera != null) {
        camera.setOnFrameAvailable(_onNavigateFrame);
        unawaited(
          camera.startImageStream().then((started) {
            if (mounted &&
                started &&
                !_suspended &&
                _inferenceTimer?.isActive == true) {
              camera.monitorScannerFrames();
            }
          }),
        );
      }
    }
  }

  _CapturedDepth? get _currentDepth {
    final sample = _latestDepth;
    if (sample == null ||
        sample.generation != _depthGeneration ||
        _suspended ||
        sample.view.turns != _latestFrameRotation ||
        _depthClock.elapsed - sample.stamp >
            _modelSchedule.depthInterval + _workerTiming.maxAge ||
        _navState == _NavState.stopped ||
        _navState == _NavState.idle)
      return null;
    return sample;
  }

  String get _missingMapReason {
    final sample = _latestDepth;
    if (sample != null) {
      if (sample.generation != _depthGeneration ||
          sample.view.turns != _latestFrameRotation) {
        return 'frameMismatch';
      }
      return 'staleMap';
    }
    if (_metricWorker.lastStatus == 'mapReady') {
      return _lastAttemptTick == null ? 'awaitingFrame' : 'noCurrentMap';
    }
    return _metricWorker.lastStatus;
  }

  Future<void> _observeDepth(
    CameraImage image,
    Duration stamp,
    int id,
    int rotation, {
    bool immediate = false,
  }) async {
    if (_depthInFlight ||
        !_depthReady ||
        !SettingsService.instance.depthAnalysisEnabled ||
        !immediate &&
            _lastAttemptTick != null &&
            stamp - _lastAttemptTick! < _modelSchedule.depthInterval)
      return;
    final generation = _depthGeneration, run = _runGeneration;
    _depthInFlight = true;
    if (_lastAttemptTick == null || stamp > _lastAttemptTick!)
      _lastAttemptTick = stamp;
    try {
      final view = DepthView.capture(image, rotation);
      if (view == null) return;
      final map = await _metricWorker.inferCamera(image, rotation);
      if (!mounted ||
          run != _runGeneration ||
          generation != _depthGeneration ||
          _suspended ||
          rotation != _latestFrameRotation)
        return;
      _depthReady = _metricWorker.available;
      final age = _depthClock.elapsed - stamp;
      _workerTiming.observe(age);
      final reason = _metricWorker.lastStatus;
      if (kDebugMode)
        _depthStats.inference(map, _metricWorker.lastInvoke, reason, stamp);
      if (map != null && !_outside(view)) {
        final sample = (
          id: id,
          generation: generation,
          stamp: stamp,
          view: view,
          map: map,
        );
        if (age <= _workerTiming.maxAge &&
            (_latestDepth == null || id >= _latestDepth!.id))
          _latestDepth = sample;
        if (id == _lastConsumedFrameId) _pairedDepth = sample;
      } else if (reason == 'poorExposure' ||
          reason == 'lowTexture' ||
          _outside(view)) {
        if (_latestDepth == null || id >= _latestDepth!.id) _latestDepth = null;
      }
      final status = _depthStatusLabel();
      if (status != _depthStatusText) setState(() => _depthStatusText = status);
    } finally {
      _depthInFlight = false;
    }
  }

  Future<void> _pairDetectorFrame(
    CameraImage image,
    Duration stamp,
    int id,
    int rotation,
  ) async {
    if (!_depthReady ||
        !SettingsService.instance.depthAnalysisEnabled ||
        _pairedDepth?.id == id)
      return;
    final generation = _depthGeneration, run = _runGeneration;
    _reservedDepthId = id;
    try {
      await _pendingDepth;
      if (!mounted ||
          _suspended ||
          generation != _depthGeneration ||
          run != _runGeneration ||
          _pairedDepth?.id == id ||
          _depthClock.elapsed - stamp > _timing.maxAge)
        return;
      final pending = _observeDepth(
        image,
        stamp,
        id,
        rotation,
        immediate: true,
      );
      _pendingDepth = pending;
      await pending;
    } finally {
      if (_reservedDepthId == id) _reservedDepthId = null;
    }
  }

  bool _outside(DepthView view) =>
      (_segmentationSummary?.outdoorFraction ?? 0) > .5 &&
      DateTime.now().difference(_segmentationObservedAt) <=
          _modelSchedule.segmentationInterval + const Duration(seconds: 2) &&
      _segmentationView?.agrees(view) == true;

  void _onNavigateFrame(CameraImage image) {
    if (_cameraService == null || _suspended) return;
    if (!identical(_captureController, _cameraService!.controller)) {
      _captureController = _cameraService!.controller;
      _depthGeneration++;
      _latestDepth = null;
      _depthTracks.reset();
      _lastAttemptTick = null;
    }
    _captureTick = _depthClock.elapsed;
    _latestFrameRotation = _rotation(_cameraService!);
    _latestCameraImage = image;
    _latestFrameObservedAt = DateTime.now();
    _latestFrameId++;
    if (_inferenceInProgress && SettingsService.instance.depthAnalysisEnabled) {
      final view = DepthView.capture(image, _latestFrameRotation);
      if (view != null) {
        _motionViews.add((_captureTick, view));
        if (_motionViews.length > 12) _motionViews.removeAt(0);
      }
    }
    if (!_depthInFlight && _reservedDepthId == null) {
      _pendingDepth = _observeDepth(
        image,
        _captureTick,
        _latestFrameId,
        _latestFrameRotation,
      );
    }
    _nextCameraFrame?.complete();
    _nextCameraFrame = null;
  }

  // ------------------------------------------------------------
  // INFERENCE LOOP (frame sampling ~5 FPS, single-flight)
  // ------------------------------------------------------------

  void _startInferenceLoop() {
    _inferenceTimer?.cancel();

    _inferenceTimer = Timer.periodic(const Duration(milliseconds: 200), (
      timer,
    ) {
      if (_navState == _NavState.stopped ||
          _navState == _NavState.idle ||
          !mounted) {
        timer.cancel();
        return;
      }

      if (_depthStatusText == 'DEPTH ACTIVE' && _currentDepth == null) {
        setState(() {
          _depthStatusText = _depthStatusLabel();
          _activeDepthScene = null;
        });
      }
      // Never overlap inference calls.
      if (_inferenceInProgress || _suspended) {
        return;
      }

      final CameraImage? image = _latestCameraImage;
      final DateTime? observedAt = _latestFrameObservedAt;
      final int frameId = _latestFrameId;
      if (observedAt != null &&
          _depthClock.elapsed - _captureTick > _timing.maxAge) {
        if (_activeDepthScene != null || _pendingSceneKeys.isNotEmpty) {
          _depthTracks.reset();
          _objectDetectionService?.setResults([]);
          for (final key in _pendingSceneKeys) {
            _voiceService.removePendingSpeech(key);
          }
          _pendingSceneKeys.clear();
          setState(() {
            _activeDepthScene = null;
            _depthStatusText = _depthStatusLabel();
            _navState = _NavState.analyzing;
          });
        }
        return;
      }
      if (image == null ||
          observedAt == null ||
          frameId == _lastConsumedFrameId) {
        return;
      }

      _pairedDepth = _latestDepth?.id == frameId ? _latestDepth : null;
      _lastConsumedFrameId = frameId;
      _motionViews.clear();
      _inferenceInProgress = true;
      _runInference(image, observedAt, frameId).whenComplete(() {
        _inferenceInProgress = false;
      });
    });
  }

  // ------------------------------------------------------------
  // INFERENCE PIPELINE
  // ------------------------------------------------------------

  Future<void> _runInference(
    CameraImage image,
    DateTime frameObservedAt,
    int frameId,
  ) async {
    final ObjectDetectionService? ods = _objectDetectionService;
    final NavigationService? nav = _navigationService;
    final cameraService = _cameraService;
    if (cameraService == null || ods == null || nav == null || !mounted) return;

    final rotation = _latestFrameRotation;
    if (rotation != _rotation(cameraService)) return;
    if (_lastDepthRotation != null && _lastDepthRotation != rotation) {
      _activeDepthScene = null;
      _voiceService.clearSpeechQueue();
      _depthTracks.reset();
      _environment.reset();
      _sceneMemory.reset();
      _segmentationSummary = null;
    }
    _lastDepthRotation = rotation;

    // Capture the run this inference belongs to; results are dropped when
    // the user starts/stops navigation while the awaits are in flight.
    final int run = _runGeneration;
    bool stale() =>
        !mounted ||
        run != _runGeneration ||
        _navState == _NavState.stopped ||
        _navState == _NavState.idle;

    // Transition CAMERA_READY -> ANALYZING on the first processed frame.
    if (_navState == _NavState.cameraReady) {
      setState(() => _navState = _NavState.analyzing);
    }

    final settings = SettingsService.instance;
    final depthGeneration = _depthGeneration;
    final captured = _captureTick;
    final sourceView = settings.depthAnalysisEnabled
        ? DepthView.capture(image, rotation)
        : null;
    final pairRequest = _pairDetectorFrame(image, captured, frameId, rotation);
    RgbFrame? pairedFrame;
    List<DetectedObject> detections;
    final detectorWatch = Stopwatch()..start();
    try {
      // CameraImage -> YOLO predict -> DetectedObject
      detections = await ods.detectCameraImage(
        image,
        inputRotationQuarterTurns: rotation,
        publish: false,
        onRgbReady: (rgb) {
          if (stale() || depthGeneration != _depthGeneration || _suspended) {
            return;
          }
          pairedFrame = rgb;
        },
      );
      _modelSchedule.observeDetector(detectorWatch.elapsed);
    } catch (e, stack) {
      print('NAVIGATE_INFERENCE_ERROR: $e');
      print('NAVIGATE_INFERENCE_STACK: $stack');
      return;
    }

    final detectorTime = detectorWatch.elapsed;
    await pairRequest;
    if (!mounted ||
        stale() ||
        depthGeneration != _depthGeneration ||
        _suspended ||
        rotation != _rotation(cameraService)) {
      if (kDebugMode) _depthStats.reject('frameMismatch');
      return;
    }

    // Confidence filtering already applied via predict's confidenceThreshold.

    // Position analysis (LEFT / CENTER / RIGHT) - model independent.
    final PositionDetectionService positionService =
        Provider.of<PositionDetectionService>(context, listen: false);
    detections = positionService.analyze(detections);

    // Sample only the upright frame used by this YOLO inference.
    final frame = pairedFrame;

    if (settings.depthAnalysisEnabled &&
        !_depthReady &&
        DateTime.now().difference(_lastDepthInit) >
            Duration(seconds: 4 << _depthInitFailures)) {
      unawaited(_initializeDepthAnalysis());
    }
    // Native prediction can occupy Android's platform thread. CameraX then
    // delivers the next frame just after the YOLO method-channel reply. Give
    // that frame a chance to arrive before judging a delayed result as motion.
    final before = _depthClock.elapsed;
    _timing.observe(before - captured);
    if (_currentDepth != null &&
        before - captured < _timing.maxAge &&
        before - captured >= const Duration(milliseconds: 180) &&
        (frameId == _latestFrameId ||
            before - _captureTick > const Duration(milliseconds: 220))) {
      final next = _nextCameraFrame ??= Completer<void>();
      final remaining = _timing.maxAge - (before - captured);
      await next.future.timeout(
        remaining < const Duration(milliseconds: 300)
            ? remaining
            : const Duration(milliseconds: 300),
        onTimeout: () {},
      );
      if (stale() ||
          _suspended ||
          depthGeneration != _depthGeneration ||
          rotation != _rotation(cameraService))
        return;
    }
    // A camera callback can deliver newer YUV while its depth invocation is
    // still running. Join that invocation when the cached map is too old;
    // a slow YOLO reply must not continually sample the preceding map.
    final candidate = _currentDepth;
    final latestImage = _latestCameraImage;
    final refreshAt = _depthClock.elapsed;
    if (!_depthInFlight &&
        candidate != null &&
        latestImage != null &&
        _latestFrameId > candidate.id &&
        _latestFrameRotation == rotation &&
        refreshAt - candidate.stamp > const Duration(milliseconds: 180) &&
        refreshAt - _captureTick < const Duration(milliseconds: 180) &&
        refreshAt - captured + _metricWorker.lastInvoke < _timing.maxAge) {
      // Native YOLO can return between scheduled depth samples. Measure the
      // latest available exposure while its object positions can still match.
      _pendingDepth = _observeDepth(
        latestImage,
        _captureTick,
        _latestFrameId,
        rotation,
        immediate: true,
      );
    }
    if (_depthInFlight &&
        (candidate == null ||
            _depthClock.elapsed - candidate.stamp >
                const Duration(milliseconds: 180))) {
      await _pendingDepth?.timeout(_workerTiming.maxAge, onTimeout: () {});
      if (stale() ||
          _suspended ||
          depthGeneration != _depthGeneration ||
          rotation != _rotation(cameraService))
        return;
    }
    final nowTick = _depthClock.elapsed;
    final age = nowTick - captured;
    final latest = _latestCameraImage;
    final recentCamera =
        nowTick - _captureTick < const Duration(milliseconds: 300);
    final liveView = frameId == _latestFrameId
        ? sourceView
        : latest != null && recentCamera
        ? DepthView.capture(latest, _latestFrameRotation)
        : null;
    final needsMotionCheck = age.inMilliseconds >= 180;
    final fresh =
        !age.isNegative &&
        age <= _timing.maxAge &&
        (!needsMotionCheck ||
            (frameId != _latestFrameId &&
                sourceView != null &&
                liveView != null &&
                sourceView.sameGeometry(liveView)));
    final freshnessReason = sourceView == null
        ? 'noSourceView'
        : latest == null
        ? 'noCameraFrame'
        : frameId == _latestFrameId
        ? 'sameFrame'
        : !recentCamera
        ? 'cameraDeliveryGap'
        : 'viewGeometry';
    final latestDepth = _currentDepth;
    final pair = _pairedDepth;
    // Prefer the exact observation when it is still current at display time.
    final usePair =
        latestDepth != null &&
        pair != null &&
        pair.id == frameId &&
        pair.generation == _depthGeneration &&
        age <= _timing.maxAge &&
        (age.inMilliseconds < 180 ||
            fresh &&
                pair.view.hasStableRegion(liveView) &&
                detections.every(
                  (o) => pair.view.agrees(liveView, o.boundingBox, true),
                ));
    final snapshot = usePair ? pair : latestDepth;
    final outdoors = sourceView != null && _outside(sourceView);
    final mapView = snapshot?.view;
    final mapAge = snapshot == null ? Duration.zero : nowTick - snapshot.stamp;
    final mapCurrent =
        snapshot != null &&
        (usePair || mapAge <= _workerTiming.maxAge) &&
        (mapAge.inMilliseconds < 180 ||
            recentCamera && mapView!.hasStableRegion(liveView));
    final map = mapCurrent && !outdoors ? snapshot.map : null;
    final depthStamp = DateTime.fromMicrosecondsSinceEpoch(
      snapshot?.stamp.inMicroseconds ?? captured.inMicroseconds,
      isUtc: true,
    );
    final DepthScene? scene;
    if (map != null && snapshot != null) {
      DepthView? midway;
      if (snapshot.id > frameId && detections.isNotEmpty) {
        final midpoint = captured + (snapshot.stamp - captured) ~/ 2;
        var closest = snapshot.stamp - captured;
        for (final (tick, view) in _motionViews) {
          final difference = (midpoint - tick).abs();
          if (tick > captured &&
              tick < snapshot.stamp &&
              difference < closest) {
            midway = view;
            closest = difference;
          }
        }
      }
      scene = _depthTracks.analyze(
        map,
        detections,
        depthStamp,
        view: mapView,
        detectionView: snapshot.id == frameId ? null : sourceView,
        midwayView: midway,
        allowObjects:
            age <= _timing.maxAge &&
            (snapshot.id == frameId || sourceView != null),
        liveView: mapAge.inMilliseconds >= 180 ? liveView : null,
        retention: _timing.retention,
        reject: kDebugMode ? _depthStats.reject : null,
        metric: settings.metricDistanceEnabled,
        sensitivity: settings.obstacleSensitivity,
        cameraHeight: settings.cameraHeightMeters,
        pitchDegrees: settings.cameraPitchDegrees,
        verticalTanHalfFov: _verticalFov(image, rotation),
      );
      detections = scene.enrichedObjects;
    } else {
      scene = null;
      if (outdoors ||
          !fresh ||
          !settings.depthAnalysisEnabled ||
          frame == null ||
          sourceView == null ||
          !{
            'mapReady',
            'workerWatchdog',
            'workerBusy',
            'inferenceError',
            'flatMap',
            'workerError',
          }.contains(_metricWorker.lastStatus)) {
        _depthTracks.reset();
      } else {
        detections = _depthTracks.between(
          detections,
          DateTime.fromMicrosecondsSinceEpoch(
            nowTick.inMicroseconds,
            isUtc: true,
          ),
          settings.metricDistanceEnabled,
          view: liveView,
          retention: _timing.retention,
          reject: kDebugMode ? _depthStats.reject : null,
        );
      }
    }

    // YOLO labels describe the detector exposure. Preserve the actual metric
    // measurement at that exposure when the newer view cannot confirm the
    // object's current position. This is a timestamped observation only:
    // it cannot steer, trigger a proximity warning or seed retained tracks.
    if (settings.metricDistanceEnabled &&
        latestDepth != null &&
        !outdoors &&
        pair != null &&
        pair.generation == depthGeneration &&
        pair.id == frameId &&
        age <= _timing.maxAge &&
        age <= const Duration(milliseconds: 1500)) {
      for (var i = 0; i < detections.length; i++) {
        final obj = detections[i];
        if (obj.hasDistance ||
            obj.proximity != null ||
            obj.className == 'obstacle')
          continue;
        final observed = pair.map.atDetection(
          obj,
          captured,
          _verticalFov(image, rotation),
        );
        if (observed != null) detections[i] = observed;
      }
    }

    if (settings.depthAnalysisEnabled && settings.metricDistanceEnabled) {
      detections = detections
          .map((o) => o.hasDistance ? o : o.copyWith(distanceUnavailable: true))
          .toList();
    }

    final status = !settings.depthAnalysisEnabled
        ? 'disabled'
        : outdoors
        ? 'outdoor'
        : snapshot == null
        ? _missingMapReason
        : map == null
        ? (mapAge > _workerTiming.maxAge
              ? 'staleMap'
              : !recentCamera
              ? 'cameraDeliveryGap'
              : 'sceneMotion')
        : 'mapReady';
    final displayScene = scene;
    if (kDebugMode && settings.depthAnalysisEnabled) {
      if (map == null) _depthStats.reject(status);
      if (!fresh)
        _depthStats.reject(
          age > _timing.maxAge ? 'oldDetection' : freshnessReason,
        );
      final side = frame == null
          ? 1
          : (frame.width > frame.height ? frame.width : frame.height);
      _depthStats.frame(
        now: nowTick,
        sourceId: frameId,
        cameraFrames: cameraService.framesReceived,
        stamp: captured,
        age: age,
        detector: detectorTime,
        attempted: false,
        invoke: _metricWorker.lastInvoke,
        produced: null,
        status: status,
        workerStatus: _metricWorker.lastStatus,
        active: _currentDepth != null,
        cameraAge: nowTick - _captureTick,
        metricEnabled: settings.metricDistanceEnabled,
        objects: detections,
        cols: (224 * (frame?.width ?? 0) / side).round(),
        rows: (224 * (frame?.height ?? 0) / side).round(),
      );
    }

    if (frame != null &&
        _sceneReady &&
        !_sceneBusy &&
        !_segmentationBusy &&
        DateTime.now().difference(_lastSceneRequest) >=
            _modelSchedule.sceneInterval) {
      _sceneBusy = true;
      final modelWatch = Stopwatch()..start();
      _lastSceneRequest = DateTime.now();
      unawaited(
        _sceneWorker
            .infer(frame)
            .then((prediction) {
              if (stale() || _rotation(cameraService) != rotation) return;
              if (prediction == null) {
                _sceneReady = false;
                _sceneMemory.reset();
              } else {
                final confirmed = _sceneMemory.update(
                  prediction,
                  _sceneLabels,
                  frameObservedAt,
                  DateTime.now(),
                );
                if (confirmed != null)
                  debugPrint(
                    'SCENE: ${confirmed.label} confidence=${confirmed.confidence}',
                  );
              }
            })
            .whenComplete(() {
              _modelSchedule.observeOptional(modelWatch.elapsed);
              _sceneBusy = false;
            }),
      );
    }

    if (frame != null &&
        _segmentationReady &&
        !_segmentationBusy &&
        !_sceneBusy &&
        DateTime.now().difference(_lastSegmentation) >=
            _modelSchedule.segmentationInterval) {
      _segmentationBusy = true;
      final modelWatch = Stopwatch()..start();
      _lastSegmentation = DateTime.now();
      final frameObjects = List<DetectedObject>.of(
        detections.where(_allowObjectAnnouncement),
      );
      final stamp = FrameStamp(
        session: run,
        frame: frameId,
        capturedAt: frameObservedAt,
        rotation: rotation,
        width: frame.width,
        height: frame.height,
      );
      final detectionCompletedAt = DateTime.now();
      unawaited(
        _segmentation
            .infer(frame)
            .then((mask) async {
              if (stale()) return;
              if (mask == null) {
                setState(() {
                  _segmentationReady = false;
                  _segmentationSummary = null;
                });
              } else if (_rotation(cameraService) == rotation &&
                  DateTime.now().difference(frameObservedAt) <=
                      const Duration(seconds: 2)) {
                final segmentationCompletedAt = DateTime.now();
                final summary = await compute(analyzeSegmentationFrame, mask);
                if (stale() ||
                    _rotation(cameraService) != rotation ||
                    DateTime.now().difference(frameObservedAt) >
                        const Duration(seconds: 2))
                  return;
                setState(() {
                  _segmentationSummary = summary;
                  _segmentationView = sourceView;
                  _segmentationObservedAt = frameObservedAt;
                });
                debugPrint(
                  'SEGMENTATION: possible passage pattern=${summary.possiblePassage}',
                );
                final depth = map;
                if (depth != null &&
                    snapshot?.id == frameId &&
                    settings.depthAnalysisEnabled &&
                    depthGeneration == _depthGeneration) {
                  final now = DateTime.now();
                  if (stale() ||
                      _rotation(cameraService) != rotation ||
                      now.difference(frameObservedAt) >
                          const Duration(seconds: 2))
                    return;
                  final state = _environment.fuse(
                    detections: ModelResult(
                      stamp,
                      detectionCompletedAt,
                      frameObjects,
                    ),
                    segmentation: ModelResult(
                      stamp,
                      segmentationCompletedAt,
                      mask,
                    ),
                    depth: ModelResult(stamp, now, depth),
                    summary: summary,
                    now: now,
                  );
                  if (state == null) return;
                  final event = _environment.nextEvent(state, now);
                  final urgent =
                      nav.lastDecision == NavigationDecision.stop ||
                      nav.lastDecision == NavigationDecision.slow;
                  if (event != null &&
                      !urgent &&
                      !_voiceCommand.isActive &&
                      !_descriptionsPaused &&
                      !_commandInFlight &&
                      !_targetNavigation.isActive &&
                      !_voiceService.isSpeaking &&
                      _voiceService.pendingSpeech.isEmpty &&
                      _voiceGuidance &&
                      _voiceService.canSpeak &&
                      !SettingsService.instance.vibrateMode &&
                      DateTime.now().isAfter(_greetingGuardUntil) &&
                      DateTime.now().isBefore(event.expiresAt)) {
                    if (_voiceService.enqueueSpeech(
                      event.sentence,
                      semanticKey: event.semanticKey,
                      priority: 10,
                      expiresAt: event.expiresAt,
                    ))
                      _environment.markAnnounced(event);
                  }
                }
              }
            })
            .catchError((Object error) {
              if (!stale()) {
                setState(() {
                  _segmentationReady = false;
                  _segmentationSummary = null;
                });
              }
            })
            .whenComplete(() {
              _modelSchedule.observeOptional(modelWatch.elapsed);
              _segmentationBusy = false;
            }),
      );
    }

    if (!mounted) return;
    final path = context.read<PathAnalysisService>().analyze(detections);

    if (stale() || rotation != _rotation(cameraService)) return;

    // Feed the final (enriched) detections back to the overlay so every
    // bounding box shows the object's own calibrated distance.
    ods.setResults(detections);

    // Navigation decision.
    nav.decide(path, detections, includeObject: _allowObjectAnnouncement);
    final NavigationDecision decision = nav.lastDecision;

    // Instruction Manager: suppress repeated messages.
    //
    // Routine guidance is driven by scene change alone: the same unchanged
    // scene is announced once and then stays silent. Safety decisions keep the
    // existing cooldown so a hazard is still re-stated periodically.
    final bool sceneChanged = nav.announcementChanged;
    final bool urgent =
        decision == NavigationDecision.stop ||
        decision == NavigationDecision.slow;
    if (!settings.depthAnalysisEnabled ||
        _currentDepth != null ||
        detections.any((o) => o.hasDistance)) {
      _depthOutage = null;
      _voiceService.removePendingSpeech("depthOutage");
    } else {
      _depthOutage ??= nowTick;
      if (nowTick - _depthOutage! > const Duration(seconds: 12) &&
          (_lastDepthNotice == null ||
              nowTick - _lastDepthNotice! > const Duration(minutes: 1)) &&
          !urgent &&
          !_sceneAnnouncementsSuppressed &&
          _voiceGuidance &&
          !settings.vibrateMode) {
        if (_voiceService.enqueueSpeech(
          'Depth estimates are currently unavailable.',
          semanticKey: 'depthOutage',
          expiresAt: DateTime.now().add(const Duration(seconds: 2)),
        )) {
          _lastDepthNotice = nowTick;
        }
      }
    }
    final blocker = nav.spokenBlocker;
    final hazardKey = blocker == null
        ? 'unknown'
        : '${blocker.className.toLowerCase()}|${blocker.horizontalPosition}';
    String speechKey(DetectedObject o) =>
        'object:${o.className}:${o.horizontalPosition}';
    final liveKeys = detections.map(speechKey).toSet();
    for (final old in _pendingSceneKeys.difference(liveKeys)) {
      _voiceService.removePendingSpeech(old);
    }
    _pendingSceneKeys.retainAll(liveKeys);
    if (urgent) {
      _instructionManager.observeHazard();
    } else {
      _instructionManager.expireUnseenHazard();
    }
    final bool speak = urgent
        ? _instructionManager.shouldSpeakHazard(hazardKey, decision)
        : sceneChanged;
    final bool greetingActive = DateTime.now().isBefore(_greetingGuardUntil);
    final critical = decision == NavigationDecision.stop;
    if (critical &&
        speak &&
        _voiceCommand.isActive &&
        !settings.hapticFeedback &&
        _voiceGuidance &&
        _voiceService.canSpeak &&
        !settings.vibrateMode &&
        _allowAnnouncement(decision, blocker)) {
      await _voiceCommand.cancel();
      if (stale() ||
          _rotation(cameraService) != rotation ||
          DateTime.now().difference(frameObservedAt) >
              const Duration(milliseconds: 850))
        return;
    }
    if (speak &&
        urgent &&
        settings.hapticFeedback &&
        settings.closeObstacleWarnings &&
        (_voiceCommand.isActive || critical)) {
      VibrationService.instance.vibrateNavigation();
      _instructionManager.noteHazardSpoken(hazardKey, decision);
    }
    if (speak &&
        (!_voiceCommand.isActive || !urgent) &&
        (!greetingActive || critical) &&
        _allowAnnouncement(decision, nav.spokenBlocker) &&
        !stale()) {
      if (SettingsService.instance.vibrateMode) {
        // Ringer in vibrate mode: haptics replace the spoken guidance.
        if (!critical) VibrationService.instance.vibrateNavigation();
        if (urgent) _instructionManager.noteHazardSpoken(hazardKey, decision);
        nav.commitAnnouncement();
      } else if (_voiceGuidance) {
        if (urgent) {
          // A safety warning must not wait behind a queued scene sentence.
          _instructionManager.noteSpoken(<String>[nav.lastSpokenMessage]);
          _instructionManager.noteHazardSpoken(hazardKey, decision);
          if (decision == NavigationDecision.stop) {
            _voiceService.speak(nav.lastSpokenMessage);
          } else {
            _voiceService.enqueueSpeech(
              nav.lastSpokenMessage,
              semanticKey: 'hazard:$hazardKey',
              priority: 20,
              expiresAt: DateTime.now().add(const Duration(seconds: 3)),
            );
          }
          nav.commitAnnouncement();
        } else {
          // Each object becomes its own queued sentence. The queue plays them
          // one at a time, so nothing is cut off and an unchanged scene cannot
          // pile up duplicates.
          final List<String> sentences = nav.pendingSentences;
          _instructionManager.noteSpoken(sentences, decision: decision);
          for (var i = 0; i < sentences.length; i++) {
            final key = speechKey(nav.announcedObjects[i]);
            _voiceService.removePendingSpeech(key);
            _pendingSceneKeys.add(key);
            _voiceService.enqueueSpeech(
              sentences[i],
              semanticKey: key,
              expiresAt: DateTime.now().add(const Duration(seconds: 3)),
            );
          }
          nav.commitAnnouncement();
        }
      }
    }

    // Target Object Navigation: the same frame, the same detections and the
    // same safety decision. The target navigator holds its own guidance back
    // while an obstacle is being reported, so safety always speaks first.
    if (!stale()) {
      _targetNavigation.updateFrame(
        detections: detections,
        decision: decision,
        runId: run,
      );
    }

    if (!mounted || stale()) return;

    setState(() {
      _navState = detections.isEmpty
          ? _NavState.analyzing
          : _mapDecisionToState(decision);
      _updateDetectionFields(detections);
      _activeDepthScene = displayScene;
      _depthStatusText = _depthStatusLabel();
    });
  }

  _NavState _mapDecisionToState(NavigationDecision decision) {
    switch (decision) {
      case NavigationDecision.forward:
        return _NavState.clear;
      case NavigationDecision.left:
      case NavigationDecision.right:
        return _NavState.obstacle;
      case NavigationDecision.slow:
        return _NavState.danger;
      case NavigationDecision.stop:
        return _NavState.danger;
    }
  }

  /// Whether a navigation message for [blocker] should be spoken, honoring
  /// the Detection category toggles and close-obstacle warnings setting.
  bool _allowAnnouncement(
    NavigationDecision decision,
    DetectedObject? blocker,
  ) {
    final s = SettingsService.instance;
    if ((decision == NavigationDecision.stop ||
            decision == NavigationDecision.slow) &&
        !s.closeObstacleWarnings) {
      return false;
    }
    if (blocker == null) return true;
    return _allowObjectAnnouncement(blocker);
  }

  /// Whether this single object may be named out loud.
  ///
  /// The same per-category switches that already gate the primary blocker are
  /// applied to every object in a multi-object announcement, so turning
  /// "person announcements" off really does keep people out of the sentence.
  bool _allowObjectAnnouncement(DetectedObject object) {
    final s = SettingsService.instance;
    final cls = object.className.toLowerCase();
    if (cls == SceneAnnouncer.ghostClass) return s.obstacleAnnouncements;
    if (cls == 'person') return s.peopleAnnouncements;
    if (_vehicleClasses.contains(cls)) return s.vehicleAnnouncements;
    if (_animalClasses.contains(cls)) return s.animalAnnouncements;
    if (_furnitureClasses.contains(cls)) return s.furnitureAnnouncements;
    return s.obstacleAnnouncements;
  }

  static const Set<String> _vehicleClasses = {
    'car',
    'truck',
    'bus',
    'bicycle',
    'motorcycle',
    'train',
    'airplane',
  };

  static const Set<String> _animalClasses = {
    'cat',
    'dog',
    'bird',
    'horse',
    'sheep',
    'cow',
    'elephant',
    'bear',
    'zebra',
    'giraffe',
  };

  static const Set<String> _furnitureClasses = {
    'chair',
    'sofa',
    'couch',
    'table',
    'bench',
    'bed',
    'refrigerator',
    'tv',
    'microwave',
    'oven',
    'toaster',
    'sink',
    'potted plant',
    'book',
    'clock',
    'vase',
    'bottle',
    'bowl',
    'cup',
    'umbrella',
    'backpack',
    'handbag',
    'suitcase',
    'laptop',
    'remote',
    'keyboard',
    'cell phone',
    'mouse',
    'teddy bear',
    'wine glass',
    'knife',
    'spoon',
    'fork',
    'banana',
    'apple',
    'sandwich',
    'orange',
    'broccoli',
    'carrot',
    'pizza',
    'donut',
    'cake',
  };

  void _updateDetectionFields(List<DetectedObject> detections) {
    if (detections.isEmpty) {
      _detectionStatus = '';
      _detectedObject = 'No objects detected';
      return;
    }

    final StringBuffer sb = StringBuffer();
    for (final d in detections) {
      sb.write(
        '${d.displayName} ${d.horizontalPosition} ${(d.confidence * 100).toInt()}%',
      );
      if (d.proximity != null) sb.write(' ${d.proximity!.label}');
      sb.write(' | ');
    }
    _detectionStatus = sb.toString().replaceFirst(RegExp(r' \| $'), '');
    _detectedObject =
        '${detections.length} object${detections.length > 1 ? 's' : ''} detected';
  }

  // ------------------------------------------------------------
  // STOP NAVIGATION
  // ------------------------------------------------------------

  Future<void> _stopNavigation({bool announce = true}) async {
    print('NAVIGATE_STOP_PRESSED');
    // Idempotent: STOP and BACK can both arrive while a teardown is running.
    if (_isStopping) return;
    _isStopping = true;

    try {
      await _teardownNavigation(announce: announce);
    } finally {
      _isStopping = false;
      // Both the back lock and the swipe gate are read while building, so
      // releasing this guard has to rebuild or the screen would stay locked
      // after the run has already stopped.
      if (mounted) setState(() {});
    }
  }

  /// Release everything the run owns, then return to the stopped screen.
  ///
  /// [announce] is false when the run is being ended to hand the camera to
  /// another screen (Currency Recognition), which speaks for itself; the
  /// "Navigation stopped." confirmation would otherwise talk over it.
  Future<void> _teardownNavigation({bool announce = true}) async {
    // Marks any in-flight inference belonging to the old run as stale BEFORE
    // any await, so it cannot re-enable the pipeline, speak, or overwrite the
    // stopped state once it finally returns.
    _runGeneration++;
    _latestDepth = null;
    _depthTracks.reset();
    _pendingSceneKeys.clear();
    _environment.reset();
    _sceneMemory.reset();
    _segmentationSummary = null;
    _inferenceTimer?.cancel();

    _instructionManager.reset();
    // Cuts the sentence in flight as well as the queue, so no "Chair on your
    // left..." keeps talking after the run is over.
    _voiceService.stop();
    VibrationService.instance.stopVibration();
    // Any target session ends with the run, silently: navigation owns the
    // voice channel again from here. This also ends the search itself, so no
    // target tracking survives in the background.
    _targetNavigation.setPipelineActive(false);
    // Nothing is being analysed any more, so the microphone closes too.
    // Keep listening active on the main screen even after navigation stops so
    // currency commands remain available without starting navigation.
    _startAlwaysOnListening();

    if (!mounted) return;

    setState(() {
      _navState = _NavState.stopped;
      _latestCameraImage = null;
      _activeDepthScene = null;
      _detectionStatus = '';
      _detectedObject = 'No objects detected';
    });

    await _cameraService?.stopImageStream();

    _objectDetectionService?.stop();
    _navigationService?.reset();

    if (!mounted) return;

    _presentIntroCard();
    if (announce) _confirmNavigationStopped();
  }

  /// Tell the user the run is over, using whichever feedback channel is active.
  ///
  /// Silence would leave a blind user with no way of knowing the Back press
  /// landed, so this follows the same switch the live guidance uses.
  void _confirmNavigationStopped() {
    if (SettingsService.instance.vibrateMode) {
      VibrationService.instance.vibrateNavigation();
      return;
    }
    if (!_voiceGuidance || !_voiceService.enabled) return;
    _voiceService.enqueueSpeech('Navigation stopped.');
  }

  // ------------------------------------------------------------
  // ERROR HANDLING
  // ------------------------------------------------------------

  void _showError(String message) {
    print('NAVIGATE_ERROR: $message');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: const Color(0xFFD92D20),
      ),
    );
  }

  // ------------------------------------------------------------
  // BUILD
  // ------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    final bool compact = size.height < 700;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onHorizontalDragStart: _onSwipeStart,
      onHorizontalDragUpdate: _onSwipeUpdate,
      onHorizontalDragEnd: _onSwipeEnd,

      child: PopScope(
        // Back means "stop the current navigation process", not "leave while it
        // keeps running". While the run owns the screen the route is held shut,
        // so the process is always fully stopped before the user can go
        // anywhere. A second Back, once stopped, behaves as it always did.
        canPop: !_navigationActive,
        onPopInvokedWithResult: (didPop, result) async {
          if (didPop || !mounted) return;
          // Reaching here means canPop was false, i.e. navigation was active.
          // Stop it and stay on this screen in its normal stopped state; the
          // swipe lock is released by _navigationActive once _navState settles.
          await _stopNavigation();
        },

        child: Scaffold(
          backgroundColor: const Color(0xFFF8FAFD),
          body: _buildVoiceActivationArea(
            SafeArea(
              child: Column(
                children: [
                  ScanningHeader(compact: compact),

                  Expanded(
                    child: DoubleTapStartRegion(
                      onStart:
                          (_navState == _NavState.idle ||
                                  _navState == _NavState.stopped) &&
                              !_isStopping
                          ? _startNavigation
                          : null,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          compact ? 14 : 18,
                          8,
                          compact ? 14 : 18,
                          compact ? 10 : 16,
                        ),
                        child: Column(
                          children: [
                            Expanded(
                              flex: 6,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(22),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    _buildCameraPreview(),
                                    if (_showIntroCard)
                                      _IntroTitleCard(
                                        animation: _introController,
                                      ),
                                    if (_targetNavigation.isActive)
                                      Positioned(
                                        top: 0,
                                        left: 0,
                                        right: 0,
                                        child: TargetStatusChip(
                                          state: _targetNavigation.state,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),

                            SizedBox(height: compact ? 8 : 12),

                            _buildStatusCard(compact),

                            SizedBox(height: compact ? 8 : 12),

                            _buildInstructionCard(compact),

                            SizedBox(height: compact ? 8 : 12),

                            _buildBottomControls(compact),
                          ],
                        ),
                      ),
                    ),
                  ),
                  _speechWebViewHost(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------
  // PRESS-AND-HOLD VOICE ACTIVATION
  // ------------------------------------------------------------
  //
  // The entire navigation surface is the activation target, so a user never has
  // to find a button. [PressAndHoldVoiceRegion] owns the gesture itself,
  // including the threshold that keeps a short tap from opening the assistant.

  Widget _buildVoiceActivationArea(Widget navigation) {
    return PressAndHoldVoiceRegion(
      controller: _voiceCommand,
      enabled: _voiceActivationEnabled,
      child: Stack(
        children: <Widget>[
          navigation,
          // Above everything, transparent, purely decorative.
          Positioned.fill(child: VoiceSearchOverlay(controller: _voiceCommand)),
        ],
      ),
    );
  }

  /// Press-and-hold should work from the main UI in any state so currency
  /// commands can be issued without starting navigation.
  bool get _voiceActivationEnabled => true;

  /// Route the recognized transcript. Target commands drive the target
  /// navigator. Anything else falls through to the barge-in words below.
  ///
  /// The object announcements stay muted for as long as this takes, so the
  /// answer to the command is never buried under "Person detected." The target
  /// navigator takes over the mute on its own once a search starts.
  void _onVoiceCommand(String transcript) {
    _commandInFlight = true;
    _syncSceneVoiceSuppression();
    try {
      // Currency recognition outranks the object navigator: its phrases are
      // more specific and must never be mistaken for a "find a ..." search.
      if (isClothingCommand(transcript)) {
        unawaited(_openCurrencyRecognition(clothing: true));
        return;
      }
      if (CurrencyCommandParser.matches(transcript)) {
        unawaited(_openCurrencyRecognition());
        return;
      }
      if (_targetNavigation.handleCommand(transcript)) return;
      final normalizedCommand = transcript.trim().toLowerCase();
      if (normalizedCommand == 'stop describing' ||
          normalizedCommand == 'pause descriptions') {
        _descriptionsPaused = true;
        _voiceService.clearSpeechQueue();
        _voiceService.enqueueSpeech(
          'Descriptions paused. Warnings remain on.',
          priority: 20,
        );
        return;
      }
      if (normalizedCommand == 'resume navigation' ||
          normalizedCommand == 'resume descriptions') {
        _descriptionsPaused = false;
        _voiceService.enqueueSpeech('Descriptions resumed.', priority: 20);
        return;
      }
      final environmentalAnswer = answerEnvironmentalCommand(
        transcript,
        _environment.latest,
        DateTime.now(),
      );
      if (environmentalAnswer != null) {
        _voiceService.enqueueSpeech(environmentalAnswer, priority: 20);
        return;
      }
      // Not a device command. "Stop." / "shut up." only mean "be quiet" when no
      // target search is running; while one is active they belong to the target
      // navigator above, so they never cancel a search by accident.
      final String lower = transcript.trim().toLowerCase();
      if (!_targetNavigation.isActive &&
          (lower == 'stop' ||
              lower == 'cancel' ||
              lower == 'nevermind' ||
              lower.contains('shut up'))) {
        _voiceService.stop();
        return;
      }
      // "Repeat that." re-announces the instruction the user just heard. The
      // Repeat Last Instruction setting owns this: when it is off the request is
      // silently declined rather than partially honoured.
      if (_repeatRequested(lower)) {
        // Repeat the sentences that were actually delivered, not the live
        // scene: the current frame may describe something the cooldown
        // suppressed, and replaying that would say something the user never
        // heard.
        if (_instructionManager.repeatLast() && _voiceGuidance) {
          for (final String sentence
              in _instructionManager.lastSpokenSentences) {
            _voiceService.enqueueSpeech(
              sentence,
              expiresAt: DateTime.now().add(const Duration(seconds: 3)),
            );
          }
        } else {
          _voiceService.enqueueSpeech('Repeat is turned off in Settings.');
        }
      }
    } finally {
      _commandInFlight = false;
      _syncSceneVoiceSuppression();
    }
  }

  /// Whether a transcript is a request to repeat the last instruction.
  ///
  /// Deliberately narrow: only phrases that clearly ask for a repeat, so an
  /// ordinary scene sentence containing the word "again" cannot re-trigger it.
  bool _repeatRequested(String lower) {
    return lower == 'repeat' ||
        lower == 'repeat that' ||
        lower == 'say that again' ||
        lower == 'repeat please' ||
        lower == 'again please';
  }

  /// Speak the reason the hold produced nothing usable.
  void _onVoiceCommandFailure(VoiceCommandFailure failure) {
    final String message = VoiceCommandController.isPermissionProblem(failure)
        ? VoiceCommandController.permissionDeniedMessage
        : VoiceCommandController.nothingHeardMessage;
    _voiceService.enqueueSpeech(message);
  }

  /// Open Currency Recognition from a press-and-hold command.
  ///
  /// Works from the main screen in any state: when a navigation run owns the
  /// camera it is stopped first, because that releases the single shared
  /// CameraController and its frame callback, which the currency screen then
  /// takes over. Without this the two screens would fight over one stream.
  Future<void> _openCurrencyRecognition({bool clothing = false}) async {
    if (_currencyOpening) return;
    _currencyOpening = true;
    try {
      // Hand the microphone over cleanly: any hold still open must end before
      // the currency screen starts its own assistant session.
      await _voiceCommand.cancel();
      _voiceService.stop();
      // Suppress the "Navigation stopped." line: the currency screen speaks its
      // own greeting, and two announcements would collide.
      if (_navigationActive) {
        await _stopNavigation(announce: false);
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => clothing
              ? const ClothingAssistantScreen()
              : const CurrencyRecognitionScreen(),
        ),
      );
    } finally {
      _currencyOpening = false;
    }
  }

  /// The hidden Google speech WebView: 1x1, no paint, no input. It must stay
  /// mounted while this screen is open so the recognizer is ready the moment a
  /// press-and-hold command asks for the microphone.
  Widget _speechWebViewHost() {
    // Widget tests set FLUTTER_TEST; the native InAppWebView has no platform
    // channel there, so skip hosting it (the recognizer is unused in tests).
    if (Platform.environment['FLUTTER_TEST'] != null) {
      return const SizedBox.shrink();
    }
    return SizedBox(
      width: 1,
      height: 1,
      child: Opacity(
        opacity: 0,
        child: IgnorePointer(
          child: ClipRect(
            child: SpeechCaptureService.instance.webEngine.build(),
          ),
        ),
      ),
    );
  }

  // ------------------------------------------------------------
  // HEADER
  // ------------------------------------------------------------

  // ------------------------------------------------------------
  // CAMERA PREVIEW + DETECTION OVERLAY
  // ------------------------------------------------------------

  Widget _buildCameraPreview() {
    return Consumer<CameraService>(
      builder: (context, cameraService, child) {
        final bool initialized = cameraService.isInitialized;

        return ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: const Color(0xFF20252B),
              borderRadius: BorderRadius.circular(22),
            ),
            child: initialized
                ? Stack(
                    fit: StackFit.expand,
                    children: [
                      // Single camera preview (same controller as the stream).
                      CameraPreviewFit(
                        controller: cameraService.controller!,
                        followOrientation: true,
                      ),

                      // Detection overlay with bounding boxes + labels.
                      if (_navState != _NavState.idle &&
                          _navState != _NavState.stopped &&
                          _objectDetectionService != null)
                        Consumer<ObjectDetectionService>(
                          builder: (context, ods, child) {
                            return DetectionOverlay(
                              previewSize: MediaQuery.of(context).size,
                              inputSize: ods.detectionInputSize,
                              results: ods.currentResults,
                            );
                          },
                        ),

                      // Scan frame corners.
                      Positioned.fill(
                        child: CustomPaint(painter: _NavigationFramePainter()),
                      ),

                      // AI status pill.
                      Positioned(
                        top: 14,
                        left: 14,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.55),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: cameraService.isImageStreamActive
                                      ? Colors.greenAccent
                                      : Colors.white54,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              const SizedBox(width: 7),
                              Text(
                                cameraService.isImageStreamActive
                                    ? 'AI ANALYZING'
                                    : 'CAMERA READY',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  letterSpacing: 0.5,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // Depth status chip (top-right, mirrors the AI pill).
                      Positioned(
                        top: 14,
                        right: 14,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: _depthStatusColor.withOpacity(0.55),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            _depthStatusText,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ),

                      if (_segmentationSummary != null &&
                          DateTime.now().difference(_segmentationObservedAt) <
                              const Duration(seconds: 5))
                        Positioned(
                          top: 54,
                          right: 14,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              switch (_segmentationSummary!
                                  .regions[1]
                                  .observation) {
                                SurfaceObservation.visible =>
                                  'POSSIBLE SURFACE',
                                SurfaceObservation.partiallyObstructed =>
                                  'SURFACE PARTLY OCCLUDED',
                                SurfaceObservation.obstructed =>
                                  'SURFACE OCCLUDED',
                                SurfaceObservation.unknown => 'SURFACE UNKNOWN',
                              },
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ),

                      // Depth debug overlay (opt-in, troubleshooting only).
                      if (SettingsService.instance.depthDebugOverlay &&
                          _activeDepthScene != null)
                        DepthDebugOverlay(scene: _activeDepthScene!),

                      // Detection status (bottom-left).
                      Positioned(
                        left: 14,
                        bottom: 14,
                        child: Container(
                          constraints: BoxConstraints(
                            maxWidth: MediaQuery.of(context).size.width * 0.62,
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withOpacity(0.60),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Text(
                            _detectionStatus.isNotEmpty
                                ? _detectionStatus
                                : _detectedObject,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ],
                  )
                : Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(
                          Icons.videocam_outlined,
                          color: Colors.white70,
                          size: 58,
                        ),
                        const SizedBox(height: 12),
                        const Text(
                          'Camera Preview',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 5),
                        Text(
                          _inferenceStatus,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------
  // STATUS CARD
  // ------------------------------------------------------------

  Widget _buildStatusCard(bool compact) {
    final bool running =
        _navState.index >= _NavState.cameraReady.index &&
        _navState != _NavState.stopped;
    final bool danger = _navState == _NavState.danger;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 14 : 18,
        vertical: compact ? 10 : 13,
      ),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE4E7EC)),
      ),
      child: Row(
        children: [
          Container(
            width: compact ? 40 : 46,
            height: compact ? 40 : 46,
            decoration: BoxDecoration(
              color: danger
                  ? const Color(0xFFFDE8E8)
                  : running
                  ? const Color(0xFFE8F5E9)
                  : const Color(0xFFF2F4F7),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              danger
                  ? Icons.warning_amber_rounded
                  : running
                  ? Icons.radar
                  : Icons.navigation_outlined,
              color: danger
                  ? const Color(0xFFD92D20)
                  : running
                  ? const Color(0xFF198754)
                  : const Color(0xFF475467),
              size: compact ? 21 : 24,
            ),
          ),

          const SizedBox(width: 12),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _navState.status,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 14 : 15,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF182230),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _navigationService?.lastReason.isNotEmpty ?? false
                      ? _navigationService!.lastReason
                      : 'Monitoring your path',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 11 : 12,
                    color: const Color(0xFF667085),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // INSTRUCTION CARD
  // ------------------------------------------------------------

  Widget _buildInstructionCard(bool compact) {
    // direction icon based on the most recent decision
    IconData directionIcon;
    switch (_navigationService?.lastDecision ?? NavigationDecision.forward) {
      case NavigationDecision.left:
        directionIcon = Icons.arrow_back;
        break;
      case NavigationDecision.right:
        directionIcon = Icons.arrow_forward;
        break;
      case NavigationDecision.slow:
        directionIcon = Icons.slow_motion_video;
        break;
      case NavigationDecision.stop:
        directionIcon = Icons.stop_circle_outlined;
        break;
      case NavigationDecision.forward:
        directionIcon = Icons.arrow_upward;
        break;
    }

    final String instructionText =
        _navigationService?.lastSpokenMessage.isNotEmpty ?? false
        ? _navigationService!.lastSpokenMessage
        : _navState.instruction;

    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(compact ? 14 : 18),
      decoration: BoxDecoration(
        color: const Color(0xFFEEF4FF),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFD9E5FF)),
      ),
      child: Row(
        children: [
          Container(
            width: compact ? 44 : 50,
            height: compact ? 44 : 50,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(
              directionIcon,
              color: const Color(0xFF175CD3),
              size: compact ? 24 : 27,
            ),
          ),

          const SizedBox(width: 13),

          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'NEXT ACTION',
                  style: TextStyle(
                    fontSize: compact ? 10 : 11,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF667085),
                    letterSpacing: 0.7,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  instructionText,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 15 : 17,
                    fontWeight: FontWeight.bold,
                    color: const Color(0xFF182230),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------
  // BOTTOM CONTROLS
  // ------------------------------------------------------------

  Duration? _startButtonTap;
  Widget _buildBottomControls(bool compact) {
    final bool running =
        _navState.index >= _NavState.cameraReady.index &&
        _navState != _NavState.stopped;

    return Column(
      children: [
        SizedBox(
          width: double.infinity,
          height: compact ? 48 : 54,
          child: ElevatedButton.icon(
            onPressed: () {
              final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
              if (running) {
                if (_startButtonTap != null &&
                    now - _startButtonTap! < kDoubleTapTimeout)
                  return;
                _stopNavigation();
              } else {
                _startButtonTap = now;
                _startNavigation();
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: running
                  ? const Color(0xFFD92D20)
                  : const Color(0xFF175CD3),
              foregroundColor: Colors.white,
              elevation: 0,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            icon: Icon(
              running ? Icons.stop_circle_outlined : Icons.play_arrow_rounded,
              size: 25,
            ),
            label: Text(
              running ? 'STOP NAVIGATION' : 'START NAVIGATION',
              style: TextStyle(
                fontSize: compact ? 14 : 15,
                fontWeight: FontWeight.bold,
                letterSpacing: 0.3,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

// ============================================================
// INTRODUCTORY TITLE CARD
// ============================================================
//
// Rendered inside the camera-preview rectangle with the same dimensions,
// position and rounded corners. It covers the preview until the user presses
// START NAVIGATION, then fades and scales away to reveal the live camera.

class _IntroTitleCard extends StatelessWidget {
  const _IntroTitleCard({required this.animation});

  /// Drives the entrance (fade in + very slight scale) and the departure
  /// when the user presses START NAVIGATION.
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    return Semantics(
      container: true,
      label: 'VisionPath AI. Camera-based path assistance.',
      child: ExcludeSemantics(
        child: FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.94, end: 1.0).animate(curved),
            child: const _IntroCardContent(),
          ),
        ),
      ),
    );
  }
}

class _IntroCardContent extends StatelessWidget {
  const _IntroCardContent();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF0B1424), Color(0xFF14203F), Color(0xFF1B2A5E)],
          stops: [0.0, 0.55, 1.0],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Soft abstract glow shapes (blue + violet accents).
          Positioned(
            top: -70,
            right: -60,
            child: _GlowBlob(size: 230, color: const Color(0xFF2E7CF6)),
          ),
          Positioned(
            bottom: -90,
            left: -70,
            child: _GlowBlob(size: 260, color: const Color(0xFF7C5BFF)),
          ),
          Positioned(
            bottom: 120,
            right: -50,
            child: _GlowBlob(size: 180, color: const Color(0xFF4C8DFF)),
          ),

          // Hairline border for a premium sheen.
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                border: Border.all(color: const Color(0x1FFFFFFF)),
              ),
            ),
          ),

          // Content, auto-fitted to any camera rectangle size.
          Positioned.fill(
            child: LayoutBuilder(
              builder: (context, cons) {
                final bool short = cons.maxHeight < 300;
                final bool narrow = cons.maxWidth < 300;
                final double padH = narrow ? 20 : 28;
                final double padV = short ? 14 : 20;
                final double innerWidth = (cons.maxWidth - padH * 2).clamp(
                  160.0,
                  420.0,
                );

                return Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: padH,
                    vertical: padV,
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: innerWidth),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _LogoMark(size: short ? 56 : 68),
                          const SizedBox(height: 14),
                          _BrandTitle(fontSize: short ? 22 : 27),
                          const SizedBox(height: 8),
                          const _Tagline(),
                          const SizedBox(height: 10),
                          Container(
                            width: 46,
                            height: 3,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(2),
                              gradient: const LinearGradient(
                                colors: [Color(0xFF2E7CF6), Color(0xFF7C5BFF)],
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          const _SupportMessage(),
                          const SizedBox(height: 24),
                          const _CameraReadyPanel(),
                          const SizedBox(height: 20),
                          const _PageDots(),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _LogoMark extends StatelessWidget {
  const _LogoMark({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(
          color: Colors.white.withValues(alpha: 0.30),
          width: 1.4,
        ),
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF2E7CF6), Color(0xFF6E5BFF)],
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF60A5FF).withValues(alpha: 0.45),
            blurRadius: 26,
            spreadRadius: 1,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Icon(
        Icons.visibility_rounded,
        color: Colors.white,
        size: size * 0.48,
      ),
    );
  }
}

class _BrandTitle extends StatelessWidget {
  const _BrandTitle({required this.fontSize});

  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: 'VisionPath ',
            style: TextStyle(
              fontSize: fontSize,
              height: 1.1,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              color: Colors.white,
            ),
          ),
          TextSpan(
            text: 'AI',
            style: TextStyle(
              fontSize: fontSize,
              height: 1.1,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.2,
              color: const Color(0xFF8FB6FF),
            ),
          ),
        ],
      ),
      textAlign: TextAlign.center,
    );
  }
}

class _Tagline extends StatelessWidget {
  const _Tagline();

  @override
  Widget build(BuildContext context) {
    return const Text(
      'NAVIGATION',
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 14,
        height: 1.3,
        fontWeight: FontWeight.w800,
        letterSpacing: 2.4,
        color: Color(0xFFDCE7FF),
      ),
    );
  }
}

class _SupportMessage extends StatelessWidget {
  const _SupportMessage();

  @override
  Widget build(BuildContext context) {
    return const Text(
      'Navigate safely with real-time\nobstacle detection and voice guidance',
      textAlign: TextAlign.center,
      style: TextStyle(
        fontSize: 12.5,
        height: 1.45,
        fontWeight: FontWeight.w500,
        color: Color(0xCCFFFFFF),
      ),
    );
  }
}

class _CameraReadyPanel extends StatelessWidget {
  const _CameraReadyPanel();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(
            Icons.center_focus_strong_rounded,
            color: Color(0xFF9FC6FF),
            size: 22,
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                Text(
                  'Camera guidance',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.25,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Real-time assistance, ready to begin',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.25,
                    fontWeight: FontWeight.w500,
                    color: Color(0xB3FFFFFF),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PageDots extends StatelessWidget {
  const _PageDots();

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: List.generate(3, (i) {
        return Container(
          width: 6,
          height: 6,
          margin: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: i == 1
                ? const Color(0xFF9FC6FF)
                : Colors.white.withValues(alpha: 0.28),
          ),
        );
      }),
    );
  }
}

class _GlowBlob extends StatelessWidget {
  const _GlowBlob({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: [color.withValues(alpha: 0.55), color.withValues(alpha: 0.0)],
        ),
      ),
    );
  }
}

// ============================================================
// NAVIGATION FRAME PAINTER
// ============================================================

class _NavigationFramePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white.withOpacity(0.75)
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;

    final double left = size.width * 0.12;
    final double right = size.width * 0.88;
    final double top = size.height * 0.18;
    final double bottom = size.height * 0.82;

    const double corner = 28;

    canvas.drawLine(Offset(left, top), Offset(left + corner, top), paint);
    canvas.drawLine(Offset(left, top), Offset(left, top + corner), paint);
    canvas.drawLine(Offset(right, top), Offset(right - corner, top), paint);
    canvas.drawLine(Offset(right, top), Offset(right, top + corner), paint);
    canvas.drawLine(Offset(left, bottom), Offset(left + corner, bottom), paint);
    canvas.drawLine(Offset(left, bottom), Offset(left, bottom - corner), paint);
    canvas.drawLine(
      Offset(right, bottom),
      Offset(right - corner, bottom),
      paint,
    );
    canvas.drawLine(
      Offset(right, bottom),
      Offset(right, bottom - corner),
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) {
    return false;
  }
}
