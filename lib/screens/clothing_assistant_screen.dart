import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../services/camera_service.dart';
import '../services/clothing_colour_service.dart';
import '../services/clothing_classifier.dart';
import '../services/item_appearance.dart';
import '../widgets/scanning_header.dart';
import '../services/speech_capture_service.dart';
import '../services/settings_service.dart';
import '../utils/portrait_rgba.dart' as portrait;
import '../services/voice_command_controller.dart';
import '../services/voice_service.dart';
import '../widgets/camera_preview_fit.dart';
import '../widgets/press_and_hold_voice_region.dart';
import '../widgets/voice_search_overlay.dart';

class ClothingAssistantScreen extends StatefulWidget {
  const ClothingAssistantScreen({super.key, this.requestCameraPermission});
  final Future<bool> Function()? requestCameraPermission;
  @override
  State<ClothingAssistantScreen> createState() =>
      _ClothingAssistantScreenState();
}

class _ClothingAssistantScreenState extends State<ClothingAssistantScreen>
    with WidgetsBindingObserver {
  final _voice = VoiceService()..setEnabled(true);
  final _commands = VoiceCommandController();

  CameraService? _camera;
  bool _resumeScan = false;
  bool _scanning = false, _busy = false, _starting = false;
  int _generation = 0;
  final _replacement = ItemReplacement();
  int _spokenEvent = 0;
  CameraImage? _waitingFrame, _lastObserved;
  ItemAppearance? _lastEvaluated;
  final _elapsed = Stopwatch()..start();
  Duration _lastInference = Duration.zero;
  String _status = 'Place one item inside the centre guide.';
  String? _result;
  String? _candidate;
  String? _publishedType;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _commands.onCommand = _command;
    _commands.onFailure = (_) =>
        _voice.enqueueSpeech('I could not hear that command.');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_camera == null) {
      _camera = context.read<CameraService>();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused && _scanning) {
      _resumeScan = true;
      unawaited(_stop(pause: true));
    } else if (state == AppLifecycleState.resumed && _resumeScan) {
      _resumeScan = false;
      unawaited(_start());
    }
  }

  Future<void> _start() async {
    if (_scanning || _starting) return;
    final c = _camera;
    if (c == null) return;
    final generation = ++_generation;
    setState(() => _starting = true);
    try {
      if (!await (widget.requestCameraPermission?.call() ??
          Permission.camera.request().isGranted)) {
        if (mounted) setState(() => _status = 'Camera permission is required.');
        return;
      }
      if (!mounted || generation != _generation) return;
      if (!c.isInitialized && !await c.initializeController()) {
        if (mounted) setState(() => _status = 'Camera unavailable.');
        return;
      }
      if (!mounted || generation != _generation) return;
      _lastObserved = null;
      _replacement.reset();
      _candidate = null;
      _publishedType = null;
      _lastEvaluated = null;
      setState(() {
        _scanning = true;
        _result = null;
        _status = 'Show one garment inside the centre guide.';
      });
      _voice.enqueueSpeech(_status);
      c.setOnFrameAvailable(_frame);
      final started = await c.startImageStream();
      if (started && generation == _generation) c.monitorScannerFrames();
      if (!started && mounted)
        setState(() {
          _scanning = false;
          _status = 'Camera stream failed.';
        });
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _stop({bool pause = false}) async {
    if (!pause) _resumeScan = false;
    if (mounted) setState(() => _scanning = false);
    _generation++;
    _waitingFrame = null;
    _voice.removePendingSpeech('clothing-$_spokenEvent');

    _camera?.setOnFrameAvailable((_) {});
    final generation = _generation;
    await _camera?.stopImageStream();
    if (mounted && generation == _generation)
      setState(() {
        _scanning = false;
        _status = 'Scanning stopped.';
      });
  }

  void _frame(CameraImage image) {
    if (!mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        _commands.isActive ||
        !_scanning)
      return;
    if (_busy) {
      _waitingFrame = image;
      return;
    }
    _busy = true;
    final generation = _generation;
    unawaited(
      _analyse(image, generation)
          .catchError((Object error) {
            if (mounted && generation == _generation) {
              _candidate = null;
              setState(
                () => _status = 'Camera active. Retrying garment recognition.',
              );
            }
          })
          .whenComplete(() {
            _busy = false;
            final latest = _waitingFrame;
            _waitingFrame = null;
            if (mounted && latest != null && generation == _generation)
              _frame(latest);
          }),
    );
  }

  Future<void> _analyse(CameraImage image, int generation) async {
    if (identical(image, _lastObserved)) return;
    _lastObserved = image;
    final frame = portrait.convertFrameToPortraitRgba(
      image,
      _camera!.imageRotationQuarterTurns,
      maxDimension: 448,
    );
    if (frame == null || !mounted || generation != _generation) return;
    final result = analyseClothingRegion(frame.rgba, frame.width, frame.height);
    if (result == null) return;
    if (result.meanLight < .018 || result.meanLight > .99) {
      _candidate = null;
      _result = null;
      _publishedType = null;
      _voice.removePendingSpeech('clothing-$_spokenEvent');
      _replacement.absent();
      if (mounted)
        setState(
          () => _status = result.meanLight < .15
              ? 'The centre is too dark. Try a brighter area.'
              : 'The centre is too bright. Reduce glare.',
        );
      return;
    }
    // Frame the garment, rather than classifying the room surrounding it.
    const roi = Rect.fromLTRB(.10, .10, .90, .90);
    final sample = ItemAppearance.sample(
      frame.rgba,
      frame.width,
      frame.height,
      roi,
    );
    if (_result != null &&
        _publishedType == _candidate &&
        _lastEvaluated != null &&
        _lastEvaluated!.difference(sample) < 3 &&
        _elapsed.elapsed - _lastInference < const Duration(milliseconds: 950))
      return;
    _lastEvaluated = sample;
    _lastInference = _elapsed.elapsed;
    final prediction = await ClothingClassifier.specialist(
      frame.rgba,
      frame.width,
      frame.height,
    );
    if (!mounted || generation != _generation) return;
    String? type = prediction?.label;
    if (type == null && (prediction == null || prediction.region != null)) {
      // A plausible region can be ambiguous for the compact model. Retain the validated fallback.
      type = await ClothingClassifier.type(
        clothingPixels(frame.rgba, frame.width, frame.height, 224, region: roi),
        reportErrors: true,
      );
      if (type == null) {
        final garment = await ClothingClassifier.locate(
          clothingPixels(frame.rgba, frame.width, frame.height, 320),
        );
        type =
            garment != null &&
                (garment.confidence >= .96 ||
                    garment.label == prediction?.corroborate)
            ? garment.label
            : await ClothingClassifier.type(
                clothingPixels(
                  frame.rgba,
                  frame.width,
                  frame.height,
                  224,
                  region: garment?.box,
                ),
                reportErrors: true,
              );
        if (type == null && garment != null) {
          type = await ClothingClassifier.type(
            clothingPixels(frame.rgba, frame.width, frame.height, 224),
            reportErrors: true,
          );
        }
      }
    } else if (type == 'top' ||
        type == 'shirt or blouse' ||
        type == 'trousers') {
      final subtype = await ClothingClassifier.type(
        clothingPixels(
          frame.rgba,
          frame.width,
          frame.height,
          224,
          region: prediction?.region,
        ),
        reportErrors: true,
      );
      if (ClothingClassifier.compatibleSubtype(type, subtype)) type = subtype;
    }
    if (!mounted || generation != _generation) return;
    final colour = [result.primary, ?result.secondary].join(' and ');
    final text = type == null
        ? '$colour clothing. Clothing type uncertain.'
        : '$colour $type.';
    final replaced = _replacement.observe(sample);
    // Colour can flicker under auto exposure while the type evidence agrees.
    final identity = type ?? 'unknown';
    if (_candidate != identity) {
      _candidate = identity;
      return;
    }
    if (_publishedType == identity && !replaced) return;
    _replacement.accept(sample);
    setState(() {
      _publishedType = identity;
      _result = text;
      _status = 'Scanning';
    });
    if (SettingsService.instance.smart(SmartOption.speakClothing)) {
      _voice.removePendingSpeech('clothing-$_spokenEvent');
      final guide = type == null
          ? 'Centre the whole garment or show the next item.'
          : 'Place the next clothing item.';
      _voice.enqueueSpeech(
        '$text $guide',
        semanticKey: 'clothing-${++_spokenEvent}',
      );
    }
  }

  void _command(String input) {
    switch (input.trim().toLowerCase()) {
      case 'start scanning':
        unawaited(_start());
      case 'stop scanning':
        unawaited(_stop());
      case 'repeat':
      case 'read result':
        _voice.enqueueSpeech(_result ?? 'No result yet.');
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generation++;
    _waitingFrame = null;
    _voice.removePendingSpeech('clothing-$_spokenEvent');
    _camera?.setOnFrameAvailable((_) {});
    unawaited(_camera?.stopImageStream() ?? Future.value());

    unawaited(ClothingClassifier.release());
    _commands.dispose();
    _voice.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.sizeOf(context).height < 700;
    final c = _camera?.controller;
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFD),

      body: SafeArea(
        child: PressAndHoldVoiceRegion(
          controller: _commands,
          enabled: true,
          child: Stack(
            children: [
              Column(
                children: [
                  ScanningHeader(compact: compact),
                  Expanded(
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        compact ? 14 : 18,
                        8,
                        compact ? 14 : 18,
                        12,
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(22),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            AnimatedSwitcher(
                              duration: const Duration(milliseconds: 300),
                              layoutBuilder: (current, previous) => Stack(
                                fit: StackFit.expand,
                                children: [...previous, ?current],
                              ),
                              child:
                                  _scanning &&
                                      c != null &&
                                      c.value.isInitialized
                                  ? CameraPreviewFit(controller: c)
                                  : DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topLeft,
                                          end: Alignment.bottomRight,
                                          stops: [0, .55, 1],
                                          colors: [
                                            Color(0xFF0B1424),
                                            Color(0xFF14203F),
                                            Color(0xFF1B2A5E),
                                          ],
                                        ),
                                      ),
                                      child: Center(
                                        child: Semantics(
                                          header: true,
                                          child: Text(
                                            'Clothing Assistant',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 28,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                            ),
                            if (_scanning)
                              Center(
                                child: FractionallySizedBox(
                                  widthFactor: .4,
                                  heightFactor: .4,
                                  child: IgnorePointer(
                                    child: Container(
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color: Colors.white,
                                          width: 3,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  Container(
                    margin: EdgeInsets.fromLTRB(
                      compact ? 14 : 18,
                      0,
                      compact ? 14 : 18,
                      compact ? 8 : 12,
                    ),
                    padding: EdgeInsets.all(compact ? 12 : 15),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: const Color(0xffe3e8ef)),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: compact ? 40 : 46,
                          height: compact ? 40 : 46,
                          decoration: BoxDecoration(
                            color: const Color(0xffeff5ff),
                            borderRadius: BorderRadius.circular(13),
                          ),
                          child: const Icon(
                            Icons.checkroom,
                            color: Color(0xff175cd3),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _result ?? 'Clothing Assistant',
                                style: const TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xff182230),
                                ),
                              ),
                              Text(
                                _status,
                                style: const TextStyle(
                                  color: Color(0xff475467),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    child: SizedBox(
                      width: double.infinity,
                      height: compact ? 54 : 60,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xff1769e0),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(18),
                          ),
                        ),
                        onPressed: _starting
                            ? null
                            : _scanning
                            ? _stop
                            : _start,
                        icon: const Icon(Icons.camera_alt_outlined),
                        label: Text(
                          _scanning ? 'STOP SCANNING' : 'START SCANNING',
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
              ),
              Positioned.fill(child: VoiceSearchOverlay(controller: _commands)),
              if (!Platform.environment.containsKey('FLUTTER_TEST') &&
                  !SpeechCaptureService.instance.webEngine.isHosted)
                Positioned(
                  left: 0,
                  top: 0,
                  width: 1,
                  height: 1,
                  child: IgnorePointer(
                    child: SpeechCaptureService.instance.webEngine.build(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
