import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import '../services/stabilizer_service.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import '../models/clip_analysis.dart';
import '../services/app_state.dart';
import '../services/cache_manager.dart';
import '../services/frame_extractor.dart';
import '../services/whisper_transcriber.dart';
import '../services/renderer.dart';
import 'progress_screen.dart';
import 'timeline_editor_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<String> _selectedFolders = [];
  final _bgmStartController = TextEditingController(text: '0');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final state = context.read<AppState>();
      await state.loadPreferences();
      if (!mounted) return;
      setState(() {
        _selectedFolders = List.from(state.lastFolders);
        _bgmStartController.text = state.bgmStartOffset.inSeconds.toString();
      });
    });
  }

  @override
  void dispose() {
    _bgmStartController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A1A2E),
        title: const Text('AutoVlog', style: TextStyle(color: Colors.white)),
        actions: [
          PopupMenuButton<_CacheAction>(
            icon: const Icon(
              Icons.delete_sweep_outlined,
              color: Colors.white70,
            ),
            tooltip: '캐시 지우기',
            color: const Color(0xFF1A1A2E),
            onSelected: (action) => _clearCache(context, action),
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: _CacheAction.stabilizer,
                child: _CacheMenuItem(Icons.videocam_off_outlined, '손떨림 보정 영상'),
              ),
              PopupMenuItem(
                value: _CacheAction.analysis,
                child: _CacheMenuItem(Icons.analytics_outlined, 'AI 분석/자막 캐시'),
              ),
              PopupMenuItem(
                value: _CacheAction.scanAndScores,
                child: _CacheMenuItem(
                  Icons.photo_filter_outlined,
                  '스캔/품질 점수 캐시',
                ),
              ),
              PopupMenuItem(
                value: _CacheAction.generated,
                child: _CacheMenuItem(
                  Icons.video_file_outlined,
                  '생성물/임시 영상 캐시',
                ),
              ),
              PopupMenuItem(
                value: _CacheAction.aiModel,
                child: _CacheMenuItem(
                  Icons.smart_toy_outlined,
                  'AI 모델 (Gemma)',
                ),
              ),
              PopupMenuItem(
                value: _CacheAction.clipModel,
                child: _CacheMenuItem(Icons.image_search_outlined, 'CLIP 모델'),
              ),
              PopupMenuItem(
                value: _CacheAction.all,
                child: _CacheMenuItem(Icons.delete_forever_outlined, '전체 캐시'),
              ),
            ],
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 600),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              children: [
                _FolderPicker(
                  selectedFolders: _selectedFolders,
                  onAdd: _pickFolder,
                  onRemove: _removeFolder,
                ),
                const SizedBox(height: 20),
                const _AutoSelectionPanel(),
                const SizedBox(height: 24),
                _AudioPanel(bgmStartController: _bgmStartController),
                const SizedBox(height: 24),
                _DurationSelector(
                  value: context.watch<AppState>().targetDuration,
                  onChange: (d) {
                    context.read<AppState>().targetDuration = d;
                    setState(() {});
                  },
                ),
                const SizedBox(height: 24),
                const _SubtitlePanel(),
                const SizedBox(height: 24),
                const _StabilizationPanel(),
                const SizedBox(height: 24),
                _AspectRatioSelector(
                  value: context.watch<AppState>().aspectRatio,
                  onChange: (ratio) {
                    context.read<AppState>().aspectRatio = ratio;
                    setState(() {});
                  },
                ),
                const SizedBox(height: 24),
                _ResolutionSelector(
                  value: context.watch<AppState>().renderResolution,
                  onChange: (resolution) {
                    context.read<AppState>().renderResolution = resolution;
                    setState(() {});
                  },
                ),
                const SizedBox(height: 24),
                _FpsSelector(
                  value: context.watch<AppState>().outputFps,
                  onChange: (fps) {
                    context.read<AppState>().outputFps = fps;
                    setState(() {});
                  },
                ),
                const SizedBox(height: 24),
                _FitModeSelector(
                  value: context.watch<AppState>().renderFitMode,
                  onChange: (mode) {
                    context.read<AppState>().renderFitMode = mode;
                    setState(() {});
                  },
                ),
                if (context.watch<AppState>().hasSavedTimelineProject) ...[
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: const BorderSide(color: Colors.deepPurpleAccent),
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      onPressed: _openSavedTimeline,
                      icon: const Icon(Icons.history),
                      label: const Text(
                        '타임라인 불러오기',
                        style: TextStyle(fontSize: 16),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 40),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.deepPurple,
                      padding: const EdgeInsets.symmetric(vertical: 18),
                    ),
                    onPressed: _canStart(context) ? _startPipeline : null,
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text(
                      '자동 편집 시작',
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _canStart(BuildContext context) {
    final state = context.watch<AppState>();
    return _selectedFolders.isNotEmpty &&
        state.status != AppStatus.scanning &&
        state.selectedItemCount > 0;
  }

  Future<void> _pickFolder() async {
    final path = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '사진/영상 폴더 선택',
    );
    if (path != null && !_selectedFolders.contains(path)) {
      final folders = [..._selectedFolders, path];
      setState(() => _selectedFolders = folders);
      if (!mounted) return;
      await context.read<AppState>().scanFolders(folders);
    }
  }

  Future<void> _removeFolder(String path) async {
    final folders = _selectedFolders.where((f) => f != path).toList();
    setState(() => _selectedFolders = folders);
    if (folders.isEmpty) {
      context.read<AppState>().reset();
    } else {
      await context.read<AppState>().scanFolders(folders);
    }
  }

  void _startPipeline() {
    final state = context.read<AppState>();
    final bgmSecs = int.tryParse(_bgmStartController.text) ?? 0;
    state.bgmStartOffset = Duration(seconds: bgmSecs.clamp(0, 3600));

    Navigator.of(
      context,
    ).push(MaterialPageRoute(builder: (_) => const ProgressScreen()));

    state.runPipeline(_selectedFolders);
  }

  Future<void> _openSavedTimeline() async {
    final state = context.read<AppState>();
    final project =
        state.timelineProject ?? await state.loadSavedTimelineProject();
    if (!mounted || project == null) return;

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => TimelineEditorScreen(
          initialProject: project,
          outputPath: state.outputPath,
        ),
      ),
    );
  }

  Future<void> _clearCache(BuildContext ctx, _CacheAction action) async {
    final cache = CacheManager();
    var bytes = 0;

    Future<int> deleteDir(Directory dir) async {
      if (!await dir.exists()) return 0;
      int total = 0;
      await for (final f in dir.list(recursive: true)) {
        if (f is File) total += await f.length().catchError((_) => 0);
      }
      await dir.delete(recursive: true).catchError((_) => dir);
      return total;
    }

    if (action == _CacheAction.stabilizer || action == _CacheAction.all) {
      bytes += await cache.clear(stabilized: true);
    }
    if (action == _CacheAction.analysis || action == _CacheAction.all) {
      bytes += await cache.clear(analysis: true, transcripts: true);
      if (ctx.mounted) {
        await ctx.read<AppState>().clearSubtitleCache();
      }
    }
    if (action == _CacheAction.scanAndScores || action == _CacheAction.all) {
      bytes += await cache.clear(mediaItems: true, photoScores: true);
    }
    if (action == _CacheAction.generated || action == _CacheAction.all) {
      bytes += await cache.clear(
        stabilized: true,
        transcripts: true,
        renderSegments: true,
        tempRender: true,
      );
    }
    if (action == _CacheAction.aiModel || action == _CacheAction.all) {
      final appSupport = await getApplicationSupportDirectory();
      bytes += await deleteDir(
        Directory(p.join(appSupport.path, 'autovlog_models')),
      );
    }
    if (action == _CacheAction.clipModel || action == _CacheAction.all) {
      final docs = await getApplicationDocumentsDirectory();
      bytes += await deleteDir(Directory(p.join(docs.path, 'models')));
    }

    if (!ctx.mounted) return;
    final mb = (bytes / 1024 / 1024).toStringAsFixed(1);
    ScaffoldMessenger.of(ctx).showSnackBar(
      SnackBar(
        content: Text('${mb}MB 삭제됨'),
        duration: const Duration(seconds: 2),
      ),
    );
  }
}

enum _CacheAction {
  stabilizer,
  analysis,
  scanAndScores,
  generated,
  aiModel,
  clipModel,
  all,
}

class _CacheMenuItem extends StatelessWidget {
  final IconData icon;
  final String label;
  const _CacheMenuItem(this.icon, this.label);

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 18, color: Colors.white70),
      const SizedBox(width: 10),
      Text(label, style: const TextStyle(color: Colors.white, fontSize: 13)),
    ],
  );
}

class _AutoSelectionPanel extends StatelessWidget {
  const _AutoSelectionPanel();

  static String _dateKey(DateTime? dt) {
    if (dt == null) return '0000-00-00';
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
  }

  static String _dateLabel(String key) {
    if (key == '0000-00-00') return '날짜 미상';
    final parts = key.split('-');
    return '${parts[0]}년 ${int.parse(parts[1])}월 ${int.parse(parts[2])}일';
  }

  static Map<String, List<MediaItem>> _groupByDate(List<MediaItem> items) {
    final grouped = <String, List<MediaItem>>{};
    for (final item in items) {
      final key = _dateKey(item.takenAt);
      grouped.putIfAbsent(key, () => []).add(item);
    }
    return grouped;
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = state.scannedItems;

    if (state.status == AppStatus.scanning) {
      return _PanelShell(
        child: Column(
          children: [
            LinearProgressIndicator(
              value: state.progress > 0 ? state.progress : null,
              minHeight: 6,
              backgroundColor: const Color(0xFF2A2A2A),
              valueColor: const AlwaysStoppedAnimation(Colors.deepPurple),
            ),
            const SizedBox(height: 12),
            Text(
              state.statusMessage,
              style: const TextStyle(color: Colors.white70),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    if (items.isEmpty) {
      return const _PanelShell(
        child: Text(
          '폴더를 선택하면 사용할 사진/영상만 자동으로 체크됩니다.',
          style: TextStyle(color: Colors.white54, fontSize: 13),
        ),
      );
    }

    final groupedItems = _groupByDate(items);

    return _PanelShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '자동 선택 ${state.selectedItemCount}개 / 제외 ${state.excludedItemCount}개',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Text(
                '${items.length}개',
                style: TextStyle(color: Colors.grey[500], fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _QualityFilterSlider(
            percent: state.qualityFilterPercent,
            histogram: state.scoreHistogram,
            onChanged: (v) => context.read<AppState>().applyQualityFilter(v),
          ),
          if (state.selectedVideoCount > 0 && state.selectedPhotoCount > 0) ...[
            const SizedBox(height: 8),
            _VideoPhotoRatioSlider(
              videoCount: state.selectedVideoCount,
              photoCount: state.selectedPhotoCount,
              ratio: state.videoRatio,
              onChanged: (v) => context.read<AppState>().setVideoRatio(v),
            ),
          ],
          const SizedBox(height: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 430),
            child: _MediaScrollView(
              groupedItems: groupedItems,
              dateLabel: _dateLabel,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const _ResetAllRatingsButton(),
              const SizedBox(width: 8),
              Expanded(
                child: _RateSelectedButton(
                  selectedCount: state.selectedItemCount,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RateSelectedButton extends StatefulWidget {
  final int selectedCount;
  const _RateSelectedButton({required this.selectedCount});

  @override
  State<_RateSelectedButton> createState() => _RateSelectedButtonState();
}

class _RateSelectedButtonState extends State<_RateSelectedButton> {
  bool _loading = false;

  Future<void> _rate() async {
    setState(() => _loading = true);
    final state = context.read<AppState>();
    final errors = await state.rateSelectedPhotos();
    if (!mounted) return;
    setState(() => _loading = false);

    final msg = errors.isEmpty
        ? '${widget.selectedCount}개 사진에 별점 1개를 추가했습니다.'
        : '${widget.selectedCount - errors.length}개 성공, ${errors.length}개 실패';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          foregroundColor: Colors.amber,
          side: const BorderSide(color: Colors.amber, width: 1),
          padding: const EdgeInsets.symmetric(vertical: 10),
        ),
        onPressed: widget.selectedCount == 0 || _loading ? null : _rate,
        icon: _loading
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: Colors.amber,
                ),
              )
            : const Icon(Icons.star, size: 16),
        label: Text(
          _loading ? '별점 추가 중...' : '선택된 ${widget.selectedCount}개 사진에 별점 1개 추가',
          style: const TextStyle(fontSize: 13),
        ),
      ),
    );
  }
}

class _ResetAllRatingsButton extends StatefulWidget {
  const _ResetAllRatingsButton();

  @override
  State<_ResetAllRatingsButton> createState() => _ResetAllRatingsButtonState();
}

class _ResetAllRatingsButtonState extends State<_ResetAllRatingsButton> {
  bool _loading = false;

  Future<void> _reset() async {
    final state = context.read<AppState>();
    final photoCount = state.scannedItems
        .where((e) => e.type == MediaType.photo)
        .length;
    if (photoCount == 0) return;
    setState(() => _loading = true);
    final errors = await state.resetAllPhotoRatings();
    if (!mounted) return;
    setState(() => _loading = false);

    final msg = errors.isEmpty
        ? '$photoCount개 사진 별점을 초기화했습니다.'
        : '${photoCount - errors.length}개 성공, ${errors.length}개 실패';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final photoCount = state.scannedItems
        .where((e) => e.type == MediaType.photo)
        .length;
    return OutlinedButton.icon(
      style: OutlinedButton.styleFrom(
        foregroundColor: Colors.grey[400],
        side: BorderSide(color: Colors.grey[600]!, width: 1),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
      ),
      onPressed: photoCount == 0 || _loading ? null : _reset,
      icon: _loading
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.star_border, size: 16),
      label: Text(
        _loading ? '초기화 중...' : '별점 초기화',
        style: const TextStyle(fontSize: 13),
      ),
    );
  }
}

class _VideoPhotoRatioSlider extends StatefulWidget {
  final int videoCount;
  final int photoCount;
  final double? ratio; // null = auto
  final ValueChanged<double?> onChanged;

  const _VideoPhotoRatioSlider({
    required this.videoCount,
    required this.photoCount,
    required this.ratio,
    required this.onChanged,
  });

  @override
  State<_VideoPhotoRatioSlider> createState() => _VideoPhotoRatioSliderState();
}

class _VideoPhotoRatioSliderState extends State<_VideoPhotoRatioSlider> {
  late double _sliderValue;

  static const _minVideoRatio = 0.0;
  static const _maxVideoRatio = 1.0;
  static const _divisions = 20;

  double get _autoRatio =>
      widget.videoCount / (widget.videoCount + widget.photoCount);

  @override
  void initState() {
    super.initState();
    _sliderValue = widget.ratio ?? _autoRatio;
  }

  @override
  void didUpdateWidget(_VideoPhotoRatioSlider old) {
    super.didUpdateWidget(old);
    if (widget.ratio == null && old.ratio != null) {
      _sliderValue = _autoRatio;
    } else if (widget.ratio != null) {
      _sliderValue = widget.ratio!;
    }
  }

  /// Estimate output counts given a target duration of 60s,
  /// avg video clip 6s, avg photo 3s.
  (int photos, int videos) _estimateCounts(double videoRatio) {
    const targetMs = 60000;
    const avgVideoMs = 6000;
    const avgPhotoMs = 3000;
    final avgSlotMs = avgVideoMs * videoRatio + avgPhotoMs * (1 - videoRatio);
    if (avgSlotMs == 0) return (0, 0);
    final total = (targetMs / avgSlotMs).round();
    final videos = (total * videoRatio).round().clamp(0, widget.videoCount);
    final photos = (total * (1 - videoRatio)).round().clamp(
      0,
      widget.photoCount,
    );
    return (photos, videos);
  }

  bool get _isAuto => (_sliderValue - _autoRatio).abs() < 0.5 / _divisions;

  @override
  Widget build(BuildContext context) {
    final (previewPhotos, previewVideos) = _estimateCounts(_sliderValue);
    final isAuto = _isAuto;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.photo_library_outlined,
              size: 13,
              color: Colors.tealAccent,
            ),
            const SizedBox(width: 6),
            Text(
              '영상/사진 비율${isAuto ? ' (자동)' : ''}',
              style: const TextStyle(
                color: Colors.tealAccent,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            GestureDetector(
              onTap: isAuto
                  ? null
                  : () {
                      setState(() => _sliderValue = _autoRatio);
                      widget.onChanged(null);
                    },
              child: Text(
                '초기화',
                style: TextStyle(
                  color: isAuto ? Colors.grey[700] : Colors.tealAccent,
                  fontSize: 10,
                  decoration: isAuto ? null : TextDecoration.underline,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            _CountBadge(
              icon: Icons.image_outlined,
              count: previewPhotos,
              total: widget.photoCount,
              color: Colors.blueAccent,
            ),
            Expanded(
              child: SliderTheme(
                data: SliderThemeData(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(
                    enabledThumbRadius: 6,
                  ),
                  overlayShape: const RoundSliderOverlayShape(
                    overlayRadius: 12,
                  ),
                  activeTrackColor: Colors.tealAccent,
                  inactiveTrackColor: const Color(0xFF2A2A2A),
                  thumbColor: Colors.tealAccent,
                  overlayColor: Colors.teal.withValues(alpha: 0.2),
                ),
                child: Slider(
                  value: _sliderValue,
                  min: _minVideoRatio,
                  max: _maxVideoRatio,
                  divisions: _divisions,
                  onChanged: (v) {
                    setState(() => _sliderValue = v);
                    widget.onChanged(_isAuto ? null : v);
                  },
                ),
              ),
            ),
            _CountBadge(
              icon: Icons.videocam_outlined,
              count: previewVideos,
              total: widget.videoCount,
              color: Colors.orangeAccent,
            ),
          ],
        ),
      ],
    );
  }
}

class _CountBadge extends StatelessWidget {
  final IconData icon;
  final int count;
  final int total;
  final Color color;

  const _CountBadge({
    required this.icon,
    required this.count,
    required this.total,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 52,
      child: Column(
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(height: 2),
          Text(
            '$count',
            style: TextStyle(
              color: color,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(
            '/ $total',
            style: TextStyle(color: Colors.grey[600], fontSize: 10),
          ),
        ],
      ),
    );
  }
}

class _QualityFilterSlider extends StatelessWidget {
  final double percent;
  final List<int> histogram;
  final ValueChanged<double> onChanged;

  const _QualityFilterSlider({
    required this.percent,
    required this.histogram,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final hasScores = histogram.any((c) => c > 0);
    if (!hasScores) return const SizedBox.shrink();

    final label = percent >= 1.0 ? '전체 사용' : '상위 ${(percent * 100).round()}%';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.tune, size: 13, color: Colors.deepPurpleAccent),
            const SizedBox(width: 6),
            Text(
              '품질 필터: $label',
              style: const TextStyle(
                color: Colors.deepPurpleAccent,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        _ScoreHistogram(histogram: histogram, percent: percent),
        SliderTheme(
          data: SliderThemeData(
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            activeTrackColor: Colors.deepPurpleAccent,
            inactiveTrackColor: const Color(0xFF2A2A2A),
            thumbColor: Colors.deepPurpleAccent,
            overlayColor: Colors.deepPurple.withValues(alpha: 0.2),
          ),
          child: Slider(
            value: percent,
            min: 0.05,
            max: 1.0,
            divisions: 19,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}

class _ScoreHistogram extends StatelessWidget {
  final List<int> histogram;
  final double percent;

  const _ScoreHistogram({required this.histogram, required this.percent});

  @override
  Widget build(BuildContext context) {
    final maxCount = histogram.reduce((a, b) => a > b ? a : b);
    if (maxCount == 0) return const SizedBox.shrink();

    // cutoff bucket: items with score >= (1 - percent) are selected
    final cutoffBucket = ((1.0 - percent) * 10).floor().clamp(0, 9);

    return SizedBox(
      height: 32,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: List.generate(10, (i) {
          final count = histogram[i];
          final barH = count > 0
              ? (count / maxCount * 28).clamp(2.0, 28.0)
              : 0.0;
          final active = i >= cutoffBucket;
          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 1),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Container(
                    height: barH,
                    decoration: BoxDecoration(
                      color: active
                          ? Colors.deepPurpleAccent.withValues(alpha: 0.8)
                          : Colors.grey[700],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ],
              ),
            ),
          );
        }),
      ),
    );
  }
}

class _DateHeader extends StatelessWidget {
  final String label;
  final List<MediaItem> items;
  const _DateHeader({required this.label, required this.items});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final allSelected = items.every((item) => item.selected);
    final anySelected = items.any((item) => item.selected);

    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: Checkbox(
              value: allSelected ? true : (anySelected ? null : false),
              tristate: true,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              activeColor: Colors.deepPurpleAccent,
              checkColor: Colors.white,
              side: const BorderSide(
                color: Colors.deepPurpleAccent,
                width: 1.5,
              ),
              onChanged: (_) {
                final paths = items.map((i) => i.path).toList();
                state.setGroupSelected(paths, !allSelected);
              },
            ),
          ),
          const SizedBox(width: 6),
          const Icon(
            Icons.calendar_today,
            size: 12,
            color: Colors.deepPurpleAccent,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              color: Colors.deepPurpleAccent,
              fontSize: 11,
              fontWeight: FontWeight.bold,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: Container(height: 1, color: const Color(0xFF2A2A2A))),
        ],
      ),
    );
  }
}

class _MediaScrollView extends StatelessWidget {
  final Map<String, List<MediaItem>> groupedItems;
  final String Function(String) dateLabel;

  const _MediaScrollView({required this.groupedItems, required this.dateLabel});

  @override
  Widget build(BuildContext context) {
    // Flatten into sliver sections: header + grid per date group
    final slivers = <Widget>[];
    for (final entry in groupedItems.entries) {
      slivers.add(
        SliverToBoxAdapter(
          child: _DateHeader(label: dateLabel(entry.key), items: entry.value),
        ),
      );
      slivers.add(
        SliverPadding(
          padding: const EdgeInsets.only(bottom: 6),
          sliver: SliverGrid(
            delegate: SliverChildBuilderDelegate(
              (context, index) => _MediaThumbnailTile(item: entry.value[index]),
              childCount: entry.value.length,
            ),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 150,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 0.78,
            ),
          ),
        ),
      );
    }
    return CustomScrollView(slivers: slivers);
  }
}

class _MediaThumbnailTile extends StatefulWidget {
  final MediaItem item;

  const _MediaThumbnailTile({required this.item});

  @override
  State<_MediaThumbnailTile> createState() => _MediaThumbnailTileState();
}

class _MediaThumbnailTileState extends State<_MediaThumbnailTile> {
  final _thumbnailKey = GlobalKey();
  double? _scrubRatio;

  void _updateScrubFromGlobal(Offset globalPosition) {
    if (widget.item.type != MediaType.video) return;

    final context = _thumbnailKey.currentContext;
    if (context == null) return;

    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || box.size.width <= 0) return;

    final local = box.globalToLocal(globalPosition);
    if (local.dx < 0 ||
        local.dx > box.size.width ||
        local.dy < 0 ||
        local.dy > box.size.height) {
      _clearScrub();
      return;
    }

    final ratio = (local.dx / box.size.width).clamp(0.0, 1.0);
    if (_scrubRatio == ratio) return;
    setState(() => _scrubRatio = ratio);
  }

  void _clearScrub() {
    if (_scrubRatio == null) return;
    setState(() => _scrubRatio = null);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final muted = !item.selected && !item.pinned;
    final borderColor = item.pinned
        ? Colors.amber
        : item.selected
        ? Colors.deepPurpleAccent
        : const Color(0xFF303030);

    return Material(
      color: const Color(0xFF171717),
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: MouseRegion(
        cursor: item.type == MediaType.video
            ? SystemMouseCursors.precise
            : SystemMouseCursors.click,
        onHover: (event) => _updateScrubFromGlobal(event.position),
        onExit: (_) => _clearScrub(),
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) => _updateScrubFromGlobal(event.position),
          onPointerMove: (event) => _updateScrubFromGlobal(event.position),
          onPointerUp: (_) => _clearScrub(),
          onPointerCancel: (_) => _clearScrub(),
          child: InkWell(
            onTap: () {
              context.read<AppState>().setItemSelected(
                item.path,
                !item.selected,
              );
            },
            onLongPress: () => OpenFilex.open(item.path),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: borderColor,
                  width: item.selected ? 1.5 : 1,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: Stack(
                      key: _thumbnailKey,
                      fit: StackFit.expand,
                      children: [
                        _MediaThumbnail(
                          item: item,
                          muted: muted,
                          scrubRatio: _scrubRatio,
                        ),
                        Positioned(
                          top: 6,
                          left: 6,
                          child: _SelectionMark(
                            selected: item.selected,
                            pinned: item.pinned,
                          ),
                        ),
                        Positioned(
                          top: 6,
                          right: 6,
                          child: _PinButton(item: item),
                        ),
                        Positioned(
                          left: 6,
                          right: 6,
                          bottom: 6,
                          child: Row(
                            children: [
                              _TypeBadge(item: item),
                              const Spacer(),
                              if (item.qualityScore != null &&
                                  item.type == MediaType.photo)
                                _QualityBadge(score: item.qualityScore!),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: muted ? Colors.grey[600] : Colors.white70,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          item.pinned
                              ? '핀 고정'
                              : item.filterReason ??
                                    (item.type == MediaType.photo
                                        ? '사진'
                                        : '영상'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: item.pinned
                                ? Colors.amber
                                : item.filterReason != null
                                ? Colors.orangeAccent
                                : Colors.grey[600],
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MediaThumbnail extends StatelessWidget {
  final MediaItem item;
  final bool muted;
  final double? scrubRatio;

  const _MediaThumbnail({
    required this.item,
    required this.muted,
    required this.scrubRatio,
  });

  @override
  Widget build(BuildContext context) {
    final placeholder = ColoredBox(
      color: const Color(0xFF252525),
      child: Icon(
        item.type == MediaType.photo ? Icons.image : Icons.movie,
        color: Colors.white24,
        size: 30,
      ),
    );

    Widget image;
    if (item.type == MediaType.photo) {
      image = Image.file(
        item.file,
        fit: BoxFit.cover,
        cacheWidth: 300, // limit decode size → ~4x memory reduction
        errorBuilder: (_, _, _) => placeholder,
      );
    } else {
      image = _VideoScrubThumbnail(
        item: item,
        placeholder: placeholder,
        scrubRatio: scrubRatio,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        image,
        if (muted) Container(color: Colors.black.withValues(alpha: 0.55)),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.42),
                Colors.transparent,
                Colors.black.withValues(alpha: 0.55),
              ],
              stops: const [0, 0.45, 1],
            ),
          ),
        ),
      ],
    );
  }
}

class _VideoScrubThumbnail extends StatefulWidget {
  final MediaItem item;
  final Widget placeholder;
  final double? scrubRatio;

  const _VideoScrubThumbnail({
    required this.item,
    required this.placeholder,
    required this.scrubRatio,
  });

  @override
  State<_VideoScrubThumbnail> createState() => _VideoScrubThumbnailState();
}

class _VideoScrubThumbnailState extends State<_VideoScrubThumbnail> {
  static final _frameFutures = <String, Future<String?>>{};
  static final _durationFutures = <String, Future<Duration?>>{};

  Duration? _probedDuration;
  String? _visibleFramePath;
  int? _loadingSecond;
  int? _loadedSecond;

  int get _maxSecond {
    final durationMs =
        widget.item.duration?.inMilliseconds ?? _probedDuration?.inMilliseconds;
    if (durationMs == null || durationMs <= 1000) return 0;
    return ((durationMs - 1) / 1000).floor();
  }

  @override
  void initState() {
    super.initState();
    _probeDurationIfNeeded();
  }

  @override
  void didUpdateWidget(covariant _VideoScrubThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.path == widget.item.path) return;
    _probedDuration = null;
    _visibleFramePath = null;
    _loadingSecond = null;
    _loadedSecond = null;
    _probeDurationIfNeeded();
  }

  void _probeDurationIfNeeded() {
    if (widget.item.duration != null) return;
    _durationFutures
        .putIfAbsent(
          widget.item.path,
          () => FrameExtractor().getVideoDuration(widget.item.path),
        )
        .then((duration) {
          if (!mounted || duration == null) return;
          setState(() => _probedDuration = duration);
        });
  }

  Future<String?> _frameAt(int second) {
    final safeSecond = second.clamp(0, _maxSecond);
    final key = '${widget.item.path}#$safeSecond';
    return _frameFutures.putIfAbsent(
      key,
      () => FrameExtractor().extractThumbnail(
        widget.item.path,
        atSecond: safeSecond.toDouble(),
      ),
    );
  }

  void _ensureFrame(int second) {
    final safeSecond = second.clamp(0, _maxSecond);
    if (_loadedSecond == safeSecond || _loadingSecond == safeSecond) return;

    _loadingSecond = safeSecond;
    _frameAt(safeSecond).then((path) {
      if (!mounted || _loadingSecond != safeSecond) return;
      if (path == null) {
        setState(() => _loadingSecond = null);
        return;
      }
      setState(() {
        _visibleFramePath = path;
        _loadedSecond = safeSecond;
        _loadingSecond = null;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final previewRatio = widget.scrubRatio;
    final second = previewRatio == null
        ? (_maxSecond >= 1 ? 1 : 0)
        : (previewRatio * _maxSecond).round().clamp(0, _maxSecond);
    _ensureFrame(second);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (_visibleFramePath == null)
              widget.placeholder
            else
              Image.file(
                File(_visibleFramePath!),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => widget.placeholder,
              ),
            if (previewRatio != null) ...[
              Positioned.fill(
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.centerLeft,
                        end: Alignment.centerRight,
                        colors: [
                          Colors.deepPurpleAccent.withValues(alpha: 0.10),
                          Colors.deepPurpleAccent.withValues(alpha: 0.10),
                          Colors.white.withValues(alpha: 0.08),
                          Colors.black.withValues(alpha: 0.10),
                          Colors.black.withValues(alpha: 0.10),
                        ],
                        stops: [
                          0,
                          previewRatio,
                          previewRatio,
                          (previewRatio + 0.015).clamp(0.0, 1.0),
                          1,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: width <= 2
                    ? 0
                    : (width * previewRatio - 1).clamp(0.0, width - 2),
                top: 0,
                bottom: 0,
                child: IgnorePointer(
                  child: Container(
                    width: 2,
                    color: Colors.white.withValues(alpha: 0.75),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: LinearProgressIndicator(
                  minHeight: 3,
                  value: previewRatio,
                  backgroundColor: Colors.white24,
                  valueColor: const AlwaysStoppedAnimation(
                    Colors.deepPurpleAccent,
                  ),
                ),
              ),
              Positioned(
                right: 6,
                bottom: 7,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    '${second}s',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

class _SelectionMark extends StatelessWidget {
  final bool selected;
  final bool pinned;

  const _SelectionMark({required this.selected, required this.pinned});

  @override
  Widget build(BuildContext context) {
    return Icon(
      selected ? Icons.check_circle : Icons.radio_button_unchecked,
      color: pinned
          ? Colors.amber
          : selected
          ? Colors.deepPurpleAccent
          : Colors.white70,
      size: 22,
    );
  }
}

class _PinButton extends StatelessWidget {
  final MediaItem item;

  const _PinButton({required this.item});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () {
        context.read<AppState>().setItemPinned(item.path, !item.pinned);
      },
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.45),
          shape: BoxShape.circle,
        ),
        child: Icon(
          item.pinned ? Icons.push_pin : Icons.push_pin_outlined,
          color: item.pinned ? Colors.amber : Colors.white70,
          size: 15,
        ),
      ),
    );
  }
}

class _TypeBadge extends StatelessWidget {
  final MediaItem item;

  const _TypeBadge({required this.item});

  @override
  Widget build(BuildContext context) {
    final duration = item.duration;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.58),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            item.type == MediaType.photo ? Icons.image : Icons.play_arrow,
            color: Colors.white,
            size: 12,
          ),
          if (duration != null && item.type == MediaType.video) ...[
            const SizedBox(width: 3),
            Text(
              _formatDuration(duration),
              style: const TextStyle(color: Colors.white, fontSize: 10),
            ),
          ],
        ],
      ),
    );
  }

  static String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }
}

class _QualityBadge extends StatelessWidget {
  final double score;

  const _QualityBadge({required this.score});

  @override
  Widget build(BuildContext context) {
    final pct = (score * 100).round();
    final color = pct >= 70
        ? Colors.green[400]!
        : pct >= 40
        ? Colors.orange[400]!
        : Colors.red[400]!;
    return Container(
      margin: const EdgeInsets.only(left: 6),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        '$pct',
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }
}

class _PanelShell extends StatelessWidget {
  final Widget child;

  const _PanelShell({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: const Color(0xFF2A2A2A)),
      ),
      child: child,
    );
  }
}

class _AspectRatioSelector extends StatelessWidget {
  final VideoAspectRatio value;
  final ValueChanged<VideoAspectRatio> onChange;

  const _AspectRatioSelector({required this.value, required this.onChange});

  @override
  Widget build(BuildContext context) {
    final options = [
      (VideoAspectRatio.landscape, '16:9', '가로'),
      (VideoAspectRatio.portrait, '9:16', '세로'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('영상 비율', style: TextStyle(color: Colors.grey[400], fontSize: 13)),
        const SizedBox(height: 8),
        Row(
          children: options.map((opt) {
            final selected = opt.$1 == value;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: GestureDetector(
                  onTap: () => onChange(opt.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.deepPurple
                          : const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          opt.$1 == VideoAspectRatio.landscape
                              ? Icons.crop_landscape
                              : Icons.crop_portrait,
                          size: 18,
                          color: selected ? Colors.white : Colors.grey[500],
                        ),
                        const SizedBox(width: 8),
                        Text(
                          '${opt.$2} ${opt.$3}',
                          style: TextStyle(
                            color: selected ? Colors.white : Colors.grey[500],
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _FpsSelector extends StatelessWidget {
  final OutputFps value;
  final ValueChanged<OutputFps> onChange;

  const _FpsSelector({required this.value, required this.onChange});

  @override
  Widget build(BuildContext context) {
    const options = [OutputFps.fps24, OutputFps.fps30, OutputFps.fps60];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('출력 FPS', style: TextStyle(color: Colors.grey[400], fontSize: 13)),
        const SizedBox(height: 8),
        Row(
          children: options.map((opt) {
            final selected = opt == value;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: GestureDetector(
                  onTap: () => onChange(opt),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.deepPurple
                          : const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      opt.label,
                      style: TextStyle(
                        color: selected ? Colors.white : Colors.grey[500],
                        fontSize: 13,
                        fontWeight: selected
                            ? FontWeight.bold
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _ResolutionSelector extends StatelessWidget {
  final RenderResolution value;
  final ValueChanged<RenderResolution> onChange;

  const _ResolutionSelector({required this.value, required this.onChange});

  @override
  Widget build(BuildContext context) {
    const options = [
      RenderResolution.fhd,
      RenderResolution.qhd,
      RenderResolution.uhd4k,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('출력 해상도', style: TextStyle(color: Colors.grey[400], fontSize: 13)),
        const SizedBox(height: 8),
        Row(
          children: options.map((opt) {
            final selected = opt == value;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: GestureDetector(
                  onTap: () => onChange(opt),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.deepPurple
                          : const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          opt.shortLabel,
                          style: TextStyle(
                            color: selected ? Colors.white : Colors.grey[500],
                            fontSize: 13,
                            fontWeight: selected
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          opt.label,
                          style: TextStyle(
                            color: selected ? Colors.white70 : Colors.grey[600],
                            fontSize: 10,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _FitModeSelector extends StatelessWidget {
  final RenderFitMode value;
  final ValueChanged<RenderFitMode> onChange;

  const _FitModeSelector({required this.value, required this.onChange});

  @override
  Widget build(BuildContext context) {
    final options = [
      (RenderFitMode.crop, Icons.crop, 'Crop'),
      (RenderFitMode.pad, Icons.fit_screen, 'Pad'),
      (RenderFitMode.blurBackground, Icons.blur_on, 'Blur'),
      (RenderFitMode.smartCrop, Icons.center_focus_strong, 'Smart'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('화면 맞춤', style: TextStyle(color: Colors.grey[400], fontSize: 13)),
        const SizedBox(height: 8),
        Row(
          children: options.map((opt) {
            final selected = opt.$1 == value;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: GestureDetector(
                  onTap: () => onChange(opt.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.deepPurple
                          : const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          opt.$2,
                          size: 17,
                          color: selected ? Colors.white : Colors.grey[500],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          opt.$3,
                          style: TextStyle(
                            color: selected ? Colors.white : Colors.grey[500],
                            fontSize: 11,
                            fontWeight: selected
                                ? FontWeight.bold
                                : FontWeight.normal,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _FolderPicker extends StatelessWidget {
  final List<String> selectedFolders;
  final VoidCallback onAdd;
  final void Function(String) onRemove;

  const _FolderPicker({
    required this.selectedFolders,
    required this.onAdd,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: selectedFolders.isNotEmpty
              ? Colors.deepPurple
              : Colors.grey[700]!,
          width: 2,
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.folder_open, color: Colors.deepPurple, size: 20),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '폴더',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: onAdd,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('폴더 추가'),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.deepPurpleAccent,
                ),
              ),
            ],
          ),
          if (selectedFolders.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: Text(
                  '폴더를 추가하세요',
                  style: TextStyle(color: Colors.grey[600], fontSize: 14),
                ),
              ),
            )
          else
            ...selectedFolders.map(
              (path) => Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.folder,
                      size: 16,
                      color: Colors.deepPurpleAccent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            path.split(Platform.pathSeparator).last,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            path,
                            style: TextStyle(
                              color: Colors.grey[600],
                              fontSize: 11,
                            ),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        Icons.close,
                        size: 16,
                        color: Colors.grey,
                      ),
                      onPressed: () => onRemove(path),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AudioPanel extends StatefulWidget {
  final TextEditingController bgmStartController;

  const _AudioPanel({required this.bgmStartController});

  @override
  State<_AudioPanel> createState() => _AudioPanelState();
}

class _AudioPanelState extends State<_AudioPanel> {
  Player? _player;
  Duration _bgmDuration = Duration.zero;
  bool _isPlaying = false;
  Duration _playPosition = Duration.zero;
  String? _loadedPath;

  _BgmAnchorMode _anchorMode = _BgmAnchorMode.start;
  double _anchorFrac = 0.0;
  Duration? _lastTargetDuration;

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  Future<void> _loadBgm(String path, AppState state) async {
    if (_loadedPath == path) return;
    _loadedPath = path;
    await _player?.dispose();
    _player = Player();

    final media = Media('file:///${path.replaceAll('\\', '/')}');
    await _player!.open(media, play: false);

    // wait for duration
    for (var i = 0; i < 30; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final dur = _player!.state.duration;
      if (dur > Duration.zero) {
        final durSec = dur.inSeconds.toDouble();
        setState(() {
          _bgmDuration = dur;
          _anchorMode = state.bgmAnchorMode == 'end'
              ? _BgmAnchorMode.end
              : _BgmAnchorMode.start;
          final anchor = _anchorMode == _BgmAnchorMode.end
              ? state.bgmEndOffset ??
                    state.bgmStartOffset + state.targetDuration
              : state.bgmStartOffset;
          _anchorFrac = (anchor.inSeconds.toDouble() / durSec).clamp(0.0, 1.0);
        });
        _applyAnchor(state);
        break;
      }
    }

    _player!.stream.position.listen((pos) {
      if (!mounted) return;
      setState(() => _playPosition = pos);
      // stop at end of selected range
      final endPos = _selectedEnd(state);
      if (pos >= endPos && _isPlaying) {
        _player?.pause();
        setState(() => _isPlaying = false);
      }
    });
    _player!.stream.playing.listen((p) {
      if (mounted) setState(() => _isPlaying = p);
    });
  }

  void _seekAndPlay(AppState state) async {
    if (_player == null || _bgmDuration == Duration.zero) return;
    final startPos = _selectedStart(state);
    await _player!.seek(startPos);
    await _player!.play();
  }

  Duration _anchorDuration() {
    if (_bgmDuration == Duration.zero) return Duration.zero;
    return Duration(
      milliseconds: (_anchorFrac * _bgmDuration.inMilliseconds).round(),
    );
  }

  Duration _selectedStart(AppState state) {
    final anchor = _anchorDuration();
    if (_anchorMode == _BgmAnchorMode.start) return anchor;
    final start = anchor - state.targetDuration;
    return start < Duration.zero ? Duration.zero : start;
  }

  Duration _selectedEnd(AppState state) {
    final anchor = _anchorDuration();
    if (_anchorMode == _BgmAnchorMode.end) return anchor;
    final end = anchor + state.targetDuration;
    return end > _bgmDuration ? _bgmDuration : end;
  }

  void _applyAnchor(AppState state) {
    if (_bgmDuration == Duration.zero) return;
    state.bgmStartOffset = _selectedStart(state);
    state.bgmEndOffset = _selectedEnd(state);
    state.setBgmAnchorMode(_anchorMode.name);
    final startSec = state.bgmStartOffset.inSeconds;
    widget.bgmStartController.text = startSec.toString();
  }

  String _fmtDur(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final hasBgm = state.bgmPath != null;

    if (hasBgm && state.bgmPath != _loadedPath) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _loadBgm(state.bgmPath!, state),
      );
    }

    if (_bgmDuration > Duration.zero &&
        _lastTargetDuration != null &&
        state.targetDuration != _lastTargetDuration) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _applyAnchor(state);
      });
    }
    _lastTargetDuration = state.targetDuration;

    return _PanelShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.volume_up, size: 16, color: Colors.white70),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  '소리 설정',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '원본 영상 소리 유지',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
              ),
              Switch(
                value: state.keepOriginalAudio,
                activeThumbColor: Colors.deepPurple,
                onChanged: state.setKeepOriginalAudio,
              ),
            ],
          ),
          const Divider(height: 16, color: Color(0xFF2A2A2A)),
          Row(
            children: [
              Expanded(
                child: Text(
                  hasBgm
                      ? state.bgmPath!.split(Platform.pathSeparator).last
                      : 'BGM 없음',
                  style: TextStyle(
                    color: hasBgm ? Colors.white : Colors.grey[600],
                    fontSize: 13,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              TextButton.icon(
                onPressed: () async {
                  final result = await FilePicker.platform.pickFiles(
                    type: FileType.audio,
                    dialogTitle: 'BGM 선택',
                  );
                  if (result != null && result.files.single.path != null) {
                    _loadedPath = null;
                    state.setBgmPath(result.files.single.path);
                  }
                },
                icon: Icon(
                  hasBgm ? Icons.music_note : Icons.add,
                  size: 16,
                  color: Colors.white70,
                ),
                label: Text(
                  hasBgm ? 'BGM 변경' : 'BGM 추가',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
              if (hasBgm)
                GestureDetector(
                  onTap: () {
                    _player?.stop();
                    _loadedPath = null;
                    setState(() {
                      _bgmDuration = Duration.zero;
                      _anchorMode = _BgmAnchorMode.start;
                      _anchorFrac = 0.0;
                      _isPlaying = false;
                    });
                    state.setBgmAnchorMode(_BgmAnchorMode.start.name);
                    state.setBgmPath(null);
                  },
                  child: const Icon(Icons.close, size: 16, color: Colors.grey),
                ),
            ],
          ),
          if (hasBgm && _bgmDuration > Duration.zero) ...[
            const SizedBox(height: 12),
            _BgmRangeBar(
              bgmDuration: _bgmDuration,
              targetDuration: state.targetDuration,
              anchorMode: _anchorMode,
              anchorFrac: _anchorFrac,
              playPosition: _playPosition,
              isPlaying: _isPlaying,
              onAnchorModeChanged: (mode) {
                setState(() => _anchorMode = mode);
                _applyAnchor(state);
              },
              onAnchorChanged: (value) {
                setState(() => _anchorFrac = value);
                _applyAnchor(state);
              },
              onPlayTap: () {
                if (_isPlaying) {
                  _player?.pause();
                } else {
                  _seekAndPlay(state);
                }
              },
            ),
            const SizedBox(height: 6),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  _fmtDur(_selectedStart(state)),
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
                Text(
                  _fmtDur(_bgmDuration),
                  style: const TextStyle(color: Colors.white38, fontSize: 11),
                ),
                Text(
                  _fmtDur(_selectedEnd(state)),
                  style: const TextStyle(color: Colors.white54, fontSize: 11),
                ),
              ],
            ),
          ],
          if (hasBgm && _bgmDuration == Duration.zero) ...[
            const SizedBox(height: 8),
            const Row(
              children: [
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 1.5),
                ),
                SizedBox(width: 8),
                Text(
                  'BGM 불러오는 중...',
                  style: TextStyle(color: Colors.white38, fontSize: 12),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

enum _BgmAnchorMode { start, end }

class _BgmRangeBar extends StatefulWidget {
  final Duration bgmDuration;
  final Duration targetDuration;
  final _BgmAnchorMode anchorMode;
  final double anchorFrac;
  final Duration playPosition;
  final bool isPlaying;
  final ValueChanged<_BgmAnchorMode> onAnchorModeChanged;
  final ValueChanged<double> onAnchorChanged;
  final VoidCallback onPlayTap;

  const _BgmRangeBar({
    required this.bgmDuration,
    required this.targetDuration,
    required this.anchorMode,
    required this.anchorFrac,
    required this.playPosition,
    required this.isPlaying,
    required this.onAnchorModeChanged,
    required this.onAnchorChanged,
    required this.onPlayTap,
  });

  @override
  State<_BgmRangeBar> createState() => _BgmRangeBarState();
}

class _BgmRangeBarState extends State<_BgmRangeBar> {
  static const double _barH = 36.0;
  static const double _handleW = 10.0;

  double _clampFrac(double v) => v.clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        GestureDetector(
          onTap: widget.onPlayTap,
          child: Icon(
            widget.isPlaying ? Icons.pause_circle : Icons.play_circle,
            color: Colors.deepPurpleAccent,
            size: 28,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SegmentedButton<_BgmAnchorMode>(
                segments: const [
                  ButtonSegment(
                    value: _BgmAnchorMode.start,
                    label: Text('시작 기준'),
                  ),
                  ButtonSegment(value: _BgmAnchorMode.end, label: Text('끝 기준')),
                ],
                selected: {widget.anchorMode},
                onSelectionChanged: (selected) {
                  widget.onAnchorModeChanged(selected.single);
                },
                style: ButtonStyle(
                  visualDensity: VisualDensity.compact,
                  foregroundColor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.selected)
                        ? Colors.white
                        : Colors.white70,
                  ),
                  backgroundColor: WidgetStateProperty.resolveWith(
                    (states) => states.contains(WidgetState.selected)
                        ? Colors.deepPurple
                        : const Color(0xFF1E1E1E),
                  ),
                ),
              ),
              LayoutBuilder(
                builder: (ctx, constraints) {
                  final totalW = constraints.maxWidth;
                  final trackW = totalW - _handleW * 2;
                  final posFrac = widget.bgmDuration.inMilliseconds > 0
                      ? widget.playPosition.inMilliseconds /
                            widget.bgmDuration.inMilliseconds
                      : 0.0;
                  final targetFrac = math.min(
                    widget.targetDuration.inMilliseconds /
                        widget.bgmDuration.inMilliseconds,
                    1.0,
                  );

                  return GestureDetector(
                    onTapDown: (d) {
                      final frac = (d.localPosition.dx - _handleW) / trackW;
                      widget.onAnchorChanged(_clampFrac(frac));
                    },
                    onHorizontalDragUpdate: (d) {
                      final frac = (d.localPosition.dx - _handleW) / trackW;
                      widget.onAnchorChanged(_clampFrac(frac));
                    },
                    child: SizedBox(
                      height: _barH,
                      width: totalW,
                      child: CustomPaint(
                        painter: _RangeBarPainter(
                          anchorMode: widget.anchorMode,
                          anchorFrac: widget.anchorFrac,
                          posFrac: posFrac,
                          targetFrac: targetFrac,
                          handleW: _handleW,
                          isPlaying: widget.isPlaying,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RangeBarPainter extends CustomPainter {
  final _BgmAnchorMode anchorMode;
  final double anchorFrac;
  final double posFrac;
  final double targetFrac;
  final double handleW;
  final bool isPlaying;

  _RangeBarPainter({
    required this.anchorMode,
    required this.anchorFrac,
    required this.posFrac,
    required this.targetFrac,
    required this.handleW,
    required this.isPlaying,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final trackW = size.width - handleW * 2;
    final trackY = size.height / 2;
    final trackH = 6.0;

    // background track
    final bgPaint = Paint()..color = const Color(0xFF3A3A3A);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(handleW, trackY - trackH / 2, trackW, trackH),
        const Radius.circular(3),
      ),
      bgPaint,
    );

    // target duration hint (semi-transparent)
    final targetPaint = Paint()..color = const Color(0xFF5A3A7A);
    final anchorX = handleW + anchorFrac * trackW;
    final rangeStartFrac = anchorMode == _BgmAnchorMode.start
        ? anchorFrac
        : math.max(0.0, anchorFrac - targetFrac);
    final rangeEndFrac = anchorMode == _BgmAnchorMode.end
        ? anchorFrac
        : math.min(1.0, anchorFrac + targetFrac);
    final startX = handleW + rangeStartFrac * trackW;
    final endX = handleW + rangeEndFrac * trackW;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(startX, trackY - trackH / 2, endX - startX, trackH),
        const Radius.circular(3),
      ),
      targetPaint,
    );

    // selected range
    final selPaint = Paint()..color = const Color(0xFF7C4DFF);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(startX, trackY - trackH / 2, endX - startX, trackH),
        const Radius.circular(3),
      ),
      selPaint,
    );

    // anchor handle and computed opposite edge marker
    final handlePaint = Paint()..color = Colors.white;
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(anchorX - handleW / 2, trackY - 10, handleW, 20),
        const Radius.circular(3),
      ),
      handlePaint,
    );
    final edgeX = anchorMode == _BgmAnchorMode.start ? endX : startX;
    canvas.drawCircle(
      Offset(edgeX, trackY),
      3,
      Paint()..color = Colors.white70,
    );

    // play cursor
    if (posFrac > 0) {
      final cursorX = handleW + posFrac * trackW;
      final cursorPaint = Paint()
        ..color = Colors.amberAccent
        ..strokeWidth = 2;
      canvas.drawLine(
        Offset(cursorX, trackY - 12),
        Offset(cursorX, trackY + 12),
        cursorPaint,
      );
    }
  }

  @override
  bool shouldRepaint(_RangeBarPainter old) =>
      old.anchorMode != anchorMode ||
      old.anchorFrac != anchorFrac ||
      old.posFrac != posFrac ||
      old.isPlaying != isPlaying;
}

class _SubtitlePanel extends StatefulWidget {
  const _SubtitlePanel();

  @override
  State<_SubtitlePanel> createState() => _SubtitlePanelState();
}

class _SubtitlePanelState extends State<_SubtitlePanel> {
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<AppState>().checkWhisper();
    });
  }

  Future<void> _testSubtitle(AppState state) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return;
    final videoPath = result.files.single.path!;

    setState(() => _testing = true);
    List<SubtitleSegment> segments = [];
    try {
      final transcriber = WhisperTranscriber();
      await transcriber.isAvailable();
      segments = await transcriber.transcribe(
        videoPath,
        language: state.subtitleLanguage,
        model: state.subtitleModel,
        noSpeechThreshold: state.subtitleNoSpeechThreshold,
        temperature: state.subtitleTemperature,
        compressionRatioThreshold: state.subtitleCompressionRatio,
        vadFilter: state.subtitleVadFilter,
        silenceDb: state.subtitleSilenceDb,
      );
    } finally {
      setState(() => _testing = false);
    }

    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF1A1A1A),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) =>
          _SubtitlePreviewSheet(videoPath: videoPath, subtitles: segments),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final available = state.whisperAvailable;

    return _PanelShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.closed_caption, size: 16, color: Colors.white70),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  '자동 자막',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Switch(
                value: state.subtitleEnabled,
                activeThumbColor: Colors.deepPurple,
                onChanged: available ? state.setSubtitleEnabled : null,
              ),
            ],
          ),
          if (!available)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'whisper 또는 faster-whisper CLI가 설치되어 있지 않습니다.',
                style: TextStyle(color: Colors.orangeAccent, fontSize: 11),
              ),
            ),
          if (state.subtitleEnabled) ...[
            const Divider(height: 16, color: Color(0xFF2A2A2A)),
            // 언어 + 테스트
            Row(
              children: [
                const Text(
                  '언어',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(width: 12),
                _LangChip(
                  label: '한국어',
                  value: 'ko',
                  group: state.subtitleLanguage,
                  onTap: state.setSubtitleLanguage,
                ),
                const SizedBox(width: 6),
                _LangChip(
                  label: 'English',
                  value: 'en',
                  group: state.subtitleLanguage,
                  onTap: state.setSubtitleLanguage,
                ),
                const SizedBox(width: 6),
                _LangChip(
                  label: '自動',
                  value: 'auto',
                  group: state.subtitleLanguage,
                  onTap: state.setSubtitleLanguage,
                ),
                const Spacer(),
                _testing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.deepPurpleAccent,
                        ),
                      )
                    : GestureDetector(
                        onTap: () => _testSubtitle(state),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF2A2A2A),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: Colors.deepPurpleAccent,
                              width: 1,
                            ),
                          ),
                          child: const Text(
                            '테스트',
                            style: TextStyle(
                              color: Colors.deepPurpleAccent,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
              ],
            ),
            const SizedBox(height: 10),
            // 모델 크기
            Row(
              children: [
                const Text(
                  '모델',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(width: 12),
                for (final m in [
                  'tiny',
                  'base',
                  'small',
                  'medium',
                  'large',
                ]) ...[
                  _LangChip(
                    label: m,
                    value: m,
                    group: state.subtitleModel,
                    onTap: state.setSubtitleModel,
                  ),
                  const SizedBox(width: 4),
                ],
              ],
            ),
            const SizedBox(height: 10),
            // VAD 필터
            Row(
              children: [
                const Expanded(
                  child: Text(
                    'VAD 필터',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ),
                Switch(
                  value: state.subtitleVadFilter,
                  activeThumbColor: Colors.deepPurple,
                  onChanged: state.setSubtitleVadFilter,
                ),
              ],
            ),
            // no_speech_threshold
            _SubtitleSlider(
              label: '비음성 임계값',
              value: state.subtitleNoSpeechThreshold,
              min: 0.1,
              max: 0.99,
              divisions: 18,
              valueLabel: state.subtitleNoSpeechThreshold.toStringAsFixed(2),
              onChanged: state.setSubtitleNoSpeechThreshold,
              tooltip: '높을수록 음성 아닌 구간 필터 강화',
            ),
            // temperature
            _SubtitleSlider(
              label: 'Temperature',
              value: state.subtitleTemperature,
              min: 0.0,
              max: 1.0,
              divisions: 10,
              valueLabel: state.subtitleTemperature.toStringAsFixed(1),
              onChanged: state.setSubtitleTemperature,
              tooltip: '0=결정론적, 높을수록 다양하나 오류↑',
            ),
            // compression_ratio_threshold
            _SubtitleSlider(
              label: '압축비 임계값',
              value: state.subtitleCompressionRatio,
              min: 1.0,
              max: 5.0,
              divisions: 16,
              valueLabel: state.subtitleCompressionRatio.toStringAsFixed(1),
              onChanged: state.setSubtitleCompressionRatio,
              tooltip: '반복 텍스트 필터 강도 (낮을수록 엄격)',
            ),
            // silence dB
            _SubtitleSlider(
              label: '침묵 감지 (dB)',
              value: state.subtitleSilenceDb,
              min: -45.0,
              max: -10.0,
              divisions: 35,
              valueLabel: '${state.subtitleSilenceDb.toStringAsFixed(0)}dB',
              onChanged: state.setSubtitleSilenceDb,
              tooltip: '배경소음 기준선 (높을수록 더 많이 침묵으로 인식)',
            ),
            const SizedBox(height: 10),
            const Divider(height: 1, color: Color(0xFF2A2A2A)),
            const SizedBox(height: 10),
            // 자막 디자인
            const Text(
              '자막 디자인',
              style: TextStyle(
                color: Colors.white70,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            // 폰트
            Row(
              children: [
                const Text(
                  '폰트',
                  style: TextStyle(color: Colors.white54, fontSize: 12),
                ),
                const SizedBox(width: 12),
                if (state.systemFonts.isEmpty)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.5),
                  )
                else
                  Expanded(
                    child: DropdownButton<String>(
                      value: state.systemFonts.contains(state.subtitleFontName)
                          ? state.subtitleFontName
                          : '',
                      dropdownColor: const Color(0xFF1E1E1E),
                      isDense: true,
                      isExpanded: true,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                      underline: const SizedBox(),
                      items: [
                        const DropdownMenuItem(value: '', child: Text('기본')),
                        for (final font in state.systemFonts)
                          DropdownMenuItem(value: font, child: Text(font)),
                      ],
                      onChanged: (v) => state.setSubtitleFontName(v ?? ''),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            // 아웃라인
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '아웃라인',
                    style: TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
                Switch(
                  value: state.subtitleOutlineEnabled,
                  activeThumbColor: Colors.deepPurple,
                  onChanged: state.setSubtitleOutlineEnabled,
                ),
              ],
            ),
            if (state.subtitleOutlineEnabled)
              _SubtitleSlider(
                label: '아웃라인 두께',
                value: state.subtitleOutlineWidth,
                min: 0.5,
                max: 5.0,
                divisions: 9,
                valueLabel: state.subtitleOutlineWidth.toStringAsFixed(1),
                onChanged: state.setSubtitleOutlineWidth,
                tooltip: '자막 테두리 두께',
              ),
            // 검은 배경
            Row(
              children: [
                const Expanded(
                  child: Text(
                    '검은 배경',
                    style: TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
                Switch(
                  value: state.subtitleBackgroundEnabled,
                  activeThumbColor: Colors.deepPurple,
                  onChanged: state.setSubtitleBackgroundEnabled,
                ),
              ],
            ),
            // 미리보기
            const SizedBox(height: 8),
            _SubtitleStylePreview(state: state),
            const SizedBox(height: 4),
            // 캐시 삭제
            GestureDetector(
              onTap: () async {
                await state.clearSubtitleCache();
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('자막 캐시가 삭제되었습니다.'),
                      duration: Duration(seconds: 2),
                    ),
                  );
                }
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A1A1A),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.redAccent.withValues(alpha: 0.6),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(
                      Icons.delete_outline,
                      size: 14,
                      color: Colors.redAccent,
                    ),
                    SizedBox(width: 6),
                    Text(
                      '자막 캐시 삭제',
                      style: TextStyle(color: Colors.redAccent, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _LangChip extends StatelessWidget {
  final String label;
  final String value;
  final String group;
  final ValueChanged<String> onTap;

  const _LangChip({
    required this.label,
    required this.value,
    required this.group,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final selected = value == group;
    return GestureDetector(
      onTap: () => onTap(value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? Colors.deepPurple : const Color(0xFF2A2A2A),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: selected ? Colors.white : Colors.grey[400],
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

class _SubtitleStylePreview extends StatelessWidget {
  final AppState state;
  const _SubtitleStylePreview({required this.state});

  @override
  Widget build(BuildContext context) {
    final fontFamily = state.subtitleFontName.isEmpty
        ? null
        : state.subtitleFontName;

    final outlineColor = state.subtitleOutlineEnabled
        ? Colors.black
        : Colors.transparent;
    final outlineWidth = state.subtitleOutlineEnabled
        ? state.subtitleOutlineWidth
        : 0.0;
    const sampleText = '자막 미리보기 Sample';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
      decoration: BoxDecoration(
        color: const Color(0xFF444444),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white10),
      ),
      child: Center(
        child: Container(
          padding: state.subtitleBackgroundEnabled
              ? const EdgeInsets.symmetric(horizontal: 8, vertical: 2)
              : EdgeInsets.zero,
          decoration: state.subtitleBackgroundEnabled
              ? BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.6),
                  borderRadius: BorderRadius.circular(3),
                )
              : null,
          child: Stack(
            children: [
              if (state.subtitleOutlineEnabled)
                Text(
                  sampleText,
                  style: TextStyle(
                    fontSize: 16,
                    fontFamily: fontFamily,
                    foreground: Paint()
                      ..style = PaintingStyle.stroke
                      ..strokeWidth = outlineWidth * 2
                      ..color = outlineColor
                      ..strokeJoin = StrokeJoin.round
                      ..strokeCap = StrokeCap.round,
                  ),
                ),
              Text(
                sampleText,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontFamily: fontFamily,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SubtitleSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String valueLabel;
  final ValueChanged<double> onChanged;
  final String tooltip;

  const _SubtitleSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.valueLabel,
    required this.onChanged,
    required this.tooltip,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
              Text(
                valueLabel,
                style: const TextStyle(color: Colors.white54, fontSize: 11),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
              activeTrackColor: Colors.deepPurpleAccent,
              inactiveTrackColor: const Color(0xFF3A3A3A),
              thumbColor: Colors.deepPurpleAccent,
            ),
            child: Slider(
              value: value.clamp(min, max),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

class _StabilizationPanel extends StatefulWidget {
  const _StabilizationPanel();

  @override
  State<_StabilizationPanel> createState() => _StabilizationPanelState();
}

class _StabilizationPanelState extends State<_StabilizationPanel> {
  // preview state
  String? _testVideoPath;
  String? _stabilizedVideoPath;
  bool _isTesting = false;
  double _testProgress = 0;
  String? _testError;

  // media_kit players
  Player? _origPlayer;
  VideoController? _origCtrl;
  Player? _stabPlayer;
  VideoController? _stabCtrl;

  @override
  void dispose() {
    _origPlayer?.dispose();
    _stabPlayer?.dispose();
    super.dispose();
  }

  Future<void> _pickAndTest(
    double smoothness,
    StabilizationMethod method, {
    bool cropBorders = true,
  }) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.video,
      allowMultiple: false,
    );
    if (result == null || result.files.isEmpty) return;
    final path = result.files.first.path!;
    if (method == StabilizationMethod.gyroflowCli) {
      final rs = await StabilizerService().readRollingShutter(path);
      if (rs != null && mounted) {
        context.read<AppState>().setGfRollingShutter(rs);
      }
    }
    await _runTest(path, smoothness, method, cropBorders: cropBorders);
  }

  Future<void> _runTest(
    String path,
    double smoothness,
    StabilizationMethod method, {
    bool cropBorders = true,
  }) async {
    final appState = context.read<AppState>();
    setState(() {
      _isTesting = true;
      _testError = null;
      _testProgress = 0;
      _testVideoPath = path;
      _stabilizedVideoPath = null;
    });

    // init original player
    _origPlayer?.dispose();
    _origPlayer = Player();
    _origCtrl = VideoController(_origPlayer!);
    await _origPlayer!.open(Media(path), play: false);

    try {
      final outPath = await StabilizerService().stabilize(
        path,
        smoothing: smoothness,
        method: method,
        cropBorders: cropBorders,
        gfMaxZoom: appState.gfMaxZoom,
        gfZoomWindow: appState.gfZoomWindow,
        gfLensCorrection: appState.gfLensCorrection,
        gfRollingShutter: appState.gfRollingShutter,
        onProgress: (p) => setState(() => _testProgress = p),
      );

      _stabPlayer?.dispose();
      _stabPlayer = Player();
      _stabCtrl = VideoController(_stabPlayer!);
      await _stabPlayer!.open(Media(outPath), play: false);

      setState(() {
        _stabilizedVideoPath = outPath;
        _isTesting = false;
      });
    } catch (e) {
      setState(() {
        _testError = e.toString();
        _isTesting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    return _PanelShell(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.videocam_sharp, size: 16, color: Colors.white70),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  '손떨림 보정',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Switch(
                value: state.stabilizationEnabled,
                activeThumbColor: Colors.deepPurple,
                onChanged: state.setStabilizationEnabled,
              ),
            ],
          ),
          if (state.stabilizationEnabled) ...[
            const Divider(height: 16, color: Color(0xFF2A2A2A)),
            Row(
              children: [
                const Text(
                  '부드러움',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                Expanded(
                  child: Slider(
                    value: state.stabilizationSmoothness,
                    min: 0.1,
                    max: 1.0,
                    divisions: 9,
                    activeColor: Colors.deepPurple,
                    label: '${(state.stabilizationSmoothness * 100).toInt()}%',
                    onChanged: state.setStabilizationSmoothness,
                  ),
                ),
                SizedBox(
                  width: 32,
                  child: Text(
                    '${(state.stabilizationSmoothness * 100).toInt()}%',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                    textAlign: TextAlign.right,
                  ),
                ),
              ],
            ),
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                '값이 높을수록 더 안정적이지만 화면 가장자리가 잘릴 수 있습니다.',
                style: TextStyle(color: Colors.grey, fontSize: 11),
              ),
            ),
            const Divider(height: 16, color: Color(0xFF2A2A2A)),
            Row(
              children: [
                const Text(
                  '방식',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(width: 12),
                ToggleButtons(
                  isSelected: [
                    state.stabilizationMethod == StabilizationMethod.vidstab,
                    state.stabilizationMethod ==
                        StabilizationMethod.gyroflowCli,
                  ],
                  onPressed: (i) => state.setStabilizationMethod(
                    i == 0
                        ? StabilizationMethod.vidstab
                        : StabilizationMethod.gyroflowCli,
                  ),
                  borderRadius: BorderRadius.circular(8),
                  selectedColor: Colors.white,
                  fillColor: Colors.deepPurple,
                  color: Colors.white54,
                  constraints: const BoxConstraints(
                    minHeight: 30,
                    minWidth: 80,
                  ),
                  children: const [
                    Text('vidstab', style: TextStyle(fontSize: 12)),
                    Text('gyroflow', style: TextStyle(fontSize: 12)),
                  ],
                ),
              ],
            ),
            const Padding(
              padding: EdgeInsets.only(top: 4, bottom: 8),
              child: Text(
                'vidstab: 빠름 · gyroflow: 내장자이로 활용',
                style: TextStyle(color: Colors.grey, fontSize: 11),
              ),
            ),
            if (state.stabilizationMethod == StabilizationMethod.vidstab) ...[
              const Divider(height: 16, color: Color(0xFF2A2A2A)),
              Row(
                children: [
                  const Text(
                    '적용 감도',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  Expanded(
                    child: Slider(
                      value: state.stabilizationShakeThreshold,
                      min: 0.0,
                      max: 1.0,
                      divisions: 20,
                      activeColor: Colors.deepPurple,
                      label:
                          '${(state.stabilizationShakeThreshold * 100).toInt()}%',
                      onChanged: state.setStabilizationShakeThreshold,
                    ),
                  ),
                  SizedBox(
                    width: 32,
                    child: Text(
                      '${(state.stabilizationShakeThreshold * 100).toInt()}%',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                      textAlign: TextAlign.right,
                    ),
                  ),
                ],
              ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  '값이 낮을수록 흔들림이 적은 클립도 보정합니다.',
                  style: TextStyle(color: Colors.grey, fontSize: 11),
                ),
              ),
            ],
            ...[
              const Divider(height: 16, color: Color(0xFF2A2A2A)),
              Row(
                children: [
                  const Text(
                    '테두리 크롭',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const Spacer(),
                  Switch(
                    value: state.stabilizationCropBorders,
                    onChanged: state.setStabilizationCropBorders,
                    activeThumbColor: Colors.deepPurple,
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  state.stabilizationCropBorders
                      ? '켜짐: 검은 테두리 자동 크롭'
                      : '꺼짐: 검은 테두리 그대로 표시',
                  style: const TextStyle(color: Colors.grey, fontSize: 11),
                ),
              ),
            ],
            if (state.stabilizationMethod ==
                StabilizationMethod.gyroflowCli) ...[
              const Divider(height: 16, color: Color(0xFF2A2A2A)),
              _GfSlider(
                label: '줌 한계',
                value: state.gfMaxZoom,
                min: 100,
                max: 200,
                format: (v) => '${v.round()}%',
                onChanged: state.setGfMaxZoom,
              ),
              _GfSlider(
                label: '줌 속도',
                value: state.gfZoomWindow,
                min: 1,
                max: 30,
                format: (v) => '${v.round()}s',
                onChanged: state.setGfZoomWindow,
              ),
              _GfSlider(
                label: '렌즈 보정',
                value: state.gfLensCorrection,
                min: 0,
                max: 1,
                format: (v) => '${(v * 100).round()}%',
                onChanged: state.setGfLensCorrection,
              ),
              _GfSlider(
                label: '롤링셔터',
                value: state.gfRollingShutter,
                min: 0,
                max: 50,
                format: (v) => v == 0 ? '꺼짐' : '${v.round()}ms',
                onChanged: state.setGfRollingShutter,
              ),
            ],
            const SizedBox(height: 4),
            _StabilizationTestSection(
              smoothness: state.stabilizationSmoothness,
              isTesting: _isTesting,
              testProgress: _testProgress,
              testError: _testError,
              origCtrl: _origCtrl,
              stabCtrl: _stabCtrl,
              origPlayer: _origPlayer,
              stabPlayer: _stabPlayer,
              hasResult: _stabilizedVideoPath != null,
              onPickVideo: () => _pickAndTest(
                state.stabilizationSmoothness,
                state.stabilizationMethod,
                cropBorders: state.stabilizationCropBorders,
              ),
              onRetest: _testVideoPath != null
                  ? () => _runTest(
                      _testVideoPath!,
                      state.stabilizationSmoothness,
                      state.stabilizationMethod,
                      cropBorders: state.stabilizationCropBorders,
                    )
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class _StabilizationTestSection extends StatelessWidget {
  final double smoothness;
  final bool isTesting;
  final double testProgress;
  final String? testError;
  final VideoController? origCtrl;
  final VideoController? stabCtrl;
  final Player? origPlayer;
  final Player? stabPlayer;
  final bool hasResult;
  final VoidCallback onPickVideo;
  final VoidCallback? onRetest;

  const _StabilizationTestSection({
    required this.smoothness,
    required this.isTesting,
    required this.testProgress,
    required this.testError,
    required this.origCtrl,
    required this.stabCtrl,
    required this.origPlayer,
    required this.stabPlayer,
    required this.hasResult,
    required this.onPickVideo,
    required this.onRetest,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: isTesting ? null : onPickVideo,
                icon: const Icon(Icons.video_library, size: 16),
                label: const Text('테스트 영상 선택'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.deepPurple,
                  side: const BorderSide(color: Colors.deepPurple),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ),
            if (onRetest != null) ...[
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: isTesting ? null : onRetest,
                icon: const Icon(Icons.refresh, size: 16),
                label: const Text('재테스트'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.orange,
                  side: const BorderSide(color: Colors.orange),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                ),
              ),
            ],
          ],
        ),
        if (isTesting) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(
            value: testProgress,
            backgroundColor: const Color(0xFF2A2A2A),
            valueColor: const AlwaysStoppedAnimation(Colors.deepPurple),
          ),
          const SizedBox(height: 4),
          Text(
            '처리 중... ${(testProgress * 100).toInt()}%',
            style: const TextStyle(color: Colors.white54, fontSize: 11),
            textAlign: TextAlign.center,
          ),
        ],
        if (testError != null) ...[
          const SizedBox(height: 8),
          Text(
            '오류: $testError',
            style: const TextStyle(color: Colors.red, fontSize: 11),
          ),
        ],
        if (!isTesting && origCtrl != null) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    const Text(
                      '원본',
                      style: TextStyle(color: Colors.white54, fontSize: 11),
                    ),
                    const SizedBox(height: 4),
                    ClipRect(
                      child: AspectRatio(
                        aspectRatio: 16 / 9,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Video(controller: origCtrl!),
                        ),
                      ),
                    ),
                    _VideoControls(player: origPlayer!),
                  ],
                ),
              ),
              if (hasResult && stabCtrl != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    children: [
                      const Text(
                        '보정 후',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                      const SizedBox(height: 4),
                      ClipRect(
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Video(controller: stabCtrl!),
                          ),
                        ),
                      ),
                      _VideoControls(player: stabPlayer!),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

class _VideoControls extends StatelessWidget {
  final Player player;
  const _VideoControls({required this.player});

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          StreamBuilder<bool>(
            stream: player.stream.playing,
            builder: (context, snap) {
              final playing = snap.data ?? false;
              return IconButton(
                icon: Icon(
                  playing ? Icons.pause : Icons.play_arrow,
                  color: Colors.white70,
                  size: 20,
                ),
                onPressed: () => playing ? player.pause() : player.play(),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.replay, color: Colors.white70, size: 20),
            onPressed: () async {
              await player.seek(Duration.zero);
              await player.play();
            },
          ),
        ],
      ),
    );
  }
}

class _DurationSelector extends StatelessWidget {
  final Duration value;
  final ValueChanged<Duration> onChange;

  const _DurationSelector({required this.value, required this.onChange});

  @override
  Widget build(BuildContext context) {
    final options = [
      (const Duration(seconds: 30), '30초'),
      (const Duration(seconds: 60), '1분'),
      (const Duration(seconds: 90), '1분 30초'),
      (const Duration(minutes: 2), '2분'),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('목표 길이', style: TextStyle(color: Colors.grey[400], fontSize: 13)),
        const SizedBox(height: 8),
        Row(
          children: options.map((opt) {
            final selected = opt.$1 == value;
            return Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: GestureDetector(
                  onTap: () => onChange(opt.$1),
                  child: Container(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    decoration: BoxDecoration(
                      color: selected
                          ? Colors.deepPurple
                          : const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      opt.$2,
                      style: TextStyle(
                        color: selected ? Colors.white : Colors.grey[500],
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _GfSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final String Function(double) format;
  final ValueChanged<double> onChanged;

  const _GfSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            activeColor: Colors.deepPurple,
            inactiveColor: Colors.white12,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 44,
          child: Text(
            format(value),
            style: const TextStyle(color: Colors.white60, fontSize: 12),
            textAlign: TextAlign.right,
          ),
        ),
      ],
    ),
  );
}

class _SubtitlePreviewSheet extends StatefulWidget {
  final String videoPath;
  final List<SubtitleSegment> subtitles;

  const _SubtitlePreviewSheet({
    required this.videoPath,
    required this.subtitles,
  });

  @override
  State<_SubtitlePreviewSheet> createState() => _SubtitlePreviewSheetState();
}

class _SubtitlePreviewSheetState extends State<_SubtitlePreviewSheet> {
  late final Player _player;
  late final VideoController _videoCtrl;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _videoCtrl = VideoController(_player);
    _initPlayer();
  }

  Future<void> _initPlayer() async {
    await _player.open(Media(widget.videoPath), play: false);
    if (mounted) {
      setState(() => _initialized = true);
      await _player.play();
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  String? _currentSubtitle(Duration pos) {
    for (final s in widget.subtitles) {
      if (pos >= s.start && pos < s.end) return s.text;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final name = p.basename(widget.videoPath);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Colors.white24,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            name,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
          if (widget.subtitles.isEmpty)
            const Padding(
              padding: EdgeInsets.all(8),
              child: Text(
                '인식된 자막이 없습니다.',
                style: TextStyle(color: Colors.orangeAccent, fontSize: 12),
              ),
            ),
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  _initialized
                      ? Video(controller: _videoCtrl)
                      : const ColoredBox(
                          color: Colors.black,
                          child: Center(
                            child: CircularProgressIndicator(
                              color: Colors.deepPurple,
                            ),
                          ),
                        ),
                  if (_initialized)
                    StreamBuilder<Duration>(
                      stream: _player.stream.position,
                      builder: (_, snap) {
                        final text = _currentSubtitle(
                          snap.data ?? Duration.zero,
                        );
                        if (text == null) return const SizedBox.shrink();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black54,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              text,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                shadows: [
                                  Shadow(
                                    blurRadius: 3,
                                    color: Colors.black,
                                    offset: Offset(1, 1),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          if (_initialized)
            StreamBuilder<bool>(
              stream: _player.stream.playing,
              builder: (_, snap) {
                final playing = snap.data ?? false;
                return IconButton(
                  iconSize: 44,
                  icon: Icon(
                    playing
                        ? Icons.pause_circle_filled
                        : Icons.play_circle_filled,
                    color: Colors.deepPurple,
                  ),
                  onPressed: () async {
                    if (_player.state.playing) {
                      await _player.pause();
                    } else {
                      await _player.play();
                    }
                  },
                );
              },
            ),
          const SizedBox(height: 8),
          if (widget.subtitles.isNotEmpty) ...[
            const Divider(color: Color(0xFF2A2A2A)),
            const Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '인식된 자막',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: widget.subtitles.length,
                itemBuilder: (_, i) {
                  final s = widget.subtitles[i];
                  final start =
                      '${s.start.inMinutes}:${(s.start.inSeconds % 60).toString().padLeft(2, '0')}';
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          start,
                          style: const TextStyle(
                            color: Colors.deepPurpleAccent,
                            fontSize: 11,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            s.text,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}
