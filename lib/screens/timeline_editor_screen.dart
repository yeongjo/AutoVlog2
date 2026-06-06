import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/timeline_project.dart';
import '../services/app_state.dart';
import '../services/timeline_selection.dart';
import 'progress_screen.dart';

class TimelineEditorScreen extends StatefulWidget {
  final TimelineProject initialProject;
  final String? outputPath;

  const TimelineEditorScreen({
    super.key,
    required this.initialProject,
    this.outputPath,
  });

  @override
  State<TimelineEditorScreen> createState() => _TimelineEditorScreenState();
}

class _TimelineEditorScreenState extends State<TimelineEditorScreen> {
  late TimelineProject _project;
  String? _rangeAnchorClipId;

  @override
  void initState() {
    super.initState();
    _project = widget.initialProject;
  }

  TimelineClip? get _selectedClip {
    if (_project.selectedClipIds.length != 1) return null;
    final id = _project.selectedClipIds.single;
    for (final layer in _project.layers) {
      for (final clip in layer.clips) {
        if (clip.id == id) return clip;
      }
    }
    return null;
  }

  TimelineLayer? get _selectedLayer {
    final clip = _selectedClip;
    if (clip == null) return null;
    for (final layer in _project.layers) {
      if (layer.id == clip.layerId) return layer;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF101010),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A1A2E),
        title: Text(_project.name),
        actions: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Center(
              child: ElevatedButton.icon(
                icon: const Icon(Icons.movie_creation_outlined, size: 18),
                label: Text(
                  'Export ${_formatDuration(_project.exportDuration)}',
                ),
                onPressed: _exportDurationIsEmpty ? null : _exportTimeline,
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.deepPurple,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: 260, child: _MediaPanel(project: _project)),
                const VerticalDivider(width: 1, color: Colors.white12),
                Expanded(
                  child: _PreviewPanel(
                    project: _project,
                    outputPath: widget.outputPath,
                  ),
                ),
                const VerticalDivider(width: 1, color: Colors.white12),
                SizedBox(
                  width: 300,
                  child: _InspectorPanel(
                    project: _project,
                    selectedClip: _selectedClip,
                    selectedLayer: _selectedLayer,
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: Colors.white12),
          SizedBox(
            height: 260,
            child: _TimelinePanel(
              project: _project,
              onClipTap: _selectClip,
              onClearSelection: () {
                setState(() {
                  _project = TimelineSelection.clear(_project);
                  _rangeAnchorClipId = null;
                });
              },
            ),
          ),
        ],
      ),
    );
  }

  bool get _exportDurationIsEmpty => _project.exportDuration <= Duration.zero;

  void _exportTimeline() {
    context.read<AppState>().beginTimelineRerender(_project);
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const ProgressScreen()),
    );
  }

  void _selectClip(String clipId, {required bool toggle, required bool range}) {
    setState(() {
      if (range && _rangeAnchorClipId != null) {
        _project = TimelineSelection.selectRange(
          _project,
          anchorClipId: _rangeAnchorClipId!,
          targetClipId: clipId,
        );
      } else if (toggle) {
        _project = TimelineSelection.toggle(_project, clipId: clipId);
        _rangeAnchorClipId = clipId;
      } else {
        _project = TimelineSelection.selectSingle(_project, clipId: clipId);
        _rangeAnchorClipId = clipId;
      }
    });
  }
}

class _MediaPanel extends StatelessWidget {
  final TimelineProject project;

  const _MediaPanel({required this.project});

  @override
  Widget build(BuildContext context) {
    final clips = project.layers.expand((layer) => layer.clips).toList();
    final sources = <String, TimelineClip>{};
    for (final clip in clips) {
      sources.putIfAbsent(clip.sourceId, () => clip);
    }

    return _Panel(
      title: '미디어',
      child: sources.isEmpty
          ? const _EmptyText('타임라인에 포함된 미디어가 없습니다.')
          : ListView.separated(
              padding: const EdgeInsets.all(12),
              itemCount: sources.length,
              separatorBuilder: (_, _) =>
                  const Divider(height: 1, color: Colors.white10),
              itemBuilder: (context, index) {
                final clip = sources.values.elementAt(index);
                return ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(_kindIcon(clip.kind), color: Colors.white70),
                  title: Text(
                    clip.name ?? _fileName(clip.sourceId),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                  subtitle: Text(
                    _kindLabel(clip.kind),
                    style: const TextStyle(color: Colors.white54),
                  ),
                  trailing: IconButton(
                    tooltip: '타임라인 추가',
                    icon: const Icon(Icons.add, color: Colors.white70),
                    onPressed: null,
                  ),
                );
              },
            ),
    );
  }
}

class _PreviewPanel extends StatelessWidget {
  final TimelineProject project;
  final String? outputPath;

  const _PreviewPanel({required this.project, required this.outputPath});

  @override
  Widget build(BuildContext context) {
    final activeClip = _topVideoClipAtPlayhead(project);
    return _Panel(
      title: '미리보기',
      trailing: Text(
        _formatDuration(project.playhead),
        style: const TextStyle(color: Colors.white54, fontSize: 12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Expanded(
              child: Container(
                width: double.infinity,
                decoration: BoxDecoration(
                  color: Colors.black,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Colors.white12),
                ),
                child: Center(
                  child: activeClip == null
                      ? const _EmptyText('현재 재생 헤드 위치에 영상 클립이 없습니다.')
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _kindIcon(activeClip.kind),
                              color: Colors.deepPurpleAccent,
                              size: 48,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              activeClip.name ?? _fileName(activeClip.sourceId),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${_formatDuration(activeClip.timelineStart)} - ${_formatDuration(activeClip.timelineEnd)}',
                              style: const TextStyle(color: Colors.white54),
                            ),
                          ],
                        ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: const [
                IconButton(
                  tooltip: '재생',
                  onPressed: null,
                  icon: Icon(Icons.play_arrow),
                ),
                IconButton(
                  tooltip: '볼륨',
                  onPressed: null,
                  icon: Icon(Icons.volume_up),
                ),
                IconButton(
                  tooltip: '전체화면',
                  onPressed: null,
                  icon: Icon(Icons.fullscreen),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InspectorPanel extends StatelessWidget {
  final TimelineProject project;
  final TimelineClip? selectedClip;
  final TimelineLayer? selectedLayer;

  const _InspectorPanel({
    required this.project,
    required this.selectedClip,
    required this.selectedLayer,
  });

  @override
  Widget build(BuildContext context) {
    final clip = selectedClip;
    return _Panel(
      title: '인스펙터',
      child: ListView(
        padding: const EdgeInsets.all(14),
        children: clip == null
            ? [
                _Property('프로젝트', project.name),
                _Property('Export 길이', _formatDuration(project.exportDuration)),
                _Property('선택 클립', '${project.selectedClipIds.length}개'),
                _Property('레이어', '${project.layers.length}개'),
              ]
            : [
                _Property('이름', clip.name ?? _fileName(clip.sourceId)),
                _Property('레이어', selectedLayer?.name ?? clip.layerId),
                _Property('종류', _kindLabel(clip.kind)),
                _Property('시작', _formatDuration(clip.timelineStart)),
                _Property('길이', _formatDuration(clip.timelineDuration)),
                _Property('원본 시작', _formatDuration(clip.sourceStart)),
                _Property('원본 길이', _formatDuration(clip.sourceDuration)),
                _Property('볼륨', clip.volume.toStringAsFixed(2)),
                _Property('속도', '${clip.speed.toStringAsFixed(2)}x'),
                _Property('활성', clip.enabled ? '켜짐' : '꺼짐'),
                if (clip.text != null) _Property('자막', clip.text!),
              ],
      ),
    );
  }
}

class _TimelinePanel extends StatelessWidget {
  static const double _pixelsPerSecond = 48;
  static const double _layerHeaderWidth = 128;

  final TimelineProject project;
  final void Function(
    String clipId, {
    required bool toggle,
    required bool range,
  })
  onClipTap;
  final VoidCallback onClearSelection;

  const _TimelinePanel({
    required this.project,
    required this.onClipTap,
    required this.onClearSelection,
  });

  @override
  Widget build(BuildContext context) {
    final totalWidth =
        (project.exportDuration.inMilliseconds / 1000 * _pixelsPerSecond).clamp(
          900.0,
          6000.0,
        );

    return _Panel(
      title: '타임라인',
      trailing: Text(
        '${project.selectedClipIds.length} selected',
        style: const TextStyle(color: Colors.white54, fontSize: 12),
      ),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onClearSelection,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: _layerHeaderWidth + totalWidth,
            child: Column(
              children: [
                _Ruler(width: totalWidth, project: project),
                Expanded(
                  child: ListView.builder(
                    itemCount: project.layers.length,
                    itemBuilder: (context, index) {
                      final layer = project.layers[index];
                      return _LayerRow(
                        layer: layer,
                        selectedClipIds: project.selectedClipIds,
                        totalWidth: totalWidth,
                        pixelsPerSecond: _pixelsPerSecond,
                        layerHeaderWidth: _layerHeaderWidth,
                        onClipTap: onClipTap,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Ruler extends StatelessWidget {
  final double width;
  final TimelineProject project;

  const _Ruler({required this.width, required this.project});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 34,
      child: Row(
        children: [
          const SizedBox(width: _TimelinePanel._layerHeaderWidth),
          SizedBox(
            width: width,
            child: CustomPaint(painter: _RulerPainter(project.exportDuration)),
          ),
        ],
      ),
    );
  }
}

class _LayerRow extends StatelessWidget {
  final TimelineLayer layer;
  final Set<String> selectedClipIds;
  final double totalWidth;
  final double pixelsPerSecond;
  final double layerHeaderWidth;
  final void Function(
    String clipId, {
    required bool toggle,
    required bool range,
  })
  onClipTap;

  const _LayerRow({
    required this.layer,
    required this.selectedClipIds,
    required this.totalWidth,
    required this.pixelsPerSecond,
    required this.layerHeaderWidth,
    required this.onClipTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 66,
      child: Row(
        children: [
          Container(
            width: layerHeaderWidth,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            color: const Color(0xFF181818),
            child: Row(
              children: [
                Icon(_layerIcon(layer.type), color: Colors.white70, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    layer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                Icon(
                  layer.locked ? Icons.lock : Icons.lock_open,
                  color: Colors.white38,
                  size: 16,
                ),
              ],
            ),
          ),
          Container(
            width: totalWidth,
            decoration: const BoxDecoration(
              border: Border(
                top: BorderSide(color: Colors.white10),
                bottom: BorderSide(color: Colors.white10),
              ),
            ),
            child: Stack(
              children: [
                for (final clip in layer.clips)
                  _ClipBlock(
                    clip: clip,
                    selected: selectedClipIds.contains(clip.id),
                    pixelsPerSecond: pixelsPerSecond,
                    onTap: (details) {
                      final keys = HardwareKeyboard.instance.logicalKeysPressed;
                      onClipTap(
                        clip.id,
                        toggle:
                            keys.contains(LogicalKeyboardKey.controlLeft) ||
                            keys.contains(LogicalKeyboardKey.controlRight),
                        range:
                            keys.contains(LogicalKeyboardKey.shiftLeft) ||
                            keys.contains(LogicalKeyboardKey.shiftRight),
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ClipBlock extends StatelessWidget {
  final TimelineClip clip;
  final bool selected;
  final double pixelsPerSecond;
  final GestureTapDownCallback onTap;

  const _ClipBlock({
    required this.clip,
    required this.selected,
    required this.pixelsPerSecond,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final left = clip.timelineStart.inMilliseconds / 1000 * pixelsPerSecond;
    final width =
        (clip.timelineDuration.inMilliseconds / 1000 * pixelsPerSecond).clamp(
          28.0,
          double.infinity,
        );

    return Positioned(
      left: left,
      top: 10,
      width: width,
      height: 44,
      child: GestureDetector(
        onTapDown: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          decoration: BoxDecoration(
            color: _clipColor(clip.kind),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
              color: selected ? Colors.white : Colors.white24,
              width: selected ? 2 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                clip.text ?? clip.name ?? _fileName(clip.sourceId),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                _formatDuration(clip.timelineDuration),
                style: const TextStyle(color: Colors.white70, fontSize: 10),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  final String title;
  final Widget child;
  final Widget? trailing;

  const _Panel({required this.title, required this.child, this.trailing});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          color: const Color(0xFF171717),
          child: Row(
            children: [
              Text(
                title,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const Spacer(),
              ?trailing,
            ],
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}

class _Property extends StatelessWidget {
  final String label;
  final String value;

  const _Property(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.white54, fontSize: 12),
          ),
          const SizedBox(height: 3),
          Text(value, style: const TextStyle(color: Colors.white)),
        ],
      ),
    );
  }
}

class _EmptyText extends StatelessWidget {
  final String text;

  const _EmptyText(this.text);

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: const TextStyle(color: Colors.white54),
        ),
      ),
    );
  }
}

class _RulerPainter extends CustomPainter {
  final Duration duration;

  const _RulerPainter(this.duration);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white24
      ..strokeWidth = 1;
    final textPainter = TextPainter(textDirection: TextDirection.ltr);
    final seconds = duration.inSeconds.clamp(1, 36000);
    final pixelsPerSecond = size.width / seconds;

    for (var second = 0; second <= seconds; second += 5) {
      final x = second * pixelsPerSecond;
      canvas.drawLine(Offset(x, 16), Offset(x, 28), paint);
      textPainter.text = TextSpan(
        text: _formatDuration(Duration(seconds: second)),
        style: const TextStyle(color: Colors.white54, fontSize: 10),
      );
      textPainter.layout();
      textPainter.paint(canvas, Offset(x + 4, 2));
    }
  }

  @override
  bool shouldRepaint(covariant _RulerPainter oldDelegate) {
    return duration != oldDelegate.duration;
  }
}

TimelineClip? _topVideoClipAtPlayhead(TimelineProject project) {
  for (final layer in project.layers.reversed) {
    if (layer.type != TimelineLayerType.video || !layer.visible) continue;
    for (final clip in layer.clips) {
      if (!clip.enabled) continue;
      if (clip.timelineStart <= project.playhead &&
          clip.timelineEnd >= project.playhead) {
        return clip;
      }
    }
  }
  return null;
}

IconData _kindIcon(TimelineClipKind kind) {
  return switch (kind) {
    TimelineClipKind.video => Icons.movie,
    TimelineClipKind.photo => Icons.image,
    TimelineClipKind.audio => Icons.music_note,
    TimelineClipKind.subtitle => Icons.subtitles,
  };
}

IconData _layerIcon(TimelineLayerType type) {
  return switch (type) {
    TimelineLayerType.video => Icons.movie,
    TimelineLayerType.music => Icons.music_note,
    TimelineLayerType.subtitle => Icons.subtitles,
  };
}

String _kindLabel(TimelineClipKind kind) {
  return switch (kind) {
    TimelineClipKind.video => '영상',
    TimelineClipKind.photo => '사진',
    TimelineClipKind.audio => '오디오',
    TimelineClipKind.subtitle => '자막',
  };
}

Color _clipColor(TimelineClipKind kind) {
  return switch (kind) {
    TimelineClipKind.video => const Color(0xFF3D4A8A),
    TimelineClipKind.photo => const Color(0xFF326A5D),
    TimelineClipKind.audio => const Color(0xFF6B4A87),
    TimelineClipKind.subtitle => const Color(0xFF8A6332),
  };
}

String _fileName(String path) {
  return File(path).uri.pathSegments.isEmpty
      ? path
      : File(path).uri.pathSegments.last;
}

String _formatDuration(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  final millis = duration.inMilliseconds
      .remainder(1000)
      .toString()
      .padLeft(3, '0');
  return hours > 0
      ? '$hours:$minutes:$seconds.$millis'
      : '$minutes:$seconds.$millis';
}
