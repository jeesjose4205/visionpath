import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';

/// Callback that receives every dispatched camera frame.
typedef OnFrameAvailable = void Function(CameraImage image);

/// CameraService manages the single CameraController used for preview,
/// image streaming, and inference.
///
/// Orientation pipeline (documented):
/// 1. CameraImage is delivered in sensor coordinates. On Android rear cameras
///    the evidence is landscape (1280x720) while the preview/widget is
///    portrait.
/// 2. The plugin auto-rotates the CameraPreview widget so it is upright in
///    portrait. We do NOT apply a blind Transform.rotate.
/// 3. [imageRotationQuarterTurns] reports the clockwise quarter-turns needed to
///    rotate a captured frame to match the upright portrait preview; the
///    inference service applies that rotation to the model input so detection
///    coordinates share the preview's orientation.
class CameraService with ChangeNotifier {
  CameraDescription? _camera;
  CameraController? _controller;
  bool _isInitializing = false;
  Future<bool>? _initialization;
  String? _errorMessage;
  bool _isImageStreamActive = false;

  // Frame throttling (~5 FPS sampling for inference)
  final int _targetFps = 10;
  int _lastFrameTime = 0;
  int _framesReceived = 0;
  int _lastFrameLogAt = 0;
  int _framesDispatched = 0;

  // Frame processing callback (for navigation AI)
  OnFrameAvailable? _onFrameAvailable;

  // Latest CameraImage for inference
  CameraImage? _latestImage;

  // Watchdog to detect a started-but-silent image stream.
  Timer? _streamWatchdog;

  // True while an async stop is in flight. Guards the start/stop race: a
  // screen that calls startImageStream() right after another screen disposed
  // must wait for the outstanding stop to finish instead of reading the stale
  // "active" flag and never actually starting the stream.
  bool _stopInFlight = false;

  ResolutionPreset _resolution = ResolutionPreset.medium;
  CameraService();

  /// Get the list of available cameras
  Future<List<CameraDescription>> getAvailableCameras() async {
    try {
      return await availableCameras();
    } catch (e) {
      _errorMessage = 'Failed to get cameras: $e';
      notifyListeners();
      return [];
    }
  }

  /// Select the rear/back camera
  Future<bool> selectRearCamera() async {
    try {
      final cameras = await getAvailableCameras();
      if (cameras.isEmpty) {
        _errorMessage = 'No cameras available';
        notifyListeners();
        return false;
      }

      // Prefer the back-facing camera, fall back to the first available.
      _camera = cameras.firstWhere(
        (camera) => camera.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );

      return true;
    } catch (e) {
      _errorMessage = 'Failed to select rear camera: $e';
      notifyListeners();
      return false;
    }
  }

  /// Whether the currently selected camera faces the back.
  bool get isRearFacing => _camera?.lensDirection == CameraLensDirection.back;

  /// Switch between the rear and front camera. The image stream is stopped and
  /// restarted when it was running, and the frame callback installed via
  /// [setOnFrameAvailable] is preserved so inference resumes seamlessly.
  Future<bool> flipCamera() async {
    final targetBack = !isRearFacing;
    final wasStreaming = _controller?.value.isStreamingImages ?? false;

    // Tear down the current controller cleanly.
    _streamWatchdog?.cancel();
    _streamWatchdog = null;
    _isImageStreamActive = false;
    if (_controller != null) {
      try {
        if (_controller!.value.isStreamingImages) {
          await _controller!.stopImageStream();
        }
        await _controller!.dispose();
      } catch (e) {
        print('CAMERA_FLIP_TEARDOWN_FAILED: $e');
      }
      _controller = null;
    }
    _camera = null;

    final cameras = await getAvailableCameras();
    if (cameras.isEmpty) {
      _errorMessage = 'No cameras available';
      notifyListeners();
      return false;
    }
    _camera = cameras.firstWhere(
      (c) => (c.lensDirection == CameraLensDirection.back) == targetBack,
      orElse: () => cameras.first,
    );
    print('CAMERA_FLIP_SELECTED: ${_camera!.lensDirection}');

    final bool ok = await initializeController();
    if (!ok) return false;
    if (wasStreaming) {
      return await startImageStream();
    }
    return true;
  }

  /// Initialize the single CameraController. The image stream is NOT started
  /// here; call [startImageStream] after setting the frame callback so the
  /// callback-linkage can never be missed.
  Future<bool> initializeController() {
    if (_controller?.value.isInitialized == true) return Future.value(true);
    final pending = _initialization;
    if (pending != null) return pending;
    final future = _initializeController();
    _initialization = future;
    return future.whenComplete(() {
      if (identical(_initialization, future)) _initialization = null;
    });
  }

  Future<bool> _initializeController() async {
    final watch = Stopwatch()..start();
    print('CAMERA_INIT_START');
    if (_camera == null && !await selectRearCamera()) {
      _errorMessage = 'No rear camera available.';
      notifyListeners();
      return false;
    }

    _isInitializing = true;
    notifyListeners();

    try {
      _controller = CameraController(
        _camera!,
        _resolution,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420, // YUV required by converter
      );

      await _controller!.initialize();
      print('CAMERA_INIT_SUCCESS elapsed_ms=${watch.elapsedMilliseconds}');
      print('CAMERA_LENS_DIRECTION: ${_controller!.description.lensDirection}');
      print('CAMERA_SENSOR_ORIENTATION: ${_controller!.description.sensorOrientation}');
      print('CAMERA_PREVIEW_SIZE: ${_controller!.value.previewSize}');
      print('CAMERA_ASPECT_RATIO: ${_controller!.value.aspectRatio}');
      print('CAMERA_DEVICE_ORIENTATION: ${_controller!.value.deviceOrientation}');
      print('CAMERA_RECORDING_ORIENTATION: ${_controller!.value.recordingOrientation}');
      print('CAMERA_LOCKED_CAPTURE_ORIENTATION: ${_controller!.value.lockedCaptureOrientation}');
      print('CAMERA_IMAGE_ROTATION_QUARTER_TURNS: $imageRotationQuarterTurns');

      _isInitializing = false;
      _errorMessage = null;
      notifyListeners();
      return true;
    } catch (e) {
      print('CAMERA_INIT_FAILED: $e');
      _isInitializing = false;
      _errorMessage = 'Failed to initialize camera: $e';
      _controller?.dispose();
      _controller = null;
      notifyListeners();
      return false;
    }
  }

  /// The image-stream callback installed on the CameraController.
  ///
  /// IMPORTANT: The body is fully guarded. camera 0.12.1 subscribes to the
  /// frame stream without an error handler; any exception escaping here
  /// silently kills the stream and frames stop arriving forever.
  void _processImageStream(CameraImage image) {
    try {
      _framesReceived++;

      // Always keep the latest frame, throttled or not, so inference never
      // sees a stale/null frame while the camera is producing.
      _latestImage = image;

      final int now = DateTime.now().microsecondsSinceEpoch;

      // Frame stats at most ~once per second. Printing on every platform
      // frame flooded the terminal (~30 fps) on every camera screen.
      if (now - _lastFrameLogAt > 1000000) {
        _lastFrameLogAt = now;
        print('FRAME_TICK: framesReceived=$_framesReceived '
            'dispatched=$_framesDispatched');
      }

      if (now - _lastFrameTime > (1000000 / _targetFps)) {
        _lastFrameTime = now;
        _framesDispatched++;
        _onFrameAvailable?.call(image);
      }
    } catch (e, stack) {
      // Never let errors escape the stream callback.
      print('FRAME_CALLBACK_ERROR: $e');
      print('FRAME_CALLBACK_ERROR_STACK: $stack');
    }
  }

  /// Number of camera frames delivered since stream start.
  int get framesReceived => _framesReceived;

  /// Number of frames dispatched to the navigation callback (post-throttle).
  int get framesDispatched => _framesDispatched;

  /// Get the latest CameraImage for inference.
  CameraImage? get latestImage => _latestImage;

  /// Number of 90-degree clockwise quarter-turns required to orient a captured
  /// frame upright in portrait for this camera. Source => transformation:
  /// sensor orientation (90 on most rear cameras) => rotation in inference.
  int get imageRotationQuarterTurns {
    final int sensorOrientation =
        _controller?.description.sensorOrientation ?? 90;
    return ((sensorOrientation % 360) / 90).round() % 4;
  }

  /// Set the frame processing callback.
  int _lease = 0;
  void monitorScannerFrames() {
    if (_controller == null || !_isImageStreamActive) return;
    final lease = _lease;
    var previous = _framesReceived;
    _streamWatchdog?.cancel();
    _streamWatchdog = Timer.periodic(const Duration(seconds: 4), (timer) async {
      if (lease != _lease || !_isImageStreamActive) { timer.cancel(); return; }
      if (previous != _framesReceived) { previous = _framesReceived; return; }
      timer.cancel();
      await stopImageStream();
      if (_lease != lease + 1 || _controller == null) return;
      for(final delay in [Duration.zero,const Duration(milliseconds:350),const Duration(seconds:1)]) {
        if(delay!=Duration.zero) await Future<void>.delayed(delay);
        if(_lease!=lease+1 || _controller==null) return;
        if(await startImageStream()) {
          if(_lease==lease+1) monitorScannerFrames();
          return;
        }
      }
    });
  }

  void setOnFrameAvailable(OnFrameAvailable callback) {
    _lease++;
    _onFrameAvailable = callback;
  }

  /// Start the image stream. Safe to call multiple times; only acts when the
  /// stream is not already active.
  Future<bool> startImageStream() => _startAtResolution(ResolutionPreset.medium);

  Future<XFile> captureDocument() => _controller!.takePicture();

  Future<bool> startDocumentStream() => _startAtResolution(ResolutionPreset.veryHigh);

  Future<bool> _startAtResolution(ResolutionPreset resolution) async {
    if (_resolution != resolution) {
      await _initialization;
      await stopImageStream();
      final previous = _controller;
      _controller = null;
      await previous?.dispose();
      _resolution = resolution;
      if (resolution == ResolutionPreset.veryHigh) _camera = null;
    }
    if (_controller == null || !_controller!.value.isInitialized) {
      final bool ok = await initializeController();
      if (!ok) return false;
    }

    // A previous screen may have fired an async stopImageStream() that is
    // still draining. Wait for it so the platform stream is not silently
    // killed by a concurrent stop right after this start returns.
    while (_stopInFlight) {
      await Future.delayed(const Duration(milliseconds: 25));
    }

    // Keep our bookkeeping in sync with the camera package state.
    if (_controller!.value.isStreamingImages) {
      _isImageStreamActive = true;
      print('CAMERA_STREAM_ALREADY_ACTIVE');
      _armWatchdog();
      return true;
    }

    try {
      print('CAMERA_STREAM_START');
      await _controller!.startImageStream(_processImageStream);
      _isImageStreamActive = true;
      print('CAMERA_STREAM_STARTED');
      _armWatchdog();
      notifyListeners();
      return true;
    } catch (e) {
      print('CAMERA_STREAM_START_FAILED: $e');
      _errorMessage = 'Failed to start image stream: $e';
      _isImageStreamActive = false;
      notifyListeners();
      return false;
    }
  }

  /// Stop the image stream. Safe to call multiple times.
  Future<bool> stopImageStream() async {
    _lease++;
    _streamWatchdog?.cancel();
    _streamWatchdog = null;

    if (_controller == null || !_controller!.value.isInitialized) {
      _isImageStreamActive = false;
      _stopInFlight = false;
      return true;
    }

    // Clear the active flag immediately so a concurrent startImageStream()
    // cannot short-circuit on the stale flag while this stop is in flight.
    _isImageStreamActive = false;
    _stopInFlight = true;

    // Only invoke the platform stop when the stream is actually streaming.
    if (_controller!.value.isStreamingImages) {
      try {
        print('CAMERA_STREAM_STOP');
        await _controller!.stopImageStream();
        print('CAMERA_STREAM_STOPPED');
        notifyListeners();
        return true;
      } catch (e) {
        print('CAMERA_STREAM_STOP_FAILED: $e');
        notifyListeners();
        return false;
      } finally {
        _stopInFlight = false;
      }
    }

    _stopInFlight = false;
    return true;
  }

  /// Watchdog: if a stream is active but no frames arrive within 3 seconds,
  /// log it loudly so the "latestCameraImage stays null" case is diagnosable.
  void _armWatchdog() {
    _streamWatchdog?.cancel();
    _streamWatchdog = Timer(const Duration(seconds: 3), () {
      if (_isImageStreamActive && _framesReceived == 0) {
        print('CAMERA_STREAM_NO_FRAMES: 0 frames received in 3s after start.');
        _errorMessage = 'Camera is streaming but no frames were received.';
        notifyListeners();
      } else if (_isImageStreamActive) {
        print('CAMERA_STREAM_HEARTBEAT: frames=${_framesReceived} dispatched=${_framesDispatched}');
      }
    });
  }

  /// Get the CameraController for the preview widget.
  CameraController? get controller => _controller;

  /// Check if camera is initialized.
  bool get isInitialized => _controller?.value.isInitialized ?? false;

  /// Check if image stream is active.
  bool get isImageStreamActive => _isImageStreamActive;

  /// Get any error message.
  String? get errorMessage => _errorMessage;

  /// Check if camera is initializing.
  bool get isInitializing => _isInitializing;

  /// Stop the image stream synchronously (used during teardown).
  void _stopImageStreamSync() {
    _lease++;
    _streamWatchdog?.cancel();
    _streamWatchdog = null;
    if (_isImageStreamActive && _controller != null) {
      // Fire-and-forget; the stream may already be stopped.
      unawaited(_controller!.stopImageStream().catchError((dynamic _) {}));
      _isImageStreamActive = false;
    }
  }

  /// Dispose camera resources.
  @override
  void dispose() {
    _stopImageStreamSync();
    _controller?.dispose();
    _controller = null;
    _camera = null;
    _errorMessage = null;
    _onFrameAvailable = null;
    _latestImage = null;
    super.dispose();
  }
}
