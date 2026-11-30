import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../../models/depth_map.dart';
import '../../models/rgb_frame.dart';
import 'depth_alignment.dart';

/// Runs the official MiDaS v2.1 mobile model on a dedicated isolate.
/// Results are relative within a single image, never metric distance.
class MidasWorker {
  Isolate? _isolate;
  SendPort? _commands;
  bool _busy = false;
  bool _closed = false;
  Future<bool>? _initializing;

  Future<bool> initialize() => _initializing ??= _start();

  Future<bool> _start() async {
    ReceivePort? reply;
    try {
      final data = await rootBundle.load('assets/ml/midas_v21_small.tflite');
      if (_closed) return false;
      reply = ReceivePort();
      _isolate = await Isolate.spawn(_worker, [
        reply.sendPort,
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      ]);
      final result = await reply.first.timeout(const Duration(seconds: 45));
      if (_closed || result is! SendPort) {
        _isolate?.kill(priority: Isolate.immediate);
        return false;
      }
      _commands = result;
      return true;
    } catch (_) {
      _isolate?.kill(priority: Isolate.immediate);
      return false;
    } finally {
      reply?.close();
    }
  }

  /// Returns null while busy; callers must discard old results after lifecycle changes.
  Future<DepthMap?> infer(RgbFrame frame) async {
    if (_busy || _closed || _commands == null || frame.isEmpty) return null;
    _busy = true;
    final reply = ReceivePort();
    try {
      _commands!.send([reply.sendPort, frame.width, frame.height, frame.rgb]);
      final result = await reply.first.timeout(const Duration(seconds: 30));
      if (_closed || result is! Float32List) return null;
      return DepthMap(cols: 256, rows: 256, cells: result);
    } catch (_) {
      return null;
    } finally {
      reply.close();
      _busy = false;
    }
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
    interpreter = Interpreter.fromBuffer(
      args[1] as Uint8List,
      options: options,
    );
    final inputShape = interpreter.getInputTensor(0).shape;
    final outputShape = interpreter.getOutputTensor(0).shape;
    if (inputShape.join(',') != '1,256,256,3' ||
        outputShape.join(',') != '1,256,256,1') {
      throw StateError('Unexpected MiDaS tensor shapes');
    }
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
        final width = request[1] as int;
        final height = request[2] as int;
        final rgb = request[3] as Uint8List;
        final side = math.min(width, height);
        final left = (width - side) ~/ 2;
        final top = (height - side) ~/ 2;
        final input = Float32List(256 * 256 * 3);
        for (var y = 0; y < 256; y++) {
          final sy = top + (y * side ~/ 256);
          for (var x = 0; x < 256; x++) {
            final sx = left + (x * side ~/ 256);
            final src = (sy * width + sx) * 3;
            final dst = (y * 256 + x) * 3;
            for (var c = 0; c < 3; c++) {
              input[dst + c] = (rgb[src + c] - 115.0) / 58.0;
            }
          }
        }
        final output = Float32List(256 * 256);
        interpreter!.run(input.buffer, output.buffer);
        outputPort.send(alignSquareDepth(output, width, height));
      } catch (_) {
        outputPort.send(null);
      }
    });
  } catch (_) {
    interpreter?.close();
    reply.send(null);
  }
}
