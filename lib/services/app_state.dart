import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/clip_analysis.dart';
import '../models/timeline_project.dart';
import '../services/ai_analyzer.dart';
import '../services/exif_rating.dart';
import '../services/analysis_cache.dart';
import '../services/edit_decision.dart';
import '../services/frame_extractor.dart';
import '../services/media_scanner.dart';
import '../services/audio_analyzer.dart';
import '../services/renderer.dart';
import '../services/stabilizer_service.dart';
import '../services/motion_analyzer.dart';
import '../services/whisper_transcriber.dart';
import '../services/bpm_analyzer.dart';
import '../services/nima_scorer.dart';
import '../services/aesthetic_scorer.dart';
import '../services/media_item_cache.dart';
import '../services/font_service.dart';
import '../services/timeline_render_adapter.dart';

enum AppStatus { idle, scanning, analyzing, planning, rendering, done, error }

class AppState extends ChangeNotifier {
  static const _kLastFolders = 'last_folders';
  static const _kDeselectedPaths = 'deselected_paths';
  static const _kQualityFilterPercent = 'quality_filter_percent';
  static const _kTargetDurationS = 'target_duration_s';
  static const _kAspectRatioIdx = 'aspect_ratio_idx';
  static const _kRenderResolutionIdx = 'render_resolution_idx';
  static const _kRenderFitModeIdx = 'render_fit_mode_idx';
  static const _kOutputFpsIdx = 'output_fps_idx';
  static const _kBgmPath = 'bgm_path';
  static const _kBgmStartS = 'bgm_start_s';
  static const _kBgmEndS = 'bgm_end_s';
  static const _kBgmAnchorMode = 'bgm_anchor_mode';
  static const _kKeepOriginalAudio = 'keep_original_audio';
  static const _kSubtitleEnabled = 'subtitle_enabled';
  static const _kSubtitleLanguage = 'subtitle_language';
  static const _kSubtitleModel = 'subtitle_model';
  static const _kSubtitleNoSpeechThreshold = 'subtitle_no_speech_threshold';
  static const _kSubtitleTemperature = 'subtitle_temperature';
  static const _kSubtitleCompressionRatio = 'subtitle_compression_ratio';
  static const _kSubtitleVadFilter = 'subtitle_vad_filter';
  static const _kSubtitleSilenceDb = 'subtitle_silence_db';
  static const _kSubtitleFontName = 'subtitle_font_name';
  static const _kSubtitleOutlineEnabled = 'subtitle_outline_enabled';
  static const _kSubtitleOutlineWidth = 'subtitle_outline_width';
  static const _kSubtitleBackgroundEnabled = 'subtitle_background_enabled';
  static const _kStabilizationEnabled = 'stabilization_enabled';
  static const _kStabilizationSmoothness = 'stabilization_smoothness';
  static const _kStabilizationMethod = 'stabilization_method';
  static const _kStabilizationCropBorders = 'stabilization_crop_borders';
  static const _kStabilizationShakeThreshold = 'stabilization_shake_threshold';
  static const _kGfMaxZoom = 'gf_max_zoom';
  static const _kGfZoomWindow = 'gf_zoom_window';
  static const _kGfLensCorrection = 'gf_lens_correction';
  static const _kGfRollingShutter = 'gf_rolling_shutter';
  static const _kVideoRatio = 'video_ratio';
  static const _kLastTimelineProject = 'last_timeline_project_json';

  final _nima = NimaScorer();
  final _aesthetic = AestheticScorer();
  MediaScanner? _scanner;
  final _analyzer = AiAnalyzer();
  final _analysisCache = AnalysisCache();
  final _extractor = FrameExtractor();
  final _audioAnalyzer = AudioAnalyzer();
  final _motionAnalyzer = MotionAnalyzer();
  final _transcriber = WhisperTranscriber();
  final _decider = EditDecision();
  final _renderer = Renderer();
  final _mediaItemCache = MediaItemCache();
  final modelManager = ModelManager();

  SharedPreferences? _prefs;

  AppStatus status = AppStatus.idle;
  double progress = 0.0;
  String statusMessage = '';
  String? errorMessage;

  List<MediaItem> _baseScannedItems = [];
  List<MediaItem> scannedItems = [];
  List<ClipAnalysis> analyses = [];
  EditPlan? editPlan;
  EditPlanEditor? _editPlanEditor;
  EditPlanEditor? get editPlanEditor {
    if (_editPlanEditor == null && editPlan != null) {
      _editPlanEditor = EditPlanEditor.from(editPlan!);
    }
    return _editPlanEditor;
  }

  set editPlanEditor(EditPlanEditor? v) => _editPlanEditor = v;
  String? outputPath;
  TimelineProject? timelineProject;
  bool _hasSavedTimelineProject = false;
  bool get hasSavedTimelineProject => _hasSavedTimelineProject;

  List<String> _lastFolders = [];
  List<String> get lastFolders => _lastFolders;

  Duration _targetDuration = const Duration(seconds: 60);
  Duration get targetDuration => _targetDuration;
  set targetDuration(Duration v) {
    _targetDuration = v;
    _prefs?.setInt(_kTargetDurationS, v.inSeconds);
  }

  VideoAspectRatio _aspectRatio = VideoAspectRatio.portrait;
  VideoAspectRatio get aspectRatio => _aspectRatio;
  set aspectRatio(VideoAspectRatio v) {
    _aspectRatio = v;
    _prefs?.setInt(_kAspectRatioIdx, v.index);
  }

  RenderResolution _renderResolution = RenderResolution.fhd;
  RenderResolution get renderResolution => _renderResolution;
  set renderResolution(RenderResolution v) {
    _renderResolution = v;
    _prefs?.setInt(_kRenderResolutionIdx, v.index);
  }

  RenderFitMode _renderFitMode = RenderFitMode.crop;
  RenderFitMode get renderFitMode => _renderFitMode;
  set renderFitMode(RenderFitMode v) {
    _renderFitMode = v;
    _prefs?.setInt(_kRenderFitModeIdx, v.index);
  }

  OutputFps _outputFps = OutputFps.fps30;
  OutputFps get outputFps => _outputFps;
  set outputFps(OutputFps v) {
    _outputFps = v;
    _prefs?.setInt(_kOutputFpsIdx, v.index);
  }

  String? _bgmPath;
  String? get bgmPath => _bgmPath;
  void setBgmPath(String? path) {
    _bgmPath = path;
    if (path == null) {
      _prefs?.remove(_kBgmPath);
    } else {
      _prefs?.setString(_kBgmPath, path);
    }
    notifyListeners();
  }

  Duration _bgmStartOffset = Duration.zero;
  Duration get bgmStartOffset => _bgmStartOffset;
  set bgmStartOffset(Duration v) {
    _bgmStartOffset = v;
    _prefs?.setInt(_kBgmStartS, v.inSeconds);
  }

  Duration? _bgmEndOffset;
  Duration? get bgmEndOffset => _bgmEndOffset;
  set bgmEndOffset(Duration? v) {
    _bgmEndOffset = v;
    if (v == null) {
      _prefs?.remove(_kBgmEndS);
    } else {
      _prefs?.setInt(_kBgmEndS, v.inSeconds);
    }
  }

  String _bgmAnchorMode = 'start';
  String get bgmAnchorMode => _bgmAnchorMode;
  void setBgmAnchorMode(String value) {
    _bgmAnchorMode = value == 'end' ? 'end' : 'start';
    _prefs?.setString(_kBgmAnchorMode, _bgmAnchorMode);
  }

  bool _keepOriginalAudio = true;
  bool get keepOriginalAudio => _keepOriginalAudio;
  void setKeepOriginalAudio(bool value) {
    _keepOriginalAudio = value;
    _prefs?.setBool(_kKeepOriginalAudio, value);
    notifyListeners();
  }

  bool _subtitleEnabled = false;
  bool get subtitleEnabled => _subtitleEnabled;
  void setSubtitleEnabled(bool value) {
    _subtitleEnabled = value;
    _prefs?.setBool(_kSubtitleEnabled, value);
    notifyListeners();
  }

  String _subtitleLanguage = 'ko';
  String get subtitleLanguage => _subtitleLanguage;
  void setSubtitleLanguage(String value) {
    _subtitleLanguage = value;
    _prefs?.setString(_kSubtitleLanguage, value);
    notifyListeners();
  }

  String _subtitleModel = 'base';
  String get subtitleModel => _subtitleModel;
  void setSubtitleModel(String value) {
    _subtitleModel = value;
    _prefs?.setString(_kSubtitleModel, value);
    notifyListeners();
  }

  double _subtitleNoSpeechThreshold = 0.8;
  double get subtitleNoSpeechThreshold => _subtitleNoSpeechThreshold;
  void setSubtitleNoSpeechThreshold(double value) {
    _subtitleNoSpeechThreshold = value;
    _prefs?.setDouble(_kSubtitleNoSpeechThreshold, value);
    notifyListeners();
  }

  double _subtitleTemperature = 0.0;
  double get subtitleTemperature => _subtitleTemperature;
  void setSubtitleTemperature(double value) {
    _subtitleTemperature = value;
    _prefs?.setDouble(_kSubtitleTemperature, value);
    notifyListeners();
  }

  double _subtitleCompressionRatio = 2.4;
  double get subtitleCompressionRatio => _subtitleCompressionRatio;
  void setSubtitleCompressionRatio(double value) {
    _subtitleCompressionRatio = value;
    _prefs?.setDouble(_kSubtitleCompressionRatio, value);
    notifyListeners();
  }

  bool _subtitleVadFilter = true;
  bool get subtitleVadFilter => _subtitleVadFilter;
  void setSubtitleVadFilter(bool value) {
    _subtitleVadFilter = value;
    _prefs?.setBool(_kSubtitleVadFilter, value);
    notifyListeners();
  }

  double _subtitleSilenceDb = -25.0;
  double get subtitleSilenceDb => _subtitleSilenceDb;
  void setSubtitleSilenceDb(double value) {
    _subtitleSilenceDb = value;
    _prefs?.setDouble(_kSubtitleSilenceDb, value);
    notifyListeners();
  }

  List<String> systemFonts = [];

  Future<void> loadSystemFonts() async {
    systemFonts = await FontService.getSystemFonts();
    notifyListeners();
  }

  String _subtitleFontName = '';
  String get subtitleFontName => _subtitleFontName;
  void setSubtitleFontName(String value) {
    _subtitleFontName = value;
    _prefs?.setString(_kSubtitleFontName, value);
    notifyListeners();
  }

  bool _subtitleOutlineEnabled = true;
  bool get subtitleOutlineEnabled => _subtitleOutlineEnabled;
  void setSubtitleOutlineEnabled(bool value) {
    _subtitleOutlineEnabled = value;
    _prefs?.setBool(_kSubtitleOutlineEnabled, value);
    notifyListeners();
  }

  double _subtitleOutlineWidth = 2.0;
  double get subtitleOutlineWidth => _subtitleOutlineWidth;
  void setSubtitleOutlineWidth(double value) {
    _subtitleOutlineWidth = value;
    _prefs?.setDouble(_kSubtitleOutlineWidth, value);
    notifyListeners();
  }

  bool _subtitleBackgroundEnabled = false;
  bool get subtitleBackgroundEnabled => _subtitleBackgroundEnabled;
  void setSubtitleBackgroundEnabled(bool value) {
    _subtitleBackgroundEnabled = value;
    _prefs?.setBool(_kSubtitleBackgroundEnabled, value);
    notifyListeners();
  }

  Future<void> clearSubtitleCache() async {
    for (var i = 0; i < analyses.length; i++) {
      if (analyses[i].subtitles.isEmpty) continue;
      final cleared = analyses[i].copyWith(
        subtitles: [],
        speechHighlight: null,
      );
      analyses[i] = cleared;
    }
    // Scan all cache files on disk and strip subtitles regardless of sampleOffsets key
    final dir = await getApplicationSupportDirectory();
    final cacheDir = Directory('${dir.path}/analysis_cache');
    if (await cacheDir.exists()) {
      await for (final file in cacheDir.list()) {
        if (file is! File || !file.path.endsWith('.json')) continue;
        try {
          final raw = await file.readAsString();
          final json = jsonDecode(raw) as Map<String, dynamic>?;
          if (json == null) continue;
          final analysis = json['analysis'] as Map<String, dynamic>?;
          if (analysis == null) continue;
          final subs = analysis['subtitles'] as List?;
          if (subs == null || subs.isEmpty) continue;
          analysis['subtitles'] = <dynamic>[];
          analysis['speechHighlight'] = null;
          await file.writeAsString(jsonEncode(json));
        } catch (_) {}
      }
    }
    notifyListeners();
  }

  bool _stabilizationEnabled = false;
  bool get stabilizationEnabled => _stabilizationEnabled;
  void setStabilizationEnabled(bool value) {
    _stabilizationEnabled = value;
    _prefs?.setBool(_kStabilizationEnabled, value);
    notifyListeners();
  }

  double _stabilizationSmoothness = 0.5;
  double get stabilizationSmoothness => _stabilizationSmoothness;

  StabilizationMethod _stabilizationMethod = StabilizationMethod.vidstab;
  StabilizationMethod get stabilizationMethod => _stabilizationMethod;
  void setStabilizationMethod(StabilizationMethod value) {
    _stabilizationMethod = value;
    _prefs?.setString(_kStabilizationMethod, value.name);
    notifyListeners();
  }

  void setStabilizationSmoothness(double value) {
    _stabilizationSmoothness = value;
    _prefs?.setDouble(_kStabilizationSmoothness, value);
    notifyListeners();
  }

  bool _stabilizationCropBorders = true;
  bool get stabilizationCropBorders => _stabilizationCropBorders;
  void setStabilizationCropBorders(bool value) {
    _stabilizationCropBorders = value;
    _prefs?.setBool(_kStabilizationCropBorders, value);
    notifyListeners();
  }

  double _stabilizationShakeThreshold = 0.35;
  double get stabilizationShakeThreshold => _stabilizationShakeThreshold;
  void setStabilizationShakeThreshold(double value) {
    _stabilizationShakeThreshold = value;
    _prefs?.setDouble(_kStabilizationShakeThreshold, value);
    notifyListeners();
  }

  // Gyroflow CLI 고급 옵션
  double _gfMaxZoom = 130.0;
  double get gfMaxZoom => _gfMaxZoom;
  void setGfMaxZoom(double v) {
    _gfMaxZoom = v;
    _prefs?.setDouble(_kGfMaxZoom, v);
    notifyListeners();
  }

  double _gfZoomWindow = 4.0;
  double get gfZoomWindow => _gfZoomWindow;
  void setGfZoomWindow(double v) {
    _gfZoomWindow = v;
    _prefs?.setDouble(_kGfZoomWindow, v);
    notifyListeners();
  }

  double _gfLensCorrection = 1.0;
  double get gfLensCorrection => _gfLensCorrection;
  void setGfLensCorrection(double v) {
    _gfLensCorrection = v;
    _prefs?.setDouble(_kGfLensCorrection, v);
    notifyListeners();
  }

  double _gfRollingShutter = 0.0;
  double get gfRollingShutter => _gfRollingShutter;
  void setGfRollingShutter(double v) {
    _gfRollingShutter = v;
    _prefs?.setDouble(_kGfRollingShutter, v);
    notifyListeners();
  }

  double _qualityFilterPercent = 1.0;
  double get qualityFilterPercent => _qualityFilterPercent;

  void applyQualityFilter(double topPercent) {
    _qualityFilterPercent = topPercent.clamp(0.05, 1.0);
    _prefs?.setDouble(_kQualityFilterPercent, _qualityFilterPercent);
    _reapplyQualityFilter();
    notifyListeners();
  }

  void _reapplyQualityFilter() {
    if (_baseScannedItems.isEmpty) return;

    if (_qualityFilterPercent >= 1.0) {
      scannedItems = List.from(_baseScannedItems);
      return;
    }

    final eligible =
        _baseScannedItems
            .where(
              (e) =>
                  e.type == MediaType.photo &&
                  e.filterReason == null &&
                  !e.pinned &&
                  e.qualityScore != null,
            )
            .toList()
          ..sort((a, b) => b.qualityScore!.compareTo(a.qualityScore!));

    final keepCount = math.max(
      1,
      (eligible.length * _qualityFilterPercent).ceil(),
    );
    final keepPaths = eligible.take(keepCount).map((e) => e.path).toSet();

    scannedItems = _baseScannedItems.map((item) {
      if (item.pinned ||
          item.type != MediaType.photo ||
          item.filterReason != null ||
          item.qualityScore == null) {
        return item;
      }
      return item.copyWith(selected: keepPaths.contains(item.path));
    }).toList();
  }

  /// Resets XMP rating to 0 for all scanned photos.
  Future<Map<String, String>> resetAllPhotoRatings() async {
    final photos = scannedItems
        .where((e) => e.type == MediaType.photo)
        .toList();
    final errors = <String, String>{};
    for (final item in photos) {
      try {
        await ExifRating.ratePhoto(item.path, 0);
      } catch (e) {
        errors[item.name] = e.toString();
      }
    }
    return errors;
  }

  /// Writes XMP rating=1 to all currently selected photos (and matching RAW sidecars).
  Future<Map<String, String>> rateSelectedPhotos() async {
    final photos = scannedItems
        .where((e) => e.selected && e.type == MediaType.photo)
        .toList();
    final errors = <String, String>{};
    for (final item in photos) {
      try {
        await ExifRating.ratePhoto(item.path, 1);
      } catch (e) {
        errors[item.name] = e.toString();
      }
    }
    return errors;
  }

  List<int> get scoreHistogram {
    const buckets = 10;
    final counts = List.filled(buckets, 0);
    for (final item in _baseScannedItems) {
      if (item.type != MediaType.photo ||
          item.qualityScore == null ||
          item.filterReason != null) {
        continue;
      }
      final bucket = (item.qualityScore! * buckets).floor().clamp(
        0,
        buckets - 1,
      );
      counts[bucket]++;
    }
    return counts;
  }

  Future<void> loadPreferences() async {
    await _aesthetic.init();
    // NIMA는 CLIP GPU가 없을 때만 로드 (CLIP이 더 정확하고 이미 VRAM 사용)
    if (!_aesthetic.hasClip) await _nima.init();
    if (_scanner == null) {
      _scanner = MediaScanner(
        nima: _nima.isAvailable ? _nima : null,
        aesthetic: _aesthetic.isAvailable ? _aesthetic : null,
      );
      await _scanner!.init();
    }
    _prefs = await SharedPreferences.getInstance();
    _lastFolders = _prefs!.getStringList(_kLastFolders) ?? [];
    _targetDuration = Duration(
      seconds: _prefs!.getInt(_kTargetDurationS) ?? 60,
    );
    _aspectRatio =
        VideoAspectRatio.values[_prefs!.getInt(_kAspectRatioIdx) ??
            VideoAspectRatio.portrait.index];
    _renderResolution =
        RenderResolution.values[_prefs!.getInt(_kRenderResolutionIdx) ??
            RenderResolution.fhd.index];
    _renderFitMode = RenderFitMode
        .values[_prefs!.getInt(_kRenderFitModeIdx) ?? RenderFitMode.crop.index];
    _outputFps = OutputFps
        .values[_prefs!.getInt(_kOutputFpsIdx) ?? OutputFps.fps30.index];
    _bgmPath = _prefs!.getString(_kBgmPath);
    _bgmStartOffset = Duration(seconds: _prefs!.getInt(_kBgmStartS) ?? 0);
    final bgmEndS = _prefs!.getInt(_kBgmEndS);
    _bgmEndOffset = bgmEndS != null ? Duration(seconds: bgmEndS) : null;
    _bgmAnchorMode = _prefs!.getString(_kBgmAnchorMode) == 'end'
        ? 'end'
        : 'start';
    _keepOriginalAudio = _prefs!.getBool(_kKeepOriginalAudio) ?? true;
    _subtitleEnabled = _prefs!.getBool(_kSubtitleEnabled) ?? false;
    _subtitleLanguage = _prefs!.getString(_kSubtitleLanguage) ?? 'ko';
    _subtitleModel = _prefs!.getString(_kSubtitleModel) ?? 'base';
    _subtitleNoSpeechThreshold =
        _prefs!.getDouble(_kSubtitleNoSpeechThreshold) ?? 0.8;
    _subtitleTemperature = _prefs!.getDouble(_kSubtitleTemperature) ?? 0.0;
    _subtitleCompressionRatio =
        _prefs!.getDouble(_kSubtitleCompressionRatio) ?? 2.4;
    _subtitleVadFilter = _prefs!.getBool(_kSubtitleVadFilter) ?? true;
    _subtitleSilenceDb = _prefs!.getDouble(_kSubtitleSilenceDb) ?? -25.0;
    _subtitleFontName = _prefs!.getString(_kSubtitleFontName) ?? '';
    _subtitleOutlineEnabled = _prefs!.getBool(_kSubtitleOutlineEnabled) ?? true;
    _subtitleOutlineWidth = _prefs!.getDouble(_kSubtitleOutlineWidth) ?? 2.0;
    _subtitleBackgroundEnabled =
        _prefs!.getBool(_kSubtitleBackgroundEnabled) ?? false;
    _stabilizationEnabled = _prefs!.getBool(_kStabilizationEnabled) ?? false;
    _stabilizationSmoothness =
        _prefs!.getDouble(_kStabilizationSmoothness) ?? 0.5;
    final methodName = _prefs!.getString(_kStabilizationMethod);
    _stabilizationMethod = StabilizationMethod.values.firstWhere(
      (m) => m.name == methodName,
      orElse: () => StabilizationMethod.vidstab,
    );
    _stabilizationCropBorders =
        _prefs!.getBool(_kStabilizationCropBorders) ?? true;
    _stabilizationShakeThreshold =
        _prefs!.getDouble(_kStabilizationShakeThreshold) ?? 0.35;
    _gfMaxZoom = _prefs!.getDouble(_kGfMaxZoom) ?? 130.0;
    _gfZoomWindow = _prefs!.getDouble(_kGfZoomWindow) ?? 4.0;
    _gfLensCorrection = _prefs!.getDouble(_kGfLensCorrection) ?? 1.0;
    _gfRollingShutter = _prefs!.getDouble(_kGfRollingShutter) ?? 0.0;
    _qualityFilterPercent = _prefs!.getDouble(_kQualityFilterPercent) ?? 1.0;
    _videoRatio = _prefs!.containsKey(_kVideoRatio)
        ? _prefs!.getDouble(_kVideoRatio)
        : null;
    final timelineJson = _prefs!.getString(_kLastTimelineProject);
    if (timelineJson != null) {
      try {
        timelineProject = TimelineProject.fromJson(
          Map<String, Object?>.from(jsonDecode(timelineJson) as Map),
        );
        _hasSavedTimelineProject = true;
      } catch (_) {
        timelineProject = null;
        _hasSavedTimelineProject = false;
        await _prefs!.remove(_kLastTimelineProject);
      }
    }
    notifyListeners();
    loadSystemFonts();

    if (_lastFolders.isNotEmpty) {
      await scanFolders(_lastFolders);
    }
  }

  bool _whisperAvailable = false;
  bool get whisperAvailable => _whisperAvailable;

  Future<void> checkWhisper() async {
    _whisperAvailable = await _transcriber.isAvailable();
    notifyListeners();
  }

  bool get modelLoaded => _analyzer.isLoaded;
  String get computeBackend => _analyzer.computeBackend;

  int get selectedItemCount =>
      scannedItems.where((item) => item.selected).length;
  int get excludedItemCount => scannedItems.length - selectedItemCount;

  int get selectedVideoCount => scannedItems
      .where((item) => item.selected && item.type == MediaType.video)
      .length;
  int get selectedPhotoCount => scannedItems
      .where((item) => item.selected && item.type == MediaType.photo)
      .length;

  // null = auto (mirror input ratio), 0.0~1.0 = manual video fraction
  double? _videoRatio;
  double? get videoRatio => _videoRatio;
  void setVideoRatio(double? ratio) {
    _videoRatio = ratio;
    if (ratio == null) {
      _prefs?.remove(_kVideoRatio);
    } else {
      _prefs?.setDouble(_kVideoRatio, ratio);
    }
    notifyListeners();
  }

  Future<void> loadModel() async {
    final modelPath = await modelManager.modelPath();
    final mmprojPath = await modelManager.mmprojPath();

    await _analyzer.loadModel(
      modelPath: modelPath,
      mmprojPath: mmprojPath,
      onProgress: (p) {
        progress = p;
        final backend = _analyzer.computeBackend;
        final backendSuffix = backend == 'CPU' ? '' : ' ($backend)';
        statusMessage = 'AI 모델 로딩 중$backendSuffix... ${(p * 100).toInt()}%';
        notifyListeners();
      },
    );
    notifyListeners();
  }

  Future<void> scanFolders(List<String> folderPaths) async {
    _lastFolders = folderPaths;
    _prefs?.setStringList(_kLastFolders, folderPaths);
    // 파이프라인 실행 중에는 상태 리셋 금지 (race condition 방지)
    if (status == AppStatus.analyzing ||
        status == AppStatus.planning ||
        status == AppStatus.rendering) {
      return;
    }
    errorMessage = null;
    analyses = [];
    editPlan = null;
    editPlanEditor = null;
    outputPath = null;

    // 캐시 히트: 파일 목록/mtime이 동일하면 즉시 복원
    final cached = await _mediaItemCache.load(folderPaths);
    if (cached != null && cached.isNotEmpty) {
      _baseScannedItems = cached;
      _applyPersistedSelection();
      _reapplyQualityFilter();
      status = AppStatus.idle;
      progress = 0.0;
      statusMessage = '선택된 미디어 $selectedItemCount개';
      notifyListeners();
      return;
    }

    status = AppStatus.scanning;
    statusMessage = '사진 필터링 중...';
    progress = 0.0;
    scannedItems = [];
    _baseScannedItems = [];
    notifyListeners();

    try {
      _baseScannedItems = await _scanner!.scanFolders(
        folderPaths,
        onProgress: (p, msg) {
          progress = p;
          statusMessage = msg;
          notifyListeners();
        },
      );
      if (_baseScannedItems.isEmpty) {
        throw Exception('폴더에 사진/영상이 없습니다.');
      }
      _applyPersistedSelection();
      _reapplyQualityFilter();
      status = AppStatus.idle;
      progress = 0.0;
      statusMessage = '선택된 미디어 $selectedItemCount개';
      notifyListeners();
      unawaited(_mediaItemCache.save(folderPaths, _baseScannedItems));
    } catch (e) {
      status = AppStatus.error;
      errorMessage = e.toString();
      notifyListeners();
    }
  }

  void setGroupSelected(List<String> paths, bool selected) {
    final pathSet = paths.toSet();
    _baseScannedItems = _baseScannedItems
        .map(
          (item) => pathSet.contains(item.path)
              ? item.copyWith(selected: selected, clearFilterReason: selected)
              : item,
        )
        .toList();
    scannedItems = scannedItems
        .map(
          (item) => pathSet.contains(item.path)
              ? item.copyWith(selected: selected, clearFilterReason: selected)
              : item,
        )
        .toList();
    _saveDeselectedPaths();
    notifyListeners();
  }

  void setItemSelected(String path, bool selected) {
    _baseScannedItems = _baseScannedItems
        .map(
          (item) => item.path == path
              ? item.copyWith(selected: selected, clearFilterReason: selected)
              : item,
        )
        .toList();
    scannedItems = scannedItems
        .map(
          (item) => item.path == path
              ? item.copyWith(selected: selected, clearFilterReason: selected)
              : item,
        )
        .toList();
    _saveDeselectedPaths();
    notifyListeners();
  }

  void _applyPersistedSelection() {
    final deselected = (_prefs?.getStringList(_kDeselectedPaths) ?? []).toSet();
    if (deselected.isEmpty) return;
    _baseScannedItems = _baseScannedItems
        .map(
          (item) => deselected.contains(item.path)
              ? item.copyWith(selected: false)
              : item,
        )
        .toList();
  }

  void _saveDeselectedPaths() {
    final deselected = _baseScannedItems
        .where((item) => !item.selected && !item.pinned)
        .map((item) => item.path)
        .toList();
    _prefs?.setStringList(_kDeselectedPaths, deselected);
  }

  void setItemPinned(String path, bool pinned) {
    _baseScannedItems = _baseScannedItems
        .map(
          (item) => item.path == path
              ? item.copyWith(
                  pinned: pinned,
                  selected: true,
                  clearFilterReason: pinned,
                )
              : item,
        )
        .toList();
    _reapplyQualityFilter();
    notifyListeners();
  }

  Future<void> runPipeline(List<String> folderPaths) async {
    try {
      errorMessage = null;
      debugPrint(
        '[AppState] runPipeline START: scannedItems=${scannedItems.length}, selected=$selectedItemCount',
      );

      if (scannedItems.isEmpty) {
        status = AppStatus.scanning;
        statusMessage = '사진 필터링 중...';
        progress = 0.0;
        notifyListeners();

        scannedItems = await _scanner!.scanFolders(
          folderPaths,
          onProgress: (p, msg) {
            progress = p;
            statusMessage = msg;
            notifyListeners();
          },
        );
      }
      if (scannedItems.isEmpty) {
        throw Exception('폴더에 사진/영상이 없습니다.');
      }

      final selectedItems = scannedItems
          .where((item) => item.selected)
          .toList();
      debugPrint('[AppState] selectedItems=${selectedItems.length}');
      if (selectedItems.isEmpty) {
        throw Exception('선택된 사진/영상이 없습니다.');
      }

      // 2. Analyze
      status = AppStatus.analyzing;
      analyses = [];
      final sampleOffsetsByPath = <String, List<Duration>>{};
      notifyListeners();

      // 2a-pre. Whisper 자막 수집 → loadModel → llama 분석 순서로
      // llama를 분석 직전에 로드해서 whisper가 GPU 전부 사용할 수 있게 함
      // aesthetic/nima도 해제해서 Gemma에 VRAM 최대 확보
      _analyzer.dispose();
      _aesthetic.dispose();
      _nima.dispose();

      final subtitlesByPath = <String, List<SubtitleSegment>>{};
      if (_subtitleEnabled && _whisperAvailable) {
        final videoItems = selectedItems
            .where((item) => item.type == MediaType.video)
            .toList();
        // Pre-check which clips already have subtitles cached
        final cachedSubs = <String, List<SubtitleSegment>>{};
        for (final item in videoItems) {
          final c = await _analysisCache.read(item, sampleOffsets: const []);
          if (c != null && c.subtitles.isNotEmpty) {
            cachedSubs[item.path] = c.subtitles;
          }
        }
        final needsTranscription = videoItems
            .where((item) => !cachedSubs.containsKey(item.path))
            .toList();
        // Use cached subtitles directly
        subtitlesByPath.addAll(cachedSubs);

        for (var i = 0; i < needsTranscription.length; i++) {
          final item = needsTranscription[i];
          statusMessage =
              '자막 생성 중 ${i + 1}/${needsTranscription.length}: ${item.name}';
          progress = i / needsTranscription.length;
          notifyListeners();
          final segments = await _transcriber.transcribe(
            item.path,
            language: _subtitleLanguage,
            model: _subtitleModel,
            noSpeechThreshold: _subtitleNoSpeechThreshold,
            temperature: _subtitleTemperature,
            compressionRatioThreshold: _subtitleCompressionRatio,
            vadFilter: _subtitleVadFilter,
            silenceDb: _subtitleSilenceDb,
            onProgress: (sub) {
              progress = (i + sub) / needsTranscription.length;
              notifyListeners();
            },
          );
          if (segments.isNotEmpty) subtitlesByPath[item.path] = segments;
        }
      }

      // 캐시 사전 확인 — 캐시 미스가 있을 때만 Gemma 로드
      final samplesByPath = <String, List<FrameSample>>{};
      final cachedAnalyses = <String, ClipAnalysis>{};
      final needsAnalysis = <MediaItem>[];
      for (final item in selectedItems) {
        final List<FrameSample> samples;
        if (item.type == MediaType.video) {
          samples = item.duration == null
              ? <FrameSample>[]
              : await _extractor.extractSamples(item.path, item.duration!);
        } else {
          samples = const [];
        }
        samplesByPath[item.path] = samples;
        final offsets = samples.map((s) => s.offset).toList();
        sampleOffsetsByPath[item.path] = offsets;
        final cached = await _analysisCache.read(item, sampleOffsets: offsets);
        if (cached != null) {
          // Re-apply qualityScore blending for photos (cache stores raw AI score).
          if (item.type == MediaType.photo && item.qualityScore != null) {
            final qs = (item.qualityScore! * 10).round();
            final blended = ((cached.score * 0.4) + (qs * 0.6)).round().clamp(
              0,
              10,
            );
            cachedAnalyses[item.path] = cached.copyWith(score: blended);
          } else {
            cachedAnalyses[item.path] = cached;
          }
        } else {
          needsAnalysis.add(item);
        }
      }

      if (needsAnalysis.isNotEmpty) {
        await loadModel();
      }

      final freshAnalyses = <String, ClipAnalysis>{};
      for (var i = 0; i < needsAnalysis.length; i++) {
        final item = needsAnalysis[i];
        statusMessage =
            'AI 분석 중 ${i + 1}/${needsAnalysis.length}: ${item.name}';
        progress = i / needsAnalysis.length;
        notifyListeners();

        final samples = samplesByPath[item.path]!;
        if (item.type == MediaType.video && samples.isNotEmpty) {
          final sampleAnalyses = <ClipAnalysis>[];
          FrameSample? bestSample;

          for (var j = 0; j < samples.length; j++) {
            statusMessage =
                'AI 분석 중 ${i + 1}/${needsAnalysis.length}: ${item.name} (${j + 1}/${samples.length})';
            notifyListeners();

            final sample = samples[j];
            final analysis = await _analyzer.analyzeClip(
              item,
              thumbnailPath: sample.path,
            );
            sampleAnalyses.add(analysis);
            final bestScore = sampleAnalyses
                .map((a) => a.score)
                .reduce((a, b) => a > b ? a : b);
            if (analysis.score >= bestScore) {
              bestSample = sample;
            }
          }

          final analysis = _mergeVideoSamples(
            item,
            sampleAnalyses,
            samples,
            bestSample!,
          );
          freshAnalyses[item.path] = analysis;
          await _analysisCache.write(
            analysis,
            sampleOffsets: sampleOffsetsByPath[item.path]!,
          );
        } else {
          var analysis = await _analyzer.analyzeClip(item);
          analysis.thumbnailPath = item.path;
          // Blend NIMA/CLIP pre-score into AI score for photos.
          // qualityScore (0.0–1.0) is reliable for photos; AI alone can be too strict.
          if (item.qualityScore != null) {
            final qs = (item.qualityScore! * 10).round();
            final blended = ((analysis.score * 0.4) + (qs * 0.6)).round().clamp(
              0,
              10,
            );
            analysis = analysis.copyWith(score: blended);
          }
          freshAnalyses[item.path] = analysis;
          await _analysisCache.write(analysis, sampleOffsets: const []);
        }
      }

      // selectedItems 순서 유지하며 analyses 조립
      for (final item in selectedItems) {
        final analysis = cachedAnalyses[item.path] ?? freshAnalyses[item.path];
        if (analysis != null) analyses.add(analysis);
      }

      // AI 분석 완료 → Gemma 해제 후 aesthetic/nima 재초기화
      _analyzer.dispose();
      await _aesthetic.init();
      if (!_aesthetic.hasClip) await _nima.init();

      // 2b+2c. Audio highlight + motion score detection (parallel per clip)
      final videoAnalyses = analyses
          .where((a) => a.item.type == MediaType.video)
          .toList();

      statusMessage = '오디오/모션 분석 중...';
      notifyListeners();

      final audioResults = <String, Duration?>{};
      final motionResults = <String, MotionAnalysis?>{};

      await Future.wait(
        videoAnalyses.map((a) async {
          final needsAudio = a.audioHighlightStart == null;
          final needsMotion =
              a.motionScore == null ||
              a.shakeScore == null ||
              (a.shakeScore == 0.0 && a.motionScore == 0.0);

          final results = await Future.wait([
            needsAudio
                ? _audioAnalyzer.detectHighlight(a.item.path)
                : Future.value(null),
            needsMotion
                ? _motionAnalyzer
                      .analyze(a.item.path)
                      .then<MotionAnalysis?>((r) => r)
                      .catchError((_) => null)
                : Future.value(null),
          ]);

          if (needsAudio) {
            audioResults[a.item.path] = results[0] as Duration?;
          }
          if (needsMotion) {
            motionResults[a.item.path] = results[1] as MotionAnalysis?;
          }
        }),
      );

      for (var i = 0; i < analyses.length; i++) {
        final a = analyses[i];
        if (a.item.type != MediaType.video) continue;

        final audioTs = audioResults[a.item.path];
        final motion = motionResults[a.item.path];

        ClipAnalysis updated = a;
        if (audioTs != null) {
          updated = updated.copyWith(audioHighlightStart: audioTs);
        }
        if (motion != null) {
          final aiScore = updated.score;
          final videoQuality =
              ((aiScore / 10.0) * 0.6 +
                      motion.motionScore * 0.2 -
                      motion.shakeScore * 0.2)
                  .clamp(0.0, 1.0);
          updated = updated.copyWith(
            item: updated.item.copyWith(qualityScore: videoQuality),
            motionScore: motion.motionScore,
            shakeScore: motion.shakeScore,
          );
        }

        if (!identical(updated, a)) {
          analyses[i] = updated;
          await _analysisCache.write(
            updated,
            sampleOffsets: sampleOffsetsByPath[a.item.path] ?? const [],
          );
        }
      }

      // 2d. 자막 데이터 분석 결과에 병합 (Whisper는 2a-pre에서 이미 실행됨)
      for (final entry in subtitlesByPath.entries) {
        final idx = analyses.indexWhere((x) => x.item.path == entry.key);
        if (idx == -1) continue;
        final existing = analyses[idx];
        // Gemma가 speech_highlight를 반환했으면 유지, 없으면 휴리스틱으로 계산
        final highlight =
            existing.speechHighlight ??
            _speechHighlightFromSubtitles(entry.value);
        analyses[idx] = existing.copyWith(
          subtitles: entry.value,
          speechHighlight: highlight,
        );
        await _analysisCache.write(
          analyses[idx],
          sampleOffsets: sampleOffsetsByPath[entry.key] ?? const [],
        );
      }

      // 3. Story plan
      status = AppStatus.planning;
      statusMessage = '스토리 구성 중...';
      progress = 0.9;
      notifyListeners();

      // BGM BPM 분석
      BeatAnalysis? beatAnalysis;
      if (_bgmPath != null) {
        statusMessage = 'BGM BPM 분석 중...';
        notifyListeners();
        beatAnalysis = await BpmAnalyzer().analyze(
          _bgmPath!,
          startOffset: bgmStartOffset,
        );
      }

      debugPrint('[AppState] planning: analyses.length=${analyses.length}');
      // generateStory parses clip_indices against this stable usable order,
      // then stores clip paths so later edit reordering does not move labels.
      final usable = _decider.sortUsable(analyses);
      debugPrint('[AppState] planning: usable.length=${usable.length}');
      final story = await _analyzer.generateStory(usable);
      editPlan = _decider.decide(
        analyses: analyses,
        story: story,
        targetDuration: targetDuration,
        beatAnalysis: beatAnalysis,
        videoRatio: _videoRatio,
      );
      editPlanEditor = EditPlanEditor.from(editPlan!);

      // 4. Render
      status = AppStatus.rendering;
      notifyListeners();

      outputPath = await _renderer.render(
        editPlan!,
        bgmPath: _bgmPath,
        bgmStartOffset: bgmStartOffset,
        bgmEndOffset: bgmEndOffset,
        keepOriginalAudio: _keepOriginalAudio,
        aspectRatio: aspectRatio,
        resolution: renderResolution,
        fitMode: renderFitMode,
        stabilizationEnabled: _stabilizationEnabled,
        stabilizationSmoothness: _stabilizationSmoothness,
        stabilizationMethod: _stabilizationMethod,
        stabilizationCropBorders: _stabilizationCropBorders,
        stabilizationShakeThreshold: _stabilizationShakeThreshold,
        gfMaxZoom: _gfMaxZoom,
        gfZoomWindow: _gfZoomWindow,
        gfLensCorrection: _gfLensCorrection,
        gfRollingShutter: _gfRollingShutter,
        subtitleEnabled: _subtitleEnabled,
        subtitleFontName: _subtitleFontName,
        subtitleOutlineEnabled: _subtitleOutlineEnabled,
        subtitleOutlineWidth: _subtitleOutlineWidth,
        subtitleBackgroundEnabled: _subtitleBackgroundEnabled,
        outputFps: _outputFps,
        onProgress: (p, msg) {
          progress = p;
          statusMessage = msg;
          notifyListeners();
        },
      );

      status = AppStatus.done;
      statusMessage = '완성!';
      notifyListeners();
    } catch (e) {
      status = AppStatus.error;
      errorMessage = e.toString();
      notifyListeners();
    }
  }

  void reorderClip(int oldIndex, int newIndex) {
    editPlanEditor?.reorder(oldIndex, newIndex);
    notifyListeners();
  }

  void removeClip(int index) {
    editPlanEditor?.remove(index);
    notifyListeners();
  }

  void trimClip(int index, Duration start, Duration duration) {
    editPlanEditor?.trimClip(index, start, duration);
    notifyListeners();
  }

  void updateSubtitle(
    int clipIndex,
    int subtitleIndex,
    SubtitleSegment updated,
  ) {
    editPlanEditor?.updateSubtitle(clipIndex, subtitleIndex, updated);
    notifyListeners();
  }

  void beginRerender(EditPlan updatedPlan) {
    editPlan = updatedPlan;
    editPlanEditor = EditPlanEditor.from(updatedPlan);
    status = AppStatus.rendering;
    outputPath = null;
    errorMessage = null;
    progress = 0.0;
    statusMessage = '렌더링 준비 중...';
    notifyListeners();
    _doRender();
  }

  void beginTimelineRerender(TimelineProject project) {
    final currentPlan = editPlan;
    if (currentPlan == null) {
      status = AppStatus.error;
      errorMessage = '기존 편집 계획이 없어 타임라인을 렌더링할 수 없습니다.';
      notifyListeners();
      return;
    }

    try {
      timelineProject = project;
      final renderInput = TimelineRenderAdapter.toRenderInput(
        project,
        currentPlan,
      );
      _beginRerender(
        renderInput.editPlan,
        useBgmOverrides: true,
        bgmPathOverride: renderInput.music?.path,
        bgmStartOffsetOverride: renderInput.music?.sourceStart,
        bgmEndOffsetOverride: renderInput.music?.sourceDuration,
        bgmTimelineStartOverride:
            renderInput.music?.timelineStart ?? Duration.zero,
      );
    } catch (e) {
      status = AppStatus.error;
      errorMessage = e.toString();
      notifyListeners();
    }
  }

  void saveTimelineProject(TimelineProject project) {
    timelineProject = project;
    _prefs?.setString(_kLastTimelineProject, jsonEncode(project.toJson()));
    _hasSavedTimelineProject = true;
    notifyListeners();
  }

  Future<TimelineProject?> loadSavedTimelineProject() async {
    final prefs = _prefs ?? await SharedPreferences.getInstance();
    _prefs ??= prefs;
    final timelineJson = prefs.getString(_kLastTimelineProject);
    if (timelineJson == null) {
      timelineProject = null;
      _hasSavedTimelineProject = false;
      notifyListeners();
      return null;
    }

    try {
      final project = TimelineProject.fromJson(
        Map<String, Object?>.from(jsonDecode(timelineJson) as Map),
      );
      timelineProject = project;
      _hasSavedTimelineProject = true;
      notifyListeners();
      return project;
    } catch (_) {
      timelineProject = null;
      _hasSavedTimelineProject = false;
      await prefs.remove(_kLastTimelineProject);
      notifyListeners();
      return null;
    }
  }

  void _beginRerender(
    EditPlan updatedPlan, {
    bool useBgmOverrides = false,
    String? bgmPathOverride,
    Duration? bgmStartOffsetOverride,
    Duration? bgmEndOffsetOverride,
    Duration bgmTimelineStartOverride = Duration.zero,
  }) {
    editPlan = updatedPlan;
    editPlanEditor = EditPlanEditor.from(updatedPlan);
    status = AppStatus.rendering;
    outputPath = null;
    errorMessage = null;
    progress = 0.0;
    statusMessage = '렌더링 준비 중...';
    notifyListeners();
    _doRender(
      useBgmOverrides: useBgmOverrides,
      bgmPathOverride: bgmPathOverride,
      bgmStartOffsetOverride: bgmStartOffsetOverride,
      bgmEndOffsetOverride: bgmEndOffsetOverride,
      bgmTimelineStartOverride: bgmTimelineStartOverride,
    );
  }

  Future<void> _doRender({
    bool useBgmOverrides = false,
    String? bgmPathOverride,
    Duration? bgmStartOffsetOverride,
    Duration? bgmEndOffsetOverride,
    Duration bgmTimelineStartOverride = Duration.zero,
  }) async {
    try {
      outputPath = await _renderer.render(
        editPlan!,
        bgmPath: useBgmOverrides ? bgmPathOverride : _bgmPath,
        bgmStartOffset: useBgmOverrides
            ? bgmStartOffsetOverride ?? Duration.zero
            : bgmStartOffset,
        bgmEndOffset: useBgmOverrides ? bgmEndOffsetOverride : bgmEndOffset,
        bgmTimelineStart: bgmTimelineStartOverride,
        keepOriginalAudio: _keepOriginalAudio,
        aspectRatio: aspectRatio,
        resolution: renderResolution,
        fitMode: renderFitMode,
        stabilizationEnabled: _stabilizationEnabled,
        stabilizationSmoothness: _stabilizationSmoothness,
        stabilizationMethod: _stabilizationMethod,
        stabilizationCropBorders: _stabilizationCropBorders,
        stabilizationShakeThreshold: _stabilizationShakeThreshold,
        gfMaxZoom: _gfMaxZoom,
        gfZoomWindow: _gfZoomWindow,
        gfLensCorrection: _gfLensCorrection,
        gfRollingShutter: _gfRollingShutter,
        subtitleEnabled: _subtitleEnabled,
        subtitleFontName: _subtitleFontName,
        subtitleOutlineEnabled: _subtitleOutlineEnabled,
        subtitleOutlineWidth: _subtitleOutlineWidth,
        subtitleBackgroundEnabled: _subtitleBackgroundEnabled,
        outputFps: _outputFps,
        onProgress: (p, msg) {
          progress = p;
          statusMessage = msg;
          notifyListeners();
        },
      );
      status = AppStatus.done;
      statusMessage = '완성!';
      notifyListeners();
    } catch (e) {
      status = AppStatus.error;
      errorMessage = e.toString();
      notifyListeners();
    }
  }

  void reset() {
    status = AppStatus.idle;
    progress = 0.0;
    statusMessage = '';
    errorMessage = null;
    analyses = [];
    editPlan = null;
    editPlanEditor = null;
    timelineProject = null;
    outputPath = null;
    notifyListeners();
  }

  ClipAnalysis _mergeVideoSamples(
    MediaItem item,
    List<ClipAnalysis> sampleAnalyses,
    List<FrameSample> samples,
    FrameSample bestSample,
  ) {
    final best = sampleAnalyses.reduce((a, b) => b.score > a.score ? b : a);
    final usable = sampleAnalyses.where((a) => !a.isDark && !a.isBlurry);
    final source = usable.isEmpty ? sampleAnalyses : usable;
    final avgScore =
        source.map((a) => a.score).reduce((a, b) => a + b) / source.length;
    final keywords = <String>{
      for (final a in source)
        for (final keyword in a.keywords)
          if (keyword.trim().isNotEmpty) keyword.trim(),
    }.take(8).toList();
    final scenes = <String>[
      for (final a in source)
        if (a.scene.trim().isNotEmpty) a.scene.trim(),
    ];
    final sceneSummary = _summarizeScenes(scenes, best.scene);
    final darkCount = sampleAnalyses.where((a) => a.isDark).length;
    final blurryCount = sampleAnalyses.where((a) => a.isBlurry).length;

    return ClipAnalysis(
      item: item,
      score: ((best.score * 0.65) + (avgScore * 0.35)).round().clamp(0, 10),
      keywords: keywords.isEmpty ? best.keywords : keywords,
      scene: sceneSummary,
      timeOfDay: best.timeOfDay,
      hasPeople: sampleAnalyses.any((a) => a.hasPeople),
      isBlurry: blurryCount > sampleAnalyses.length / 2,
      isDark: darkCount > sampleAnalyses.length / 2,
      highlightStart: bestSample.offset,
      sampleScenes: scenes,
      thumbnailPath: bestSample.path,
    );
  }

  String _summarizeScenes(List<String> scenes, String fallback) {
    final unique = <String>[];
    for (final scene in scenes) {
      if (!unique.contains(scene)) unique.add(scene);
    }
    if (unique.isEmpty) return fallback;
    if (unique.length == 1) return unique.first;
    return '영상 흐름: ${unique.take(4).join(' / ')}';
  }

  SpeechHighlight? _speechHighlightFromSubtitles(
    List<SubtitleSegment> segments,
  ) {
    SpeechHighlight? best;
    for (final segment in segments) {
      final text = segment.text.trim();
      final durationMs = (segment.end - segment.start).inMilliseconds;
      if (text.isEmpty || durationMs <= 0) continue;

      final wordCount = RegExp(
        r"[\p{L}\p{N}]+",
        unicode: true,
      ).allMatches(text).length;
      final density = (wordCount / (durationMs / 1000.0)).clamp(0.0, 4.0) / 4.0;
      final durationScore = (durationMs / 3500.0).clamp(0.0, 1.0);
      final emphasis =
          RegExp(
            r'!|？|\?|ㅋㅋ|ㅎㅎ|하하|wow|omg|great|nice|대박|진짜|좋아|웃',
            caseSensitive: false,
          ).hasMatch(text)
          ? 0.2
          : 0.0;
      final score = (density * 0.55 + durationScore * 0.25 + emphasis).clamp(
        0.0,
        1.0,
      );
      final midpoint = segment.start + Duration(milliseconds: durationMs ~/ 2);
      final candidate = SpeechHighlight(start: midpoint, score: score);
      if (best == null || candidate.score > best.score) {
        best = candidate;
      }
    }
    return best;
  }

  @override
  void dispose() {
    _analyzer.dispose();
    _nima.dispose();
    _aesthetic.dispose();
    super.dispose();
  }
}
