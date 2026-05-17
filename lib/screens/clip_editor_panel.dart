import 'dart:io';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';
import '../models/clip_analysis.dart';
import '../services/app_state.dart';
import 'progress_screen.dart';

class ClipEditorPanel extends StatelessWidget {
  const ClipEditorPanel({super.key});

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    final editor = appState.editPlanEditor;
    if (editor == null) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text('클립 편집', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
            const Spacer(),
            Text('${editor.clips.length}개', style: TextStyle(color: Colors.grey[500], fontSize: 13)),
          ],
        ),
        const SizedBox(height: 12),
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: editor.clips.length,
          onReorder: appState.reorderClip,
          itemBuilder: (context, i) {
            return _ClipCard(
              key: ValueKey(editor.clips[i].analysis.item.path),
              clip: editor.clips[i],
              canDelete: editor.clips.length > 1,
              onDelete: () => appState.removeClip(i),
              onTrim: (start, duration) => appState.trimClip(i, start, duration),
            );
          },
        ),
        const SizedBox(height: 16),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('다시 렌더링'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.deepPurple,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: () {
              appState.beginRerender(editor.toEditPlan());
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const ProgressScreen()),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _ClipCard extends StatefulWidget {
  final EditClip clip;
  final bool canDelete;
  final VoidCallback onDelete;
  final void Function(Duration start, Duration duration) onTrim;

  const _ClipCard({
    super.key,
    required this.clip,
    required this.canDelete,
    required this.onDelete,
    required this.onTrim,
  });

  @override
  State<_ClipCard> createState() => _ClipCardState();
}

class _ClipCardState extends State<_ClipCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final clip = widget.clip;
    final isVideo = clip.analysis.item.type == MediaType.video;
    final totalDur = clip.analysis.item.duration;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            leading: _Thumbnail(path: clip.analysis.thumbnailPath ?? clip.analysis.item.path),
            title: Text(
              clip.analysis.item.name,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: Text(
              _durationLabel(clip.duration),
              style: TextStyle(color: Colors.grey[500], fontSize: 11),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isVideo)
                  IconButton(
                    icon: const Icon(Icons.play_circle_outline, color: Colors.white54, size: 20),
                    tooltip: '미리보기',
                    onPressed: () => _showPreview(context, clip),
                  ),
                if (isVideo && totalDur != null)
                  IconButton(
                    icon: Icon(
                      _expanded ? Icons.expand_less : Icons.tune,
                      color: Colors.white54,
                      size: 20,
                    ),
                    onPressed: () => setState(() => _expanded = !_expanded),
                  ),
                if (widget.canDelete)
                  IconButton(
                    icon: const Icon(Icons.delete_outline, color: Colors.red, size: 20),
                    onPressed: widget.onDelete,
                  ),
                const Icon(Icons.drag_handle, color: Colors.white24, size: 20),
              ],
            ),
          ),
          if (_expanded && isVideo && totalDur != null)
            _TrimSlider(
              clip: clip,
              totalDuration: totalDur,
              onTrim: widget.onTrim,
            ),
        ],
      ),
    );
  }

  void _showPreview(BuildContext context, EditClip clip) {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1A1A2E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (_) => _ClipPreviewSheet(clip: clip),
    );
  }

  String _durationLabel(Duration dur) {
    final s = dur.inSeconds;
    final f = (dur.inMilliseconds % 1000) ~/ 100;
    return '$s.${f}초';
  }
}

class _ClipPreviewSheet extends StatefulWidget {
  final EditClip clip;
  const _ClipPreviewSheet({required this.clip});

  @override
  State<_ClipPreviewSheet> createState() => _ClipPreviewSheetState();
}

class _ClipPreviewSheetState extends State<_ClipPreviewSheet> {
  VideoPlayerController? _controller;
  bool _initialized = false;
  bool _looping = false;

  Duration get _trimStart => widget.clip.start;
  Duration get _trimEnd => widget.clip.start + widget.clip.duration;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  Future<void> _initController() async {
    final ctrl = VideoPlayerController.file(File(widget.clip.analysis.item.path));
    _controller = ctrl;
    await ctrl.initialize();
    await ctrl.seekTo(_trimStart);
    ctrl.addListener(_onPosition);
    if (mounted) {
      setState(() => _initialized = true);
      await ctrl.play();
    }
  }

  void _onPosition() {
    final ctrl = _controller;
    if (ctrl == null || !ctrl.value.isPlaying) return;
    if (ctrl.value.position >= _trimEnd) {
      if (_looping) {
        ctrl.seekTo(_trimStart);
      } else {
        ctrl.pause();
      }
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onPosition);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = _controller;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
          const SizedBox(height: 12),
          Text(
            widget.clip.analysis.item.name,
            style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          AspectRatio(
            aspectRatio: _initialized && ctrl != null ? ctrl.value.aspectRatio : 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: _initialized && ctrl != null
                  ? VideoPlayer(ctrl)
                  : const ColoredBox(
                      color: Colors.black,
                      child: Center(child: CircularProgressIndicator(color: Colors.deepPurple)),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          if (_initialized && ctrl != null) ...[
            ValueListenableBuilder(
              valueListenable: ctrl,
              builder: (_, value, __) {
                final pos = value.position;
                final trimDur = _trimEnd - _trimStart;
                final rawElapsed = pos - _trimStart;
                final elapsed = rawElapsed < Duration.zero ? Duration.zero : (rawElapsed > trimDur ? trimDur : rawElapsed);
                final progress = trimDur.inMilliseconds > 0
                    ? elapsed.inMilliseconds / trimDur.inMilliseconds
                    : 0.0;
                return Column(
                  children: [
                    LinearProgressIndicator(
                      value: progress.toDouble(),
                      backgroundColor: Colors.white12,
                      color: Colors.deepPurple,
                      minHeight: 3,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(_fmt(elapsed), style: TextStyle(color: Colors.grey[400], fontSize: 11)),
                        Text(_fmt(trimDur), style: TextStyle(color: Colors.grey[400], fontSize: 11)),
                      ],
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(Icons.replay, color: Colors.white70),
                  onPressed: () async {
                    await ctrl.seekTo(_trimStart);
                    await ctrl.play();
                  },
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder(
                  valueListenable: ctrl,
                  builder: (_, value, __) => IconButton(
                    iconSize: 40,
                    icon: Icon(
                      value.isPlaying ? Icons.pause_circle_filled : Icons.play_circle_filled,
                      color: Colors.deepPurple,
                    ),
                    onPressed: () {
                      if (ctrl.value.isPlaying) {
                        ctrl.pause();
                      } else {
                        if (ctrl.value.position >= _trimEnd) ctrl.seekTo(_trimStart);
                        ctrl.play();
                      }
                    },
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder(
                  valueListenable: ctrl,
                  builder: (_, __, ___) => IconButton(
                    icon: Icon(
                      Icons.loop,
                      color: _looping ? Colors.deepPurpleAccent : Colors.white38,
                    ),
                    onPressed: () => setState(() => _looping = !_looping),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _fmt(Duration d) {
    final s = d.inSeconds;
    final f = (d.inMilliseconds % 1000) ~/ 100;
    return '$s.${f}초';
  }
}

class _TrimSlider extends StatefulWidget {
  final EditClip clip;
  final Duration totalDuration;
  final void Function(Duration start, Duration duration) onTrim;

  const _TrimSlider({
    required this.clip,
    required this.totalDuration,
    required this.onTrim,
  });

  @override
  State<_TrimSlider> createState() => _TrimSliderState();
}

class _TrimSliderState extends State<_TrimSlider> {
  late double _start;
  late double _end;

  @override
  void initState() {
    super.initState();
    _syncFromClip();
  }

  @override
  void didUpdateWidget(_TrimSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.clip != widget.clip) _syncFromClip();
  }

  void _syncFromClip() {
    final total = widget.totalDuration.inMilliseconds.toDouble();
    _start = widget.clip.start.inMilliseconds.toDouble();
    _end = (_start + widget.clip.duration.inMilliseconds).clamp(0.0, total);
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.totalDuration.inMilliseconds.toDouble();
    const minGap = 500.0;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(_fmt(_start), style: TextStyle(color: Colors.grey[400], fontSize: 11)),
              Text('구간: ${_fmt(_end - _start)}', style: TextStyle(color: Colors.deepPurpleAccent, fontSize: 11)),
              Text(_fmt(_end), style: TextStyle(color: Colors.grey[400], fontSize: 11)),
            ],
          ),
          RangeSlider(
            values: RangeValues(_start, _end),
            min: 0,
            max: total,
            activeColor: Colors.deepPurple,
            inactiveColor: Colors.white12,
            onChanged: (v) {
              if (v.end - v.start < minGap) return;
              setState(() {
                _start = v.start;
                _end = v.end;
              });
            },
            onChangeEnd: (_) {
              widget.onTrim(
                Duration(milliseconds: _start.round()),
                Duration(milliseconds: (_end - _start).round()),
              );
            },
          ),
        ],
      ),
    );
  }

  String _fmt(double ms) {
    final total = ms.round();
    final s = total ~/ 1000;
    final f = (total % 1000) ~/ 100;
    return '$s.${f}초';
  }
}

class _Thumbnail extends StatelessWidget {
  final String path;
  const _Thumbnail({required this.path});

  @override
  Widget build(BuildContext context) {
    final file = File(path);
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: file.existsSync()
          ? Image.file(file, width: 52, height: 52, fit: BoxFit.cover)
          : Container(
              width: 52,
              height: 52,
              color: Colors.white12,
              child: const Icon(Icons.image, color: Colors.white24, size: 20),
            ),
    );
  }
}
