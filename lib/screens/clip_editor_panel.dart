import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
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
            const Text(
              '클립 편집',
              style: TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.bold,
              ),
            ),
            const Spacer(),
            Text(
              '${editor.clips.length}개',
              style: TextStyle(color: Colors.grey[500], fontSize: 13),
            ),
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
              clipIndex: i,
              chapterLabel: editor.chapterLabel(editor.clips[i]),
              canDelete: editor.clips.length > 1,
              onDelete: () => appState.removeClip(i),
              onTrim: (start, duration) =>
                  appState.trimClip(i, start, duration),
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
              Navigator.of(
                context,
              ).push(MaterialPageRoute(builder: (_) => const ProgressScreen()));
            },
          ),
        ),
      ],
    );
  }
}

class _ClipCard extends StatefulWidget {
  final EditClip clip;
  final int clipIndex;
  final String? chapterLabel;
  final bool canDelete;
  final VoidCallback onDelete;
  final void Function(Duration start, Duration duration) onTrim;

  const _ClipCard({
    super.key,
    required this.clip,
    required this.clipIndex,
    this.chapterLabel,
    required this.canDelete,
    required this.onDelete,
    required this.onTrim,
  });

  @override
  State<_ClipCard> createState() => _ClipCardState();
}

class _ClipCardState extends State<_ClipCard> {
  bool _expanded = false;
  bool _subtitlesExpanded = false;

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
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 4,
            ),
            leading: _Thumbnail(
              path: clip.analysis.thumbnailPath ?? clip.analysis.item.path,
            ),
            title: Row(
              children: [
                if (widget.chapterLabel != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.deepPurple,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      widget.chapterLabel!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Expanded(
                  child: Text(
                    clip.analysis.item.name,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _durationLabel(clip.duration),
                    style: TextStyle(color: Colors.grey[500], fontSize: 11),
                  ),
                  const SizedBox(height: 6),
                  _DebugSignals(clip: clip),
                ],
              ),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isVideo)
                  IconButton(
                    icon: const Icon(
                      Icons.play_circle_outline,
                      color: Colors.white54,
                      size: 20,
                    ),
                    tooltip: '미리보기',
                    onPressed: () => _showPreview(context, clip),
                  ),
                if (isVideo && clip.analysis.subtitles.isNotEmpty)
                  IconButton(
                    icon: Icon(
                      Icons.subtitles,
                      color: _subtitlesExpanded ? Colors.deepPurpleAccent : Colors.white38,
                      size: 20,
                    ),
                    tooltip: '자막 편집',
                    onPressed: () => setState(() => _subtitlesExpanded = !_subtitlesExpanded),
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
                    icon: const Icon(
                      Icons.delete_outline,
                      color: Colors.red,
                      size: 20,
                    ),
                    onPressed: widget.onDelete,
                  ),
                const Icon(Icons.drag_handle, color: Colors.white24, size: 20),
              ],
            ),
          ),
          if (_subtitlesExpanded && isVideo && clip.analysis.subtitles.isNotEmpty)
            _SubtitleEditor(
              clip: clip,
              clipIndex: widget.clipIndex,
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
    return '$s.$f초';
  }
}

class _DebugSignals extends StatelessWidget {
  final EditClip clip;

  const _DebugSignals({required this.clip});

  @override
  Widget build(BuildContext context) {
    final analysis = clip.analysis;
    final signals = [
      'AI ${analysis.score}',
      'motion ${_score(analysis.motionScore)}',
      'shake ${_score(analysis.shakeScore)}',
      'highlight ${_time(clip.start)}',
    ];

    return Wrap(
      spacing: 4,
      runSpacing: 4,
      children: [
        for (final signal in signals) _DebugChip(label: signal),
        for (final reason in clip.selectionReasons) _DebugChip(label: reason),
      ],
    );
  }

  String _score(double? value) {
    if (value == null) return '-';
    return value.toStringAsFixed(2);
  }

  String _time(Duration value) {
    final s = value.inSeconds;
    final f = (value.inMilliseconds % 1000) ~/ 100;
    return '$s.$f초';
  }
}

class _DebugChip extends StatelessWidget {
  final String label;

  const _DebugChip({required this.label});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 140),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.white10,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.white12),
      ),
      child: Text(
        label,
        style: TextStyle(color: Colors.grey[400], fontSize: 10, height: 1.2),
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

class _ClipPreviewSheet extends StatefulWidget {
  final EditClip clip;
  const _ClipPreviewSheet({required this.clip});

  @override
  State<_ClipPreviewSheet> createState() => _ClipPreviewSheetState();
}

class _ClipPreviewSheetState extends State<_ClipPreviewSheet> {
  late final Player _player;
  late final VideoController _videoCtrl;
  bool _initialized = false;
  bool _looping = false;

  Duration get _trimStart => widget.clip.start;
  Duration get _trimEnd => widget.clip.start + widget.clip.duration;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _videoCtrl = VideoController(_player);
    _initPlayer();
  }

  Future<void> _initPlayer() async {
    await _player.open(Media(widget.clip.analysis.item.path), play: false);
    await _player.seek(_trimStart);
    _player.stream.position.listen(_onPosition);
    if (mounted) {
      setState(() => _initialized = true);
      await _player.play();
    }
  }

  void _onPosition(Duration pos) {
    if (!_player.state.playing) return;
    if (pos >= _trimEnd) {
      if (_looping) {
        _player.seek(_trimStart);
      } else {
        _player.pause();
      }
    }
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
            widget.clip.analysis.item.name,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 12),
          AspectRatio(
            aspectRatio: 16 / 9,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: _initialized
                  ? Video(controller: _videoCtrl)
                  : const ColoredBox(
                      color: Colors.black,
                      child: Center(
                        child: CircularProgressIndicator(
                          color: Colors.deepPurple,
                        ),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          if (_initialized) ...[
            StreamBuilder<Duration>(
              stream: _player.stream.position,
              builder: (_, snap) {
                final pos = snap.data ?? _trimStart;
                final trimDur = _trimEnd - _trimStart;
                final rawElapsed = pos - _trimStart;
                final elapsed = rawElapsed < Duration.zero
                    ? Duration.zero
                    : (rawElapsed > trimDur ? trimDur : rawElapsed);
                final progress = trimDur.inMilliseconds > 0
                    ? elapsed.inMilliseconds / trimDur.inMilliseconds
                    : 0.0;
                return Column(
                  children: [
                    LinearProgressIndicator(
                      value: progress.clamp(0.0, 1.0),
                      backgroundColor: Colors.white12,
                      color: Colors.deepPurple,
                      minHeight: 3,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _fmt(elapsed),
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 11,
                          ),
                        ),
                        Text(
                          _fmt(trimDur),
                          style: TextStyle(
                            color: Colors.grey[400],
                            fontSize: 11,
                          ),
                        ),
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
                    await _player.seek(_trimStart);
                    await _player.play();
                  },
                ),
                const SizedBox(width: 8),
                StreamBuilder<bool>(
                  stream: _player.stream.playing,
                  builder: (_, snap) {
                    final playing = snap.data ?? false;
                    return IconButton(
                      iconSize: 40,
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
                          if (_player.state.position >= _trimEnd) {
                            await _player.seek(_trimStart);
                          }
                          await _player.play();
                        }
                      },
                    );
                  },
                ),
                const SizedBox(width: 8),
                IconButton(
                  icon: Icon(
                    Icons.loop,
                    color: _looping ? Colors.deepPurpleAccent : Colors.white38,
                  ),
                  onPressed: () => setState(() => _looping = !_looping),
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
    return '$s.$f초';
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
              Text(
                _fmt(_start),
                style: TextStyle(color: Colors.grey[400], fontSize: 11),
              ),
              Text(
                '구간: ${_fmt(_end - _start)}',
                style: TextStyle(color: Colors.deepPurpleAccent, fontSize: 11),
              ),
              Text(
                _fmt(_end),
                style: TextStyle(color: Colors.grey[400], fontSize: 11),
              ),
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
    return '$s.$f초';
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

class _SubtitleEditor extends StatelessWidget {
  final EditClip clip;
  final int clipIndex;

  const _SubtitleEditor({required this.clip, required this.clipIndex});

  @override
  Widget build(BuildContext context) {
    final subs = clip.analysis.subtitles;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      decoration: BoxDecoration(
        color: Colors.black26,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: Text(
              '자막 (${subs.where((s) => s.enabled).length}/${subs.length})',
              style: TextStyle(color: Colors.grey[400], fontSize: 11, fontWeight: FontWeight.w600),
            ),
          ),
          for (var i = 0; i < subs.length; i++)
            _SubtitleRow(
              seg: subs[i],
              onToggle: () {
                context.read<AppState>().updateSubtitle(
                  clipIndex, i, subs[i].copyWith(enabled: !subs[i].enabled),
                );
              },
              onEdit: () => _showEditDialog(context, i, subs[i]),
            ),
          const SizedBox(height: 4),
        ],
      ),
    );
  }

  void _showEditDialog(BuildContext context, int subIndex, SubtitleSegment seg) {
    final controller = TextEditingController(text: seg.text);
    showDialog(
      context: context,
      builder: (ctx) {
        final state = ctx.read<AppState>();
        final fontFamily = switch (state.subtitleFontName) {
          'serif' => 'serif',
          'monospace' => 'monospace',
          _ => null,
        };
        final outlineColor = state.subtitleOutlineEnabled ? Colors.black : Colors.transparent;
        final outlineWidth = state.subtitleOutlineEnabled ? state.subtitleOutlineWidth : 0.0;

        return StatefulBuilder(
          builder: (ctx2, setState2) => AlertDialog(
            backgroundColor: const Color(0xFF1E1E1E),
            title: const Text('자막 편집', style: TextStyle(color: Colors.white, fontSize: 15)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: controller,
                  style: const TextStyle(color: Colors.white),
                  maxLines: 3,
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Colors.white10,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(8), borderSide: BorderSide.none),
                  ),
                  autofocus: true,
                  inputFormatters: [LengthLimitingTextInputFormatter(200)],
                  onChanged: (_) => setState2(() {}),
                ),
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF444444),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Center(
                    child: Container(
                      padding: state.subtitleBackgroundEnabled
                          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 2)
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
                              controller.text.isEmpty ? seg.text : controller.text,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 14,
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
                            controller.text.isEmpty ? seg.text : controller.text,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              fontFamily: fontFamily,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('취소', style: TextStyle(color: Colors.white54)),
              ),
              TextButton(
                onPressed: () {
                  final newText = controller.text.trim();
                  if (newText.isNotEmpty) {
                    context.read<AppState>().updateSubtitle(
                      clipIndex, subIndex, seg.copyWith(text: newText),
                    );
                  }
                  Navigator.pop(ctx);
                },
                child: const Text('저장', style: TextStyle(color: Colors.deepPurpleAccent)),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _SubtitleRow extends StatelessWidget {
  final SubtitleSegment seg;
  final VoidCallback onToggle;
  final VoidCallback onEdit;

  const _SubtitleRow({required this.seg, required this.onToggle, required this.onEdit});

  String _fmtTime(Duration d) {
    final s = d.inSeconds;
    final ms = (d.inMilliseconds % 1000) ~/ 100;
    return '$s.$ms초';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 36,
            child: Text(
              _fmtTime(seg.start),
              style: TextStyle(color: Colors.grey[600], fontSize: 10),
          ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              seg.text,
              style: TextStyle(
                color: seg.enabled ? Colors.white70 : Colors.white24,
                fontSize: 12,
                decoration: seg.enabled ? null : TextDecoration.lineThrough,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          IconButton(
            icon: const Icon(Icons.edit, size: 16, color: Colors.white38),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: onEdit,
          ),
          IconButton(
            icon: Icon(
              seg.enabled ? Icons.visibility : Icons.visibility_off,
              size: 16,
              color: seg.enabled ? Colors.deepPurpleAccent : Colors.white24,
            ),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: onToggle,
          ),
        ],
      ),
    );
  }
}
