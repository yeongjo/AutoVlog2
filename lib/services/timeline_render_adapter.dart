import '../models/clip_analysis.dart';
import '../models/timeline_project.dart';

class TimelineRenderAdapter {
  const TimelineRenderAdapter._();

  static EditPlan toEditPlan(TimelineProject project, EditPlan basePlan) {
    return toRenderInput(project, basePlan).editPlan;
  }

  static TimelineRenderInput toRenderInput(
    TimelineProject project,
    EditPlan basePlan,
  ) {
    final analysesByPath = <String, ClipAnalysis>{};
    for (final clip in basePlan.clips) {
      analysesByPath.putIfAbsent(clip.analysis.item.path, () => clip.analysis);
    }

    final videoLayer = project.layers
        .where((layer) => layer.type == TimelineLayerType.video)
        .where((layer) => layer.visible)
        .firstOrNull;
    if (videoLayer == null) {
      throw Exception('렌더링할 영상 레이어가 없습니다.');
    }

    final timelineVideoClips =
        videoLayer.clips
            .where((clip) => clip.enabled)
            .where(
              (clip) =>
                  clip.kind == TimelineClipKind.video ||
                  clip.kind == TimelineClipKind.photo,
            )
            .toList()
          ..sort((a, b) {
            final byStart = a.timelineStart.compareTo(b.timelineStart);
            if (byStart != 0) return byStart;
            return a.id.compareTo(b.id);
          });

    if (timelineVideoClips.isEmpty) {
      throw Exception('렌더링할 클립이 없습니다. 타임라인에 활성 영상/사진 클립을 추가해 주세요.');
    }

    var outputCursor = Duration.zero;
    final entries = <_VideoEntry>[];
    for (final timelineClip in timelineVideoClips) {
      final analysis = analysesByPath[timelineClip.sourceId];
      if (analysis == null) {
        throw Exception('렌더링 소스를 찾을 수 없습니다: ${timelineClip.sourceId}');
      }

      final editClip = EditClip(
        analysis: analysis.copyWith(subtitles: const []),
        start: timelineClip.sourceStart,
        duration: timelineClip.timelineDuration,
      );
      entries.add(_VideoEntry(timelineClip: timelineClip, editClip: editClip));
      outputCursor += timelineClip.timelineDuration;
    }

    final subtitleLayer = project.layers
        .where((layer) => layer.type == TimelineLayerType.subtitle)
        .where((layer) => layer.visible)
        .firstOrNull;
    final subtitlesByEntry = <int, List<SubtitleSegment>>{};
    if (subtitleLayer != null) {
      final subtitleClips =
          subtitleLayer.clips
              .where((clip) => clip.enabled)
              .where((clip) => clip.kind == TimelineClipKind.subtitle)
              .toList()
            ..sort((a, b) {
              final byStart = a.timelineStart.compareTo(b.timelineStart);
              if (byStart != 0) return byStart;
              return a.id.compareTo(b.id);
            });

      for (final subtitle in subtitleClips) {
        final text = subtitle.text?.trim();
        if (text == null || text.isEmpty) continue;
        for (var i = 0; i < entries.length; i++) {
          final entry = entries[i];
          final overlapStart = _maxDuration(
            subtitle.timelineStart,
            entry.timelineClip.timelineStart,
          );
          final overlapEnd = _minDuration(
            subtitle.timelineEnd,
            entry.timelineClip.timelineEnd,
          );
          if (overlapEnd <= overlapStart) continue;

          final localStart = overlapStart - entry.timelineClip.timelineStart;
          final localEnd = overlapEnd - entry.timelineClip.timelineStart;
          subtitlesByEntry
              .putIfAbsent(i, () => [])
              .add(
                SubtitleSegment(
                  start: entry.editClip.start + localStart,
                  end: entry.editClip.start + localEnd,
                  text: text,
                ),
              );
        }
      }
    }

    final editClips = <EditClip>[];
    for (var i = 0; i < entries.length; i++) {
      final entry = entries[i];
      final subtitles = subtitlesByEntry[i] ?? const <SubtitleSegment>[];
      editClips.add(
        EditClip(
          analysis: entry.editClip.analysis.copyWith(subtitles: subtitles),
          start: entry.editClip.start,
          duration: entry.editClip.duration,
          selectionReasons: entry.editClip.selectionReasons,
        ),
      );
    }

    return TimelineRenderInput(
      editPlan: EditPlan(
        clips: List.unmodifiable(editClips),
        story: basePlan.story,
        targetDuration: outputCursor,
      ),
      music: _musicInput(project),
    );
  }
}

class TimelineRenderInput {
  final EditPlan editPlan;
  final TimelineMusicInput? music;

  const TimelineRenderInput({required this.editPlan, this.music});
}

class TimelineMusicInput {
  final String path;
  final Duration timelineStart;
  final Duration sourceStart;
  final Duration sourceDuration;

  const TimelineMusicInput({
    required this.path,
    required this.timelineStart,
    required this.sourceStart,
    required this.sourceDuration,
  });
}

class _VideoEntry {
  final TimelineClip timelineClip;
  final EditClip editClip;

  const _VideoEntry({required this.timelineClip, required this.editClip});
}

Duration _maxDuration(Duration a, Duration b) => a > b ? a : b;

Duration _minDuration(Duration a, Duration b) => a < b ? a : b;

TimelineMusicInput? _musicInput(TimelineProject project) {
  final musicLayer = project.layers
      .where((layer) => layer.type == TimelineLayerType.music)
      .where((layer) => !layer.muted)
      .firstOrNull;
  if (musicLayer == null) return null;

  final musicClips =
      musicLayer.clips
          .where((clip) => clip.enabled)
          .where((clip) => clip.kind == TimelineClipKind.audio)
          .toList()
        ..sort((a, b) {
          final byStart = a.timelineStart.compareTo(b.timelineStart);
          if (byStart != 0) return byStart;
          return a.id.compareTo(b.id);
        });
  if (musicClips.isEmpty) return null;

  final clip = musicClips.first;
  return TimelineMusicInput(
    path: clip.sourceId,
    timelineStart: clip.timelineStart,
    sourceStart: clip.sourceStart,
    sourceDuration: clip.sourceDuration,
  );
}
