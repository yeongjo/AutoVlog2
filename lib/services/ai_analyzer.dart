import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:llama_cpp_dart/llama_cpp_dart.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/clip_analysis.dart'
    show ClipAnalysis, StoryPlan, MediaItem, MediaType;

class AiAnalyzer {
  LlamaModel? _model;
  LlamaContext? _ctx;
  MultimodalContext? _mmCtx;
  Tokenizer? _tokenizer;
  String? _analyzePrompt;
  String? _storyPrompt;
  List<BackendDevice> _devices = const [];
  String _computeBackend = 'CPU';
  bool _isLoaded = false;

  bool get isLoaded => _isLoaded;
  String get computeBackend => _computeBackend;
  bool get hasAccelerator => _devices.any((device) => device.isAccelerator);
  List<BackendDevice> get devices => List.unmodifiable(_devices);

  Future<void> loadModel({
    required String modelPath,
    required String mmprojPath,
    void Function(double progress)? onProgress,
  }) async {
    onProgress?.call(0.1);

    _ensureLlamaLibraryLoaded();
    _devices = LlamaBackends.list();
    _computeBackend = _selectComputeBackend(_devices);

    _analyzePrompt = await rootBundle.loadString(
      'assets/prompts/analyze_clip.txt',
    );
    _storyPrompt = await rootBundle.loadString(
      'assets/prompts/generate_story.txt',
    );

    onProgress?.call(0.3);

    _model = LlamaModel.load(
      ModelParams(path: modelPath, gpuLayers: hasAccelerator ? -1 : 0),
    );

    onProgress?.call(0.6);

    _ctx = LlamaContext.create(
      _model!,
      const ContextParams(nCtx: 8192, nBatch: 512),
    );

    _tokenizer = Tokenizer(_model!.vocab);

    _mmCtx = MultimodalContext.init(
      model: _model!,
      params: MultimodalParams(mmprojPath: mmprojPath),
    );

    onProgress?.call(1.0);
    _isLoaded = true;
  }

  void _ensureLlamaLibraryLoaded() {
    if (LlamaLibrary.isLoaded) return;

    if (Platform.isIOS || Platform.isMacOS) {
      LlamaLibrary.loadFromProcess();
      return;
    }

    if (Platform.isAndroid) {
      LlamaLibrary.load(path: LlamaLibrary.defaultFileName());
      return;
    }

    final libraryPath = p.join(
      File(Platform.resolvedExecutable).parent.path,
      LlamaLibrary.defaultFileName(),
    );
    if (!File(libraryPath).existsSync()) {
      throw LlamaLibraryException(
        'llama native library not found: $libraryPath',
      );
    }

    LlamaLibrary.load(path: libraryPath);
  }

  void dispose() {
    _mmCtx?.dispose();
    _ctx?.dispose();
    _model?.dispose();
    _mmCtx = null;
    _ctx = null;
    _model = null;
    _tokenizer = null;
    _devices = const [];
    _computeBackend = 'CPU';
    _isLoaded = false;
  }

  String _selectComputeBackend(List<BackendDevice> devices) {
    const registryPriority = <String>[
      'HTP',
      'Hexagon',
      'CUDA',
      'Vulkan',
      'OpenCL',
      'Metal',
    ];

    for (final registry in registryPriority) {
      for (final device in devices) {
        if (device.isAccelerator && device.registryName == registry) {
          return '${device.registryName} (${device.description})';
        }
      }
    }

    for (final device in devices) {
      if (device.isAccelerator && device.registryName != 'BLAS') {
        return '${device.registryName} (${device.description})';
      }
    }

    return 'CPU';
  }

  Future<ClipAnalysis> analyzeClip(
    MediaItem item, {
    String? thumbnailPath,
  }) async {
    assert(_isLoaded, 'Model not loaded');

    final imagePath = thumbnailPath ?? item.path;
    final media = LlamaMedia.imageFile(imagePath);
    final marker = MultimodalContext.defaultMarker();
    final userText = '$marker\n${_analyzePrompt!}';
    final prompt = _buildGemmaPrompt(userText);

    final promptTokenCount = _tokenizer!.encode(prompt).length;
    debugPrint(
      '[AI] analyzeClip: ${item.name} | prompt tokens=$promptTokenCount | nCtx=${_ctx!.nCtx}',
    );
    _clearSequence();
    debugPrint('[AI] _clearSequence done');
    final buffer = await _generateWithMedia(prompt, [media], maxTokens: 512);
    final json = _extractJson(buffer);
    return ClipAnalysis.fromJson(json, item);
  }

  Future<StoryPlan> generateStory(List<ClipAnalysis> analyses) async {
    assert(_isLoaded, 'Model not loaded');

    final sceneList = analyses
        .asMap()
        .entries
        .map((e) {
          final i = e.key;
          final a = e.value;
          final sampleNote = a.sampleScenes.isEmpty
              ? ''
              : ', samples:${a.sampleScenes.take(3).join(" / ")}';
          final motionNote = a.item.type == MediaType.video
              ? ', motion:${(a.motionScore ?? 0.5).toStringAsFixed(2)}, shake:${(a.shakeScore ?? 0).toStringAsFixed(2)}'
              : '';
          return '$i. [${a.timeOfDay.name}] ${a.scene} (score:${a.score}, keywords:${a.keywords.join(",")}$motionNote$sampleNote)';
        })
        .join('\n');

    final fullPrompt = '$_storyPrompt\n\nScenes:\n$sceneList';
    final prompt = _buildGemmaPrompt(fullPrompt);

    _clearSequence();
    final tokens = _tokenizer!.encode(prompt);
    final request = Request(
      promptTokens: tokens,
      maxTokens: 512,
      sampler: const SamplerParams(temperature: 0.1, topK: 40),
    );

    final buffer = StringBuffer();
    final generator = Generator(_ctx!, _tokenizer!);
    await for (final event in generator.run(request)) {
      if (event is TokenEvent) {
        buffer.write(event.text);
        if (buffer.length > 2048) break;
      }
    }

    final json = _extractJson(buffer.toString());
    return StoryPlan.fromJson(json).withResolvedClipPaths(analyses);
  }

  Future<String> _generateWithMedia(
    String prompt,
    List<LlamaMedia> media, {
    int maxTokens = 256,
  }) async {
    debugPrint(
      '[AI] evalChunks start | nBatch=${_ctx!.nBatch} nCtx=${_ctx!.nCtx}',
    );
    final nPast = _mmCtx!.evalChunks(
      llamaContext: _ctx!,
      prompt: prompt,
      media: media,
      nPast: 0,
      seqId: 0,
      nBatch: _ctx!.nBatch,
      logitsLast: true,
    );
    debugPrint('[AI] evalChunks done | nPast=$nPast');

    return _sampleAfterPrefill(
      initialPos: nPast,
      maxTokens: maxTokens,
      sampler: const SamplerParams(temperature: 0.1, topK: 40),
    );
  }

  Future<String> _sampleAfterPrefill({
    required int initialPos,
    required int maxTokens,
    required SamplerParams sampler,
  }) async {
    final lib = LlamaLibrary.bindings;
    final batch = LlamaBatch(_ctx!.nBatch);
    final samplerHandle = SamplerFactory.build(sampler, model: _model!);
    final accumulator = Utf8Accumulator();
    final buffer = StringBuffer();

    var pos = initialPos;
    var generated = 0;

    try {
      while (generated < maxTokens) {
        final token = samplerHandle.sample(_ctx!);
        samplerHandle.accept(token);

        if (_model!.vocab.isEog(token)) {
          accumulator.clear();
          break;
        }

        final text = accumulator.accept(_tokenizer!.encodeToken(token));
        buffer.write(text);
        generated++;

        batch.clear();
        batch.add(token, pos, const [0], wantLogits: true);
        final rc = lib.llama_decode(_ctx!.pointer, batch.raw);
        if (rc != 0) {
          throw LlamaDecodeException(
            rc,
            'decode failed during multimodal generation',
          );
        }
        pos++;
      }

      buffer.write(accumulator.flush());
      return buffer.toString();
    } finally {
      samplerHandle.dispose();
      batch.dispose();
    }
  }

  void _clearSequence() {
    final lib = LlamaLibrary.bindings;
    lib.llama_memory_seq_rm(lib.llama_get_memory(_ctx!.pointer), 0, -1, -1);
  }

  String _buildGemmaPrompt(String userMessage) {
    return '<start_of_turn>user\n$userMessage<end_of_turn>\n<start_of_turn>model\n';
  }

  Map<String, dynamic> _extractJson(String text) {
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start == -1 || end == -1 || end <= start) return {};
    try {
      return jsonDecode(text.substring(start, end + 1)) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }
}

class ModelManager {
  static const _modelFilename = 'gemma-4-E2B-it-Q4_K_M.gguf';
  static const _mmprojFilename = 'mmproj-BF16.gguf';

  Future<String> get _modelsDir async {
    final appDir = await getApplicationSupportDirectory();
    final dir = Directory(p.join(appDir.path, 'autovlog_models'));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<bool> areModelsDownloaded() async {
    final dir = await _modelsDir;
    return await File(p.join(dir, _modelFilename)).exists() &&
        await File(p.join(dir, _mmprojFilename)).exists();
  }

  Future<String> modelPath() async => p.join(await _modelsDir, _modelFilename);
  Future<String> mmprojPath() async =>
      p.join(await _modelsDir, _mmprojFilename);

  String get modelHfUrl =>
      'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/gemma-4-E2B-it-Q4_K_M.gguf';
  String get mmprojHfUrl =>
      'https://huggingface.co/unsloth/gemma-4-E2B-it-GGUF/resolve/main/mmproj-BF16.gguf';
}
