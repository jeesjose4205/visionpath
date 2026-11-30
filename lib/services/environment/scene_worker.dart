import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:tflite_flutter/tflite_flutter.dart';

import '../../models/rgb_frame.dart';

class ScenePrediction {
  const ScenePrediction(this.index, this.probability);
  final int index;
  final double probability;
}

/// Places365 ResNet18, kept off the UI isolate; no microphone or network.
class SceneWorker {
  Isolate? _isolate;
  SendPort? _port;
  bool _closed = false, _busy = false;
  Future<bool>? _pending;
  Future<bool> initialize() => _pending ??= _start();
  Future<bool> _start() async {
    ReceivePort? reply;
    try {
      final bytes = await rootBundle.load(
        'assets/ml/places365_resnet18.tflite',
      );
      if (_closed) return false;
      reply = ReceivePort();
      _isolate = await Isolate.spawn(_run, [
        reply.sendPort,
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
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

  Future<ScenePrediction?> infer(RgbFrame frame) async {
    if (_busy || _closed || _port == null || frame.isEmpty) return null;
    _busy = true;
    final reply = ReceivePort();
    try {
      _port!.send([reply.sendPort, frame.width, frame.height, frame.rgb]);
      final result = await reply.first.timeout(const Duration(seconds: 30));
      if (_closed || result is! List || result.length != 2) return null;
      return ScenePrediction(result[0] as int, result[1] as double);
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

void _run(List<Object> args) {
  final reply = args[0] as SendPort;
  Interpreter? model;
  try {
    final options = InterpreterOptions()..threads = 2;
    model = Interpreter.fromBuffer(args[1] as Uint8List, options: options);
    if (model.getInputTensor(0).shape.join(',') != '1,3,224,224' ||
        model.getInputTensor(0).type != TensorType.float32 ||
        model.getOutputTensor(0).shape.join(',') != '1,365' ||
        model.getOutputTensor(0).type != TensorType.float32) {
      throw StateError('scene tensor mismatch');
    }
    final port = ReceivePort();
    reply.send(port.sendPort);
    port.listen((message) {
      if (message == null) {
        model?.close();
        port.close();
        return;
      }
      final request = message as List;
      final out = request[0] as SendPort;
      try {
        final width = request[1] as int,
            height = request[2] as int,
            rgb = request[3] as Uint8List;
        final side = math.min(width, height),
            left = (width - side) ~/ 2,
            top = (height - side) ~/ 2;
        const means = [.485, .456, .406], stds = [.229, .224, .225];
        final input = Float32List(3 * 224 * 224);
        for (var y = 0; y < 224; y++) {
          final sy = top + y * side ~/ 224;
          for (var x = 0; x < 224; x++) {
            final sx = left + x * side ~/ 224;
            final src = (sy * width + sx) * 3;
            for (var c = 0; c < 3; c++) {
              input[c * 224 * 224 + y * 224 + x] =
                  (rgb[src + c] / 255.0 - means[c]) / stds[c];
            }
          }
        }
        final output = Float32List(365);
        model!.run(input.buffer, output.buffer);
        var best = 0;
        for (var i = 0; i < 365; i++) {
          if (!output[i].isFinite) throw StateError('invalid scene logits');
          if (output[i] > output[best]) best = i;
        }
        var denom = 0.0;
        for (final x in output) {
          denom += math.exp(x - output[best]);
        }
        out.send([best, 1.0 / denom]);
      } catch (_) {
        out.send(null);
      }
    });
  } catch (_) {
    model?.close();
    reply.send(null);
  }
}
