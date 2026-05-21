import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import '../models/clip_analysis.dart';
import '../services/app_state.dart';
import '../services/frame_extractor.dart';
import '../services/renderer.dart';
import 'progress_screen.dart';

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
                const _SubtitlePanel(),
                const SizedBox(height: 24),
                const _StabilizationPanel(),
                const SizedBox(height: 24),
                _DurationSelector(
                  value: context.watch<AppState>().targetDuration,
                  onChange: (d) {
                    context.read<AppState>().targetDuration = d;
                    setState(() {});
                  },
                ),
                const SizedBox(height: 24),
                _AspectRatioSelector(
                  value: context.watch<AppState>().aspectRatio,
                  onChange: (ratio) {
                    context.read<AppState>().aspectRatio = ratio;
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
              Expanded(child: _RateSelectedButton(selectedCount: state.selectedItemCount)),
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
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.amber),
              )
            : const Icon(Icons.star, size: 16),
        label: Text(
          _loading
              ? '별점 추가 중...'
              : '선택된 ${widget.selectedCount}개 사진에 별점 1개 추가',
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
    final avgSlotMs =
        avgVideoMs * videoRatio + avgPhotoMs * (1 - videoRatio);
    if (avgSlotMs == 0) return (0, 0);
    final total = (targetMs / avgSlotMs).round();
    final videos = (total * videoRatio).round().clamp(0, widget.videoCount);
    final photos = (total * (1 - videoRatio)).round().clamp(0, widget.photoCount);
    return (photos, videos);
  }

  bool get _isAuto =>
      (_sliderValue - _autoRatio).abs() < 0.5 / _divisions;

  @override
  Widget build(BuildContext context) {
    final (previewPhotos, previewVideos) = _estimateCounts(_sliderValue);
    final isAuto = _isAuto;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.photo_library_outlined,
                size: 13, color: Colors.tealAccent),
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
                  decoration:
                      isAuto ? null : TextDecoration.underline,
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
                  thumbShape:
                      const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape:
                      const RoundSliderOverlayShape(overlayRadius: 12),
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

    final label = percent >= 1.0
        ? '전체 사용'
        : '상위 ${(percent * 100).round()}%';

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
          final barH = count > 0 ? (count / maxCount * 28).clamp(2.0, 28.0) : 0.0;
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
  const _DateHeader({required this.label});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(
        children: [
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

  const _MediaScrollView({
    required this.groupedItems,
    required this.dateLabel,
  });

  @override
  Widget build(BuildContext context) {
    // Flatten into sliver sections: header + grid per date group
    final slivers = <Widget>[];
    for (final entry in groupedItems.entries) {
      slivers.add(
        SliverToBoxAdapter(
          child: _DateHeader(label: dateLabel(entry.key)),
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

class _AudioPanel extends StatelessWidget {
  final TextEditingController bgmStartController;

  const _AudioPanel({required this.bgmStartController});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final hasBgm = state.bgmPath != null;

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
                  onTap: () => state.setBgmPath(null),
                  child: const Icon(Icons.close, size: 16, color: Colors.grey),
                ),
            ],
          ),
          if (hasBgm) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Text(
                  'BGM 시작 위치',
                  style: TextStyle(color: Colors.white70, fontSize: 13),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 64,
                  child: TextField(
                    controller: bgmStartController,
                    keyboardType: TextInputType.number,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: const InputDecoration(
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 6,
                      ),
                      filled: true,
                      fillColor: Color(0xFF2A2A2A),
                      border: OutlineInputBorder(borderSide: BorderSide.none),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                const Text(
                  '초',
                  style: TextStyle(color: Colors.white54, fontSize: 13),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SubtitlePanel extends StatefulWidget {
  const _SubtitlePanel();

  @override
  State<_SubtitlePanel> createState() => _SubtitlePanelState();
}

class _SubtitlePanelState extends State<_SubtitlePanel> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<AppState>().checkWhisper();
    });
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
              ],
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

class _StabilizationPanel extends StatelessWidget {
  const _StabilizationPanel();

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
                  '손떨림 보정 (Gyroflow)',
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
          ],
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
