import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:onnxruntime_v2/onnxruntime_v2.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

// LAION Aesthetic Scorer: CLIP ViT-L/14 visual + MLP
// clip_visual.onnx (~1.1GB): loaded from app documents dir (desktop) or skipped (mobile)
// aesthetic_mlp.onnx (3.5MB): bundled as asset
class AestheticScorer {
  static const _mlpAsset = 'assets/models/aesthetic_mlp.onnx';
  static const _clipFileName = 'clip_visual.onnx';
  static const _inputSize = 224;

  // CLIP normalization constants
  static const _mean = [0.48145466, 0.4578275, 0.40821073];
  static const _std = [0.26862954, 0.26130258, 0.27577711];

  OrtSession? _clipSession; // GPU (DirectML / CoreML)
  OrtSession? _mlpSession;

  bool get isAvailable => _mlpSession != null;
  bool get hasClip => _clipSession != null;

  Future<void> init() async {
    OrtEnv.instance.init();
    await _loadMlp();
    await _tryLoadClip();
  }

  OrtSessionOptions _makeSessionOptions() {
    final opts = OrtSessionOptions();
    try {
      if (Platform.isWindows) {
        final ok = opts.appendDirectMLProvider();
        debugPrint(
          '[AestheticScorer] DirectML EP: ${ok ? "OK (GPU)" : "FAILED (CPU fallback)"}',
        );
      } else if (Platform.isMacOS || Platform.isIOS) {
        final ok = opts.appendCoreMLProvider(
          CoreMLFlags.onlyEnableDeviceWithANE,
        );
        debugPrint(
          '[AestheticScorer] CoreML EP: ${ok ? "OK" : "FAILED (CPU fallback)"}',
        );
      }
    } catch (e) {
      debugPrint('[AestheticScorer] GPU EP exception: $e -> CPU fallback');
    }
    return opts;
  }

  Future<void> _loadMlp() async {
    try {
      final bytes = await rootBundle.load(_mlpAsset);
      _mlpSession = OrtSession.fromBuffer(
        bytes.buffer.asUint8List(),
        _makeSessionOptions(),
      );
    } catch (e) {
      _mlpSession = null;
    }
  }

  Future<void> _tryLoadClip() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final path = p.join(dir.path, 'models', _clipFileName);
      debugPrint(
        '[AestheticScorer] clip path: $path  exists=${File(path).existsSync()}',
      );
      if (!File(path).existsSync()) return;
      // OrtSession.fromFile has a UTF-16 path bug on Windows; use fromBuffer
      final bytes = await File(path).readAsBytes();
      _clipSession = OrtSession.fromBuffer(bytes, _makeSessionOptions());
      debugPrint('[AestheticScorer] CLIP GPU loaded OK');
    } catch (e) {
      debugPrint('[AestheticScorer] CLIP GPU load failed: $e');
      _clipSession = null;
    }
  }

  // Score image via GPU session.
  Future<double?> score(img.Image image) async {
    if (_mlpSession == null || _clipSession == null) return null;
    try {
      final input = _preprocess(image);
      final embedding = await _runClip(input, _clipSession!);
      if (embedding == null) return null;
      return await _runMlp(embedding);
    } catch (_) {
      return null;
    }
  }

  // Score using pre-computed CLIP embedding (for batch pipelines)
  Future<double?> scoreEmbedding(Float32List embedding) async {
    if (_mlpSession == null) return null;
    return _runMlp(embedding);
  }

  // Batch score N images in a single GPU call — much higher GPU utilization
  Future<List<double?>> scoreBatch(List<img.Image> images) async {
    if (_mlpSession == null || _clipSession == null || images.isEmpty) {
      return List.filled(images.length, null);
    }
    try {
      final n = images.length;
      final chSize = _inputSize * _inputSize;
      final batchData = Float32List(n * 3 * chSize);
      for (var i = 0; i < n; i++) {
        final slice = _preprocess(images[i]);
        batchData.setRange(i * 3 * chSize, (i + 1) * 3 * chSize, slice);
      }
      final shape = [n, 3, _inputSize, _inputSize];
      final tensor = OrtValueTensor.createTensorWithDataList(batchData, shape);
      final result = await _clipSession!.runAsync(OrtRunOptions(), {
        'image': tensor,
      });
      tensor.release();
      final out = result?[0]?.value;
      if (out == null) return List.filled(n, null);

      // out: List of n embeddings, each 768-dim
      final rows = out as List;
      final scores = <double?>[];
      for (var i = 0; i < n; i++) {
        final row = rows[i] as List;
        final emb = Float32List.fromList(
          row.map((v) => (v as num).toDouble()).toList(),
        );
        scores.add(await _runMlp(emb));
      }
      return scores;
    } catch (_) {
      return List.filled(images.length, null);
    }
  }

  // Batch score using pre-preprocessed Float32List inputs (NCHW, already normalized)
  // Avoids img.decodeImage on the main thread — call this when isolates did the preprocessing
  Future<List<double?>> scoreBatchPreprocessed(List<Float32List> inputs) async {
    if (_mlpSession == null || _clipSession == null || inputs.isEmpty) {
      return List.filled(inputs.length, null);
    }
    try {
      final n = inputs.length;
      final chSize = _inputSize * _inputSize;
      final batchData = Float32List(n * 3 * chSize);
      for (var i = 0; i < n; i++) {
        batchData.setRange(i * 3 * chSize, (i + 1) * 3 * chSize, inputs[i]);
      }
      final shape = [n, 3, _inputSize, _inputSize];
      final tensor = OrtValueTensor.createTensorWithDataList(batchData, shape);
      final result = await _clipSession!.runAsync(OrtRunOptions(), {
        'image': tensor,
      });
      tensor.release();
      final out = result?[0]?.value;
      if (out == null) return List.filled(n, null);

      final rows = out as List;
      final scores = <double?>[];
      for (var i = 0; i < n; i++) {
        final row = rows[i] as List;
        final emb = Float32List.fromList(
          row.map((v) => (v as num).toDouble()).toList(),
        );
        scores.add(await _runMlp(emb));
      }
      return scores;
    } catch (_) {
      return List.filled(inputs.length, null);
    }
  }

  Float32List _preprocess(img.Image image) {
    final resized = img.copyResize(
      image,
      width: _inputSize,
      height: _inputSize,
      interpolation: img.Interpolation.linear,
    );
    // NCHW: (1, 3, 224, 224)
    final data = Float32List(_inputSize * _inputSize * 3);
    final chSize = _inputSize * _inputSize;
    for (var y = 0; y < _inputSize; y++) {
      for (var x = 0; x < _inputSize; x++) {
        final px = resized.getPixel(x, y);
        final idx = y * _inputSize + x;
        data[idx] = (px.r / 255.0 - _mean[0]) / _std[0];
        data[chSize + idx] = (px.g / 255.0 - _mean[1]) / _std[1];
        data[2 * chSize + idx] = (px.b / 255.0 - _mean[2]) / _std[2];
      }
    }
    return data;
  }

  Future<Float32List?> _runClip(Float32List input, OrtSession session) async {
    final shape = [1, 3, _inputSize, _inputSize];
    final tensor = OrtValueTensor.createTensorWithDataList(input, shape);
    final result = await session.runAsync(OrtRunOptions(), {'image': tensor});
    tensor.release();
    final out = result?[0]?.value;
    if (out == null) return null;
    // L2 normalize (already done in ONNX, but just in case)
    final flat = (out as List)
        .expand((e) => e is List ? e : [e])
        .cast<double>()
        .toList();
    return Float32List.fromList(flat.map((v) => v.toDouble()).toList());
  }

  Future<double?> _runMlp(Float32List embedding) async {
    final tensor = OrtValueTensor.createTensorWithDataList(embedding, [1, 768]);
    final result = await _mlpSession!.runAsync(OrtRunOptions(), {
      'embedding': tensor,
    });
    tensor.release();
    final out = result?[0]?.value;
    if (out == null) return null;
    final flat = (out as List).expand((e) => e is List ? e : [e]).toList();
    return (flat.first as num).toDouble();
  }

  // Returns path where clip_visual.onnx should be placed
  static Future<String> clipModelPath() async {
    final dir = await getApplicationDocumentsDirectory();
    return p.join(dir.path, 'models', _clipFileName);
  }

  void dispose() {
    _clipSession?.release();
    _mlpSession?.release();
    _clipSession = null;
    _mlpSession = null;
    OrtEnv.instance.release();
  }
}
