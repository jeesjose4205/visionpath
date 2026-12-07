import 'dart:async';
import 'dart:isolate';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:tflite_flutter/tflite_flutter.dart';

import 'metric_depth.dart';
import '../../models/rgb_frame.dart';

/// STMicroelectronics model zoo v4.0.0, FastDepth 224, NYU Depth V2.
/// Quantized RGB / 255 input and direct camera-axis depth in metres.
class MetricDepthWorker {
  Isolate? _isolate;
  SendPort? _commands;
  bool _busy = false;
  int _errors = 0, _starts = 0;
  String lastError = '';
  bool _closed = false;
  Future<bool>? _initializing;

  Future<bool> initialize() async {
    if (_closed) return false;
    if (_commands != null) return true;
    try {
      return await (_initializing ??= _start());
    } finally {
      _initializing = null;
    }
  }

  String lastStatus = 'notInitialized';
  Duration lastInvoke = Duration.zero;
  bool get available => _commands != null;

  Future<bool> _start() async {
    ReceivePort? reply;
    try {
      lastStatus = 'loading';
      _starts++;
      final data = await rootBundle.load('assets/ml/fastdepth224.tflite');
      if (_closed) return false;
      reply = ReceivePort();
      _isolate = await Isolate.spawn(_worker, [
        reply.sendPort,
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ]);
      final result = await reply.first.timeout(const Duration(seconds: 45));
      if (_closed || result is! SendPort) {
        lastStatus = 'initError';
        lastError = result.toString();
        if (kDebugMode)
          debugPrint('VP_DEPTH init=failed attempt=$_starts error=$lastError');
        _isolate?.kill(priority: Isolate.immediate);
        return false;
      }
      _commands = result;
      lastStatus = "ready";
      _errors = 0;
      if (kDebugMode)
        debugPrint(
          'VP_DEPTH init=ready backend=CPU threads=2 attempt=$_starts',
        );
      return true;
    } catch (error) {
      lastStatus = 'initError';
      lastError = error.toString();
      if (kDebugMode)
        debugPrint('VP_DEPTH init=failed attempt=$_starts error=$error');
      _isolate?.kill(priority: Isolate.immediate);
      return false;
    } finally {
      reply?.close();
    }
  }

  /// Returns null while busy; callers must discard old results after lifecycle changes.
  Future<MetricDepthMap?> infer(RgbFrame frame) => _infer(frame, 0);

  Future<MetricDepthMap?> inferCamera(CameraImage frame, int turns) =>
      _infer(frame, turns);

  Future<MetricDepthMap?> _infer(Object frame, int turns) async {
    lastInvoke = Duration.zero;
    if (_busy ||
        _closed ||
        _commands == null ||
        frame is RgbFrame && frame.isEmpty) {
      lastStatus = _busy
          ? 'workerBusy'
          : _commands == null
          ? 'notInitialized'
          : 'emptyRgb';
      return null;
    }
    _busy = true;
    final reply = ReceivePort();
    try {
      _commands!.send([reply.sendPort, frame, turns]);
      final result = await reply.first.timeout(const Duration(seconds: 3));
      if (_closed || result is! List) {
        lastStatus = 'workerStopped';
        return null;
      }
      lastStatus = result[0] as String;
      lastInvoke = Duration(microseconds: result[1] as int);
      if (lastStatus == 'inferenceError') {
        lastError = result.length > 3 ? result[3].toString() : 'unknown';
        if (++_errors == 1 && kDebugMode)
          debugPrint('VP_DEPTH invokeError=$lastError');
        if (_errors >= 3) _retire();
      } else {
        _errors = 0;
      }
      return result[2] as MetricDepthMap?;
    } on TimeoutException {
      lastStatus = "workerWatchdog";
      _retire();
      return null;
    } catch (error) {
      lastError = error.toString();
      if (kDebugMode && _errors == 0) debugPrint('VP_DEPTH workerError=$error');
      if (++_errors >= 3) _retire();
      lastStatus = "workerError";
      return null;
    } finally {
      reply.close();
      _busy = false;
    }
  }

  void _retire() {
    // Allow an in-flight native invocation to return and close the interpreter.
    _commands?.send(null);
    _commands = null;
  }

  void dispose() {
    _closed = true;
    final commands = _commands;
    if (commands == null) {
      _isolate?.kill(priority: Isolate.immediate);
    } else {
      commands.send(null);
    }
    _commands = null;
  }
}

void _worker(List<Object> args) {
  final reply = args[0] as SendPort;
  Interpreter? interpreter;
  try {
    final options = InterpreterOptions()..threads = 2;
    // fromFile lets LiteRT own its mapped weights. The binding's fromBuffer
    // copies model bytes into a native allocation with no disposal handle.
    final directory = Directory.systemTemp.createTempSync(
      'visionpath-fastdepth-',
    );
    final file = File('${directory.path}/fastdepth.tflite');
    try {
      file.writeAsBytesSync(args[1] as Uint8List);
      interpreter = Interpreter.fromFile(file, options: options);
    } finally {
      options.delete();
      // Android keeps the mapping valid after unlinking the private file.
      if (file.existsSync()) file.deleteSync();
      directory.deleteSync();
    }
    final src = interpreter.getInputTensor(0);
    final dst = interpreter.getOutputTensor(0);
    if (src.shape.join(',') != '1,224,224,3' ||
        dst.shape.join(',') != '1,224,224,1' ||
        src.type != TensorType.uint8 ||
        dst.type != TensorType.uint8 ||
        (src.params.scale - 1 / 255).abs() > 0.00001 ||
        src.params.zeroPoint != 0 ||
        (dst.params.scale - 0.071699813).abs() > 0.00001 ||
        dst.params.zeroPoint != 0) {
      throw StateError('Unexpected FastDepth tensor contract');
    }
    if (kDebugMode)
      debugPrint(
        'VP_DEPTH backend=CPU input=${src.shape}/${src.type} '
        'q=${src.params.scale},${src.params.zeroPoint} output=${dst.shape}/${dst.type} '
        'q=${dst.params.scale},${dst.params.zeroPoint}',
      );
    final scale = dst.params.scale;
    final zeroPoint = dst.params.zeroPoint;
    final input = Uint8List(224 * 224 * 3);
    final previousRow = Uint8List(224);

    final port = ReceivePort();
    reply.send(port.sendPort);
    port.listen((message) {
      if (message == null) {
        interpreter?.close();
        port.close();
        return;
      }
      final request = message as List;
      final outputPort = request[0] as SendPort;
      try {
        final frame = request[1];
        final camera = frame is CameraImage ? frame : null;
        final rgb = frame is RgbFrame ? frame : null;
        final turns = (request[2] as int) % 4;
        final width =
            rgb?.width ?? (turns.isOdd ? camera!.height : camera!.width);
        final height =
            rgb?.height ?? (turns.isOdd ? camera!.width : camera!.height);
        if (camera != null &&
            (camera.format.group != ImageFormatGroup.yuv420 ||
                camera.planes.length != 3)) {
          outputPort.send(['unsupportedCameraFormat', 0, null]);
          return;
        }
        final layout = DepthInputLayout(width, height);
        final w = layout.cols, h = layout.rows;
        input.fillRange(0, input.length, 127);
        var edges = 0, lit = 0, darkest = 255, brightest = 0;
        for (var y = 0; y < h; y++) {
          final sy = ((y + 0.5) * height / h).floor();
          var last = 0;
          for (var x = 0; x < w; x++) {
            final sx = ((x + 0.5) * width / w).floor();
            final j = layout.index(x, y) * 3;
            if (rgb != null) {
              final i = (sy * width + sx) * 3;
              input[j] = rgb.rgb[i];
              input[j + 1] = rgb.rgb[i + 1];
              input[j + 2] = rgb.rgb[i + 2];
            } else {
              final image = camera!;
              final (px, py) = switch (turns) {
                1 => (sy, image.height - 1 - sx),
                2 => (image.width - 1 - sx, image.height - 1 - sy),
                3 => (image.width - 1 - sy, sx),
                _ => (sx, sy),
              };
              final planes = image.planes;
              final yp = planes[0], up = planes[1], vp = planes[2];
              final l =
                  yp.bytes[py * yp.bytesPerRow + px * (yp.bytesPerPixel ?? 1)];
              final u =
                  up.bytes[(py ~/ 2) * up.bytesPerRow +
                      (px ~/ 2) * (up.bytesPerPixel ?? 1)] -
                  128;
              final v =
                  vp.bytes[(py ~/ 2) * vp.bytesPerRow +
                      (px ~/ 2) * (vp.bytesPerPixel ?? 1)] -
                  128;
              input[j] = (l + 1.370705 * v).toInt().clamp(0, 255);
              input[j + 1] = (l - .337633 * u - .698001 * v).toInt().clamp(
                0,
                255,
              );
              input[j + 2] = (l + 1.732446 * u).toInt().clamp(0, 255);
            }
            final luminance = (input[j] + 2 * input[j + 1] + input[j + 2]) ~/ 4;
            if (luminance < darkest) darkest = luminance;
            if (luminance > brightest) brightest = luminance;
            if (luminance > 18 && luminance < 246) lit++;
            if (x > 0 && (luminance - last).abs() > 8 ||
                y > 0 && (luminance - previousRow[x]).abs() > 8)
              edges++;
            previousRow[x] = luminance;
            last = luminance;
          }
        }
        if (lit < w * h * 0.20 ||
            (edges < w * h * 0.008 && brightest - darkest < 20)) {
          outputPort.send([
            lit < w * h * .2 ? 'poorExposure' : 'lowTexture',
            0,
            null,
          ]);
          return;
        }
        src.data = input;
        final timer = Stopwatch()..start();
        interpreter!.invoke();
        timer.stop();
        final output = dst.data;
        final meters = layout.decode(output, scale, zeroPoint);
        var status = 'mapReady';
        final map = MetricDepthMap.validated(
          w,
          h,
          meters,
          reject: (why) => status = why,
        );
        outputPort.send([status, timer.elapsedMicroseconds, map]);
      } catch (error) {
        outputPort.send(['inferenceError', 0, null, error.toString()]);
      }
    });
  } catch (error) {
    debugPrint('FastDepth runtime unavailable: $error');
    interpreter?.close();
    reply.send(error.toString());
  }
}
