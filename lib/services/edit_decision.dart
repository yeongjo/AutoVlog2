import '../models/clip_analysis.dart';

class EditDecision {
  /// Select best clips to fill [targetDuration].
  /// Photos get [photoDuration] each; videos are trimmed around their best
  /// sampled highlight and can shrink to [minClipDuration].
  EditPlan decide({
    required List<ClipAnalysis> analyses,
    required StoryPlan story,
    Duration targetDuration = const Duration(seconds: 60),
    Duration photoDuration = const Duration(seconds: 3),
    Duration maxClipDuration = const Duration(seconds: 8),
    Duration minClipDuration = const Duration(seconds: 1),
  }) {
    final usable = analyses.where((a) => a.isUsable).toList();

    // Sort by time_of_day order then score
    final order = [
      TimeOfDay.morning,
      TimeOfDay.afternoon,
      TimeOfDay.evening,
      TimeOfDay.night,
      TimeOfDay.unknown,
    ];
    usable.sort((a, b) {
      final timeCmp = order
          .indexOf(a.timeOfDay)
          .compareTo(order.indexOf(b.timeOfDay));
      if (timeCmp != 0) return timeCmp;
      return b.score.compareTo(a.score); // higher score first within same time
    });

    final clips = <EditClip>[];
    var accumulated = Duration.zero;

    for (final clip in usable) {
      if (accumulated >= targetDuration) break;

      final remaining = targetDuration - accumulated;
      if (remaining < minClipDuration) break;

      final desiredDuration = clip.item.type == MediaType.photo
          ? photoDuration
          : _scoreBasedDuration(clip, minClipDuration, maxClipDuration);
      final clipDuration = _min(desiredDuration, remaining);
      final start = clip.item.type == MediaType.video
          ? _highlightStartFor(clip, clipDuration)
          : Duration.zero;

      clips.add(EditClip(analysis: clip, start: start, duration: clipDuration));
      accumulated += clipDuration;
    }

    return EditPlan(clips: clips, story: story, targetDuration: accumulated);
  }

  Duration _min(Duration a, Duration b) => a < b ? a : b;

  Duration _scoreBasedDuration(
    ClipAnalysis clip,
    Duration minDuration,
    Duration maxDuration,
  ) {
    final sourceMax = _min(clip.item.duration ?? maxDuration, maxDuration);
    if (sourceMax <= minDuration) return sourceMax;

    // AI 점수 기반 가중치 (제곱으로 낮은 점수 페널티 강화)
    final scoreNorm = (clip.score.clamp(0, 10)) / 10.0;
    final scoreWeight = scoreNorm * scoreNorm;

    // 모션 점수 기반 가중치: 정적 클립 페널티
    // null이면 중립(0.5), 0.0이면 최소, 1.0이면 최대
    final motionWeight = clip.motionScore ?? 0.5;

    // 둘 다 낮으면 minDuration에 가깝게 (지루하고 정적인 클립)
    final combined = scoreWeight * 0.6 + motionWeight * 0.4;
    final spanMs = sourceMax.inMilliseconds - minDuration.inMilliseconds;
    return minDuration + Duration(milliseconds: (spanMs * combined).round());
  }

  Duration _highlightStartFor(ClipAnalysis clip, Duration duration) {
    final sourceDuration = clip.item.duration;
    if (sourceDuration == null || sourceDuration <= duration) {
      return Duration.zero;
    }

    final visual = clip.highlightStart;
    final audio = clip.audioHighlightStart;

    // Blend: if both signals present, weight audio 40% / visual 60%.
    // If only one, use it directly.
    final Duration center;
    if (visual != null && audio != null) {
      final blended = (visual.inMilliseconds * 0.6 + audio.inMilliseconds * 0.4)
          .round();
      center = Duration(milliseconds: blended);
    } else {
      center = visual ?? audio ?? Duration.zero;
    }

    final half = Duration(milliseconds: duration.inMilliseconds ~/ 2);
    var start = center - half;
    if (start < Duration.zero) start = Duration.zero;

    final latestStart = sourceDuration - duration;
    if (start > latestStart) return latestStart;
    return start;
  }
}
