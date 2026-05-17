import '../models/clip_analysis.dart';

class EditDecision {
  /// Select best clips to fill [targetDuration].
  /// Photos get [photoDuration] each; videos are trimmed around their best
  /// sampled highlight and can shrink to [minClipDuration].
  /// [bpm] — BGM의 BPM. 제공 시 클립 길이를 비트 단위로 스냅.
  static const _timeOrder = [
    TimeOfDay.morning,
    TimeOfDay.afternoon,
    TimeOfDay.evening,
    TimeOfDay.night,
    TimeOfDay.unknown,
  ];

  /// Returns the filtered + sorted clip list that [decide] will use.
  /// Pass this same list to AI story generation so clip_indices match.
  List<ClipAnalysis> sortUsable(List<ClipAnalysis> analyses) {
    final usable = analyses.where((a) => a.isUsable || a.item.pinned).toList();
    usable.sort((a, b) {
      final timeCmp = _timeOrder
          .indexOf(a.timeOfDay)
          .compareTo(_timeOrder.indexOf(b.timeOfDay));
      if (timeCmp != 0) return timeCmp;
      return b.score.compareTo(a.score);
    });
    return usable;
  }

  EditPlan decide({
    required List<ClipAnalysis> analyses,
    required StoryPlan story,
    Duration targetDuration = const Duration(seconds: 60),
    Duration photoDuration = const Duration(seconds: 3),
    Duration maxClipDuration = const Duration(seconds: 8),
    Duration minClipDuration = const Duration(seconds: 1),
    double? bpm,
  }) {
    final usable = sortUsable(analyses);

    final clips = <EditClip>[];
    var accumulated = Duration.zero;

    for (final clip in usable) {
      if (accumulated >= targetDuration) break;

      final remaining = targetDuration - accumulated;
      if (remaining < minClipDuration) break;

      var desiredDuration = clip.item.type == MediaType.photo
          ? _photoQualityDuration(clip, minClipDuration, photoDuration)
          : _scoreBasedDuration(clip, minClipDuration, maxClipDuration);
      if (bpm != null) {
        desiredDuration = _snapToBeat(desiredDuration, bpm, minClipDuration,
            clip.item.type == MediaType.photo ? photoDuration : maxClipDuration);
      }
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

  /// desiredDuration을 BPM 비트 배수로 가장 가까운 값으로 스냅.
  /// 1, 2, 4비트 후보 중 desiredDuration에 가장 가까운 것 선택.
  Duration _snapToBeat(
    Duration desired,
    double bpm,
    Duration minDuration,
    Duration maxDuration,
  ) {
    final beatMs = 60000.0 / bpm;
    // 비트 배수 후보: 1, 2, 4비트
    final candidates = [1, 2, 4].map((n) {
      final ms = (beatMs * n).round();
      return Duration(milliseconds: ms);
    }).where((d) => d >= minDuration && d <= maxDuration).toList();

    if (candidates.isEmpty) return desired;

    // desired에 가장 가까운 후보 선택
    return candidates.reduce((a, b) {
      final da = (a.inMilliseconds - desired.inMilliseconds).abs();
      final db = (b.inMilliseconds - desired.inMilliseconds).abs();
      return da <= db ? a : b;
    });
  }

  /// 사진 전용 퀄리티 기반 duration.
  /// score(AI), isBlurry, isDark, hasPeople 반영. motionScore 무시.
  Duration _photoQualityDuration(
    ClipAnalysis clip,
    Duration minDuration,
    Duration maxDuration,
  ) {
    final spanMs = maxDuration.inMilliseconds - minDuration.inMilliseconds;
    if (spanMs <= 0) return minDuration;

    // 흐리거나 어두우면 최소값 고정
    if (clip.isBlurry || clip.isDark) return minDuration;

    // photo_quality가 있으면 우선 사용, 없으면 일반 score fallback
    final rawScore = clip.photoQuality > 0 ? clip.photoQuality : clip.score;
    final norm = (rawScore.clamp(0, 10)) / 10.0;
    // 제곱으로 낮은 점수 페널티 강화
    final quality = norm * norm;

    return minDuration + Duration(milliseconds: (spanMs * quality).round());
  }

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
