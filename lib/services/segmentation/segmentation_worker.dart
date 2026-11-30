import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../../models/rgb_frame.dart';

/// ADE20K-32 DeepLab worker. Runs at most one frame at a time off the UI isolate.
class SegmentationWorker {
  Isolate? _isolate;
  SendPort? _port;
  bool _closed = false, _busy = false;
  Future<bool>? _initializing;
  Future<bool> initialize() => _initializing ??= _start();
  Future<bool> _start() async {
    ReceivePort? reply;
    try {
      final data = await rootBundle.load('assets/ml/deeplab_ade20k32.tflite');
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
      _port = result;
      return true;
    } catch (_) {
      _isolate?.kill(priority: Isolate.immediate);
      return false;
    } finally {
      reply?.close();
    }
  }

  Future<Uint8List?> infer(RgbFrame frame) async {
    if (_closed || _busy || _port == null || frame.isEmpty) return null;
    _busy = true;
    final reply = ReceivePort();
    try {
      _port!.send([reply.sendPort, frame.width, frame.height, frame.rgb]);
      final result = await reply.first.timeout(const Duration(seconds: 30));
      return !_closed && result is Uint8List ? result : null;
    } catch (_) {
      return null;
    } finally {
      reply.close();
      _busy = false;
    }
  }

  void dispose() {
    _closed = true;
    final port = _port;
    if (port == null) {
      _isolate?.kill(priority: Isolate.immediate);
    } else {
      port.send(null);
    }
    _port = null;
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
    if (interpreter.getInputTensor(0).shape.join(',') != '1,512,512,3' ||
        interpreter.getInputTensor(0).type != TensorType.int8 ||
        interpreter.getOutputTensor(0).shape.join(',') != '1,512,512' ||
        interpreter.getOutputTensor(0).type != TensorType.float32) {
      throw StateError('Unexpected segmentation tensor shapes');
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
      final outPort = request[0] as SendPort;
      try {
        final width = request[1] as int, height = request[2] as int;
        final rgb = request[3] as Uint8List;
        final input = Uint8List(512 * 512 * 3);
        // Resize the complete upright image using bilinear pixel centers,
        // matching the upstream sample. Input bits represent int8 RGB-128.
        for (var y = 0; y < 512; y++) {
          final fy = ((y + .5) * height / 512 - .5).clamp(0.0, height - 1.0);
          final y0 = fy.floor(), y1 = (y0 + 1).clamp(0, height - 1);
          final wy = fy - y0;
          for (var x = 0; x < 512; x++) {
            final fx = ((x + .5) * width / 512 - .5).clamp(0.0, width - 1.0);
            final x0 = fx.floor(), x1 = (x0 + 1).clamp(0, width - 1);
            final wx = fx - x0, dst = (y * 512 + x) * 3;
            for (var c = 0; c < 3; c++) {
              final a =
                  rgb[(y0 * width + x0) * 3 + c] * (1 - wx) +
                  rgb[(y0 * width + x1) * 3 + c] * wx;
              final b =
                  rgb[(y1 * width + x0) * 3 + c] * (1 - wx) +
                  rgb[(y1 * width + x1) * 3 + c] * wx;
              input[dst + c] = ((a * (1 - wy) + b * wy).round() - 128) & 255;
            }
          }
        }
        final output = Float32List(512 * 512);
        interpreter!.run(input.buffer, output.buffer);
        final mask = Uint8List(512 * 512);
        for (var i = 0; i < mask.length; i++) {
          final value = output[i];
          if (!value.isFinite ||
              value < 0 ||
              value > 31 ||
              value != value.roundToDouble()) {
            throw StateError('Invalid segmentation class');
          }
          mask[i] = value.toInt();
        }
        outPort.send(mask);
      } catch (_) {
        outPort.send(null);
      }
    });
  } catch (_) {
    interpreter?.close();
    reply.send(null);
  }
}
