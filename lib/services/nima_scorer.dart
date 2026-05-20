import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

class NimaScorer {
  static const _modelAsset = 'assets/models/nima.tflite';
  static const _inputSize = 224;

  Interpreter? _interpreter;

  Future<void> init() async {
    _interpreter = await _tryLoadWithGpu() ?? await _tryLoadCpu();
  }

  Future<Interpreter?> _tryLoadWithGpu() async {
    if (!Platform.isAndroid) return null;
    try {
      final opts = InterpreterOptions()..addDelegate(GpuDelegateV2());
      return await Interpreter.fromAsset(_modelAsset, options: opts);
    } catch (_) {
      return null;
    }
  }

  Future<Interpreter?> _tryLoadCpu() async {
    try {
      final opts = InterpreterOptions()..threads = 4;
      return await Interpreter.fromAsset(_modelAsset, options: opts);
    } catch (_) {
      return null;
    }
  }

  bool get isAvailable => _interpreter != null;

  // Returns 0.0~1.0 aesthetic score, or null if model not loaded
  double? scorePreprocessed(Float32List input) {
    if (_interpreter == null) return null;
    try {
      final inputTensor = input.reshape([1, _inputSize, _inputSize, 3]);
      final output = List.filled(10, 0.0).reshape([1, 10]);
      _interpreter!.run(inputTensor, output);
      final dist = output[0] as List<double>;
      var mean = 0.0;
      for (var i = 0; i < 10; i++) {
        mean += (i + 1) * dist[i];
      }
      return ((mean - 1.0) / 9.0).clamp(0.0, 1.0);
    } catch (_) {
      return null;
    }
  }

  double? score(img.Image image) {
    if (_interpreter == null) return null;
    try {
      final resized = img.copyResize(image, width: _inputSize, height: _inputSize);
      final input = _toFloat32List(resized);
      final inputTensor = input.reshape([1, _inputSize, _inputSize, 3]);
      final output = List.filled(10, 0.0).reshape([1, 10]);
      _interpreter!.run(inputTensor, output);
      final dist = output[0] as List<double>;
      // NIMA mean opinion score: weighted sum over ratings 1..10
      var mean = 0.0;
      for (var i = 0; i < 10; i++) {
        mean += (i + 1) * dist[i];
      }
      return ((mean - 1.0) / 9.0).clamp(0.0, 1.0);
    } catch (_) {
      return null;
    }
  }

  Float32List _toFloat32List(img.Image image) {
    final bytes = Float32List(_inputSize * _inputSize * 3);
    var idx = 0;
    for (var y = 0; y < _inputSize; y++) {
      for (var x = 0; x < _inputSize; x++) {
        final px = image.getPixel(x, y);
        // MobileNet normalization: [0,255] → [-1, 1]
        bytes[idx++] = (px.r - 127.5) / 127.5;
        bytes[idx++] = (px.g - 127.5) / 127.5;
        bytes[idx++] = (px.b - 127.5) / 127.5;
      }
    }
    return bytes;
  }

  void dispose() {
    _interpreter?.close();
    _interpreter = null;
  }
}
