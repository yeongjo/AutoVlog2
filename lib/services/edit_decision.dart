import 'package:flutter/foundation.dart';
import '../models/clip_analysis.dart';
import 'bpm_analyzer.dart';

class EditDecision {
  /// Select best clips to fill [targetDuration].
  /// Photos get [photoDuration] each; videos are trimmed around their best
  /// sampled highlight and can shrink to [minClipDuration].
  /// [beatAnalysis] — BGM beat grid. 제공 시 컷 시작과 길이를 비트 단위로 스냅.
  /// [bpm] — legacy fallback. 제공 시 클립 길이를 비트 단위로 스냅.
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
    var usable = analyses.where((a) => a.isUsable || a.item.pinned).toList();
    debugPrint(
      '[EditDecision] sortUsable: input=${analyses.length}, usable=${usable.length}',
    );
    for (final a in analyses.take(5)) {
      debugPrint(
        '[EditDecision]   ${a.item.name}: score=${a.score}, blurry=${a.isBlurry}, dark=${a.isDark}, shake=${a.shakeScore?.toStringAsFixed(2)}, isUsable=${a.isUsable}',
      );
    }
    // Fallback: if strict filter eliminates everything, use all clips sorted by score.
    if (usable.isEmpty && analyses.isNotEmpty) {
      debugPrint(
        '[EditDecision] sortUsable: ALL filtered out → fallback to full list',
      );
      usable = List.of(analyses);
    }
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
    BeatAnalysis? beatAnalysis,
    double? bpm,
    double? videoRatio, // null = auto (mirror input ratio)
  }) {
    final usable = sortUsable(analyses);

    final clips = <EditClip>[];
    var accumulated = Duration.zero;
    final storyNeededPaths = _storyNeededPaths(usable, story);
    final candidates = _sequenceForStory(
      usable,
      storyNeededPaths,
      beatAnalysis: beatAnalysis?.isReliable == true ? beatAnalysis : null,
    );
    final reliableBeat = beatAnalysis?.isReliable == true ? beatAnalysis : null;

    final videoPool = candidates
        .where((c) => c.item.type == MediaType.video)
        .toList();
    // Use manual ratio if set, otherwise mirror the user's input ratio.
    final totalUsable = usable.length;
    final inputVideoRatio = totalUsable > 0
        ? videoPool.length / totalUsable
        : 0.0;
    final effectiveVideoRatio = videoRatio ?? inputVideoRatio;

    final avgSlotMs =
        (videoPool.isNotEmpty ? maxClipDuration.inMilliseconds : 0) *
            effectiveVideoRatio +
        photoDuration.inMilliseconds * (1 - effectiveVideoRatio);
    final estimatedTotalClips = avgSlotMs > 0
        ? (targetDuration.inMilliseconds / avgSlotMs).ceil()
        : candidates.length;
    final minVideoSlots = videoPool.isNotEmpty
        ? (estimatedTotalClips * effectiveVideoRatio).round().clamp(
            0,
            videoPool.length,
          )
        : 0;

    final reservedVideoPaths = videoPool
        .take(minVideoSlots)
        .map((c) => c.item.path)
        .toSet();

    EditClip makeClip(ClipAnalysis clip, Duration remaining) {
      var desiredDuration = clip.item.type == MediaType.photo
          ? _photoQualityDuration(clip, minClipDuration, photoDuration)
          : _scoreBasedDuration(clip, minClipDuration, maxClipDuration);
      if (reliableBeat != null) {
        desiredDuration = _snapToBeatGrid(
          desiredDuration,
          accumulated,
          reliableBeat,
          minClipDuration,
          clip.item.type == MediaType.photo ? photoDuration : maxClipDuration,
        );
      } else if (bpm != null) {
        desiredDuration = _snapToBeat(
          desiredDuration,
          bpm,
          minClipDuration,
          clip.item.type == MediaType.photo ? photoDuration : maxClipDuration,
        );
      }
      final clipDuration = _min(desiredDuration, remaining);
      final start = clip.item.type == MediaType.video
          ? _highlightStartFor(clip, clipDuration)
          : Duration.zero;
      return EditClip(
        analysis: clip,
        start: start,
        duration: clipDuration,
        selectionReasons: _selectionReasons(
          clip,
          storyNeededPaths.contains(clip.item.path),
        ),
      );
    }

    final pickedPaths = <String>{};

    // Pass 1: fill reserved video slots first (sorted by score, best first).
    for (final clip in videoPool.take(minVideoSlots)) {
      if (accumulated >= targetDuration) break;
      final remaining = targetDuration - accumulated;
      if (remaining < minClipDuration) break;
      final ec = makeClip(clip, remaining);
      clips.add(ec);
      accumulated += ec.duration;
      pickedPaths.add(clip.item.path);
    }

    // Pass 2: fill remaining time with candidates in story-score order,
    // skipping already-picked reserved videos.
    for (final clip in candidates) {
      if (accumulated >= targetDuration) break;
      if (pickedPaths.contains(clip.item.path)) continue;
      // Skip non-reserved videos that are crowded out by reserved ones to
      // avoid double-counting; non-reserved videos are still eligible here.
      if (reservedVideoPaths.contains(clip.item.path)) continue;

      final remaining = targetDuration - accumulated;
      if (remaining < minClipDuration) break;
      final ec = makeClip(clip, remaining);
      clips.add(ec);
      accumulated += ec.duration;
      pickedPaths.add(clip.item.path);
    }

    // Keep AI scoring for selection, then present the final timeline in the
    // actual capture order. Missing timestamps stay after timestamped media.
    clips.sort(_compareByTakenAt);

    debugPrint(
      '[EditDecision] decide: analyses=${analyses.length}, usable=${usable.length}, candidates=${candidates.length}, clips=${clips.length}, accumulated=${accumulated.inMilliseconds}ms',
    );
    return EditPlan(clips: clips, story: story, targetDuration: accumulated);
  }

  int _compareByTakenAt(EditClip a, EditClip b) {
    final at = a.analysis.item.takenAt;
    final bt = b.analysis.item.takenAt;
    if (at != null && bt != null) {
      final cmp = at.compareTo(bt);
      if (cmp != 0) return cmp;
    } else if (at != null) {
      return -1;
    } else if (bt != null) {
      return 1;
    }
    return a.analysis.item.path.compareTo(b.analysis.item.path);
  }

  List<ClipAnalysis> _sequenceForStory(
    List<ClipAnalysis> usable,
    Set<String> storyNeededPaths, {
    BeatAnalysis? beatAnalysis,
  }) {
    if (usable.length <= 2) return usable;

    final scored = usable.asMap().entries.toList()
      ..sort((a, b) {
        final aScore = _storyAwareScore(
          a.value,
          storyNeededPaths.contains(a.value.item.path),
        );
        final bScore = _storyAwareScore(
          b.value,
          storyNeededPaths.contains(b.value.item.path),
        );
        return bScore.compareTo(aScore);
      });

    final picked = <ClipAnalysis>[];
    for (final entry in scored) {
      final clip = entry.value;
      if (picked.isNotEmpty && _tooSimilar(picked.last, clip)) {
        final insertAt = picked.indexWhere((p) => !_tooSimilar(p, clip));
        if (insertAt == -1) {
          picked.add(clip);
        } else {
          picked.insert(insertAt + 1, clip);
        }
      } else {
        picked.add(clip);
      }
    }

    picked.sort((a, b) {
      final timeCmp = _timeOrder
          .indexOf(a.timeOfDay)
          .compareTo(_timeOrder.indexOf(b.timeOfDay));
      if (timeCmp != 0) return timeCmp;
      return 0;
    });

    final endingIdx = picked.lastIndexWhere(
      (clip) =>
          clip.score >= 7 && (clip.hasPeople || (clip.motionScore ?? 0) < 0.35),
    );
    if (endingIdx > -1 && endingIdx != picked.length - 1) {
      final ending = picked.removeAt(endingIdx);
      picked.add(ending);
    }

    if (beatAnalysis != null && beatAnalysis.energySegments.isNotEmpty) {
      _alignMotionToBgmEnergy(picked, beatAnalysis);
    }

    return picked;
  }

  Set<String> _storyNeededPaths(List<ClipAnalysis> usable, StoryPlan story) {
    final paths = <String>{};
    for (final chapter in story.chapters) {
      if (chapter.clipPaths.isNotEmpty) {
        paths.addAll(chapter.clipPaths.where((path) => path.isNotEmpty));
      } else {
        for (final idx in chapter.clipIndices) {
          if (idx >= 0 && idx < usable.length) {
            paths.add(usable[idx].item.path);
          }
        }
      }
    }
    return paths;
  }

  double _storyAwareScore(ClipAnalysis clip, bool storyNeeded) {
    final shakePenalty = (clip.shakeScore ?? 0) * 2.5;
    final peopleBonus = clip.hasPeople ? 0.6 : 0.0;
    final storyBonus = storyNeeded ? 1.0 : 0.0;
    final speechBonus = (clip.speechHighlight?.score ?? 0.0) * 0.8;
    // qualityScore(0~1): NIMA/Aesthetic(기술적 화질) + Gemma photoQuality(구도/감정) 혼합 → 최대 1.5점 보너스
    final aiQuality = clip.item.type == MediaType.photo && clip.photoQuality > 0
        ? clip.photoQuality / 10.0
        : null;
    final qualityBase = aiQuality != null
        ? (clip.item.qualityScore ?? 0.5) * 0.5 + aiQuality * 0.5
        : (clip.item.qualityScore ?? 0.5);
    final qualityBonus = qualityBase * 1.5;
    return clip.score +
        peopleBonus +
        storyBonus +
        speechBonus +
        qualityBonus -
        shakePenalty;
  }

  List<String> _selectionReasons(ClipAnalysis clip, bool storyNeeded) {
    final reasons = <String>[];
    if (clip.item.pinned) reasons.add('고정 선택');
    if (clip.score >= 7) reasons.add('고득점');
    if ((clip.item.qualityScore ?? 0) >= 0.7) reasons.add('화질 우수');
    if (clip.hasPeople) reasons.add('사람 등장');
    if (storyNeeded) reasons.add('스토리 핵심');
    if ((clip.motionScore ?? 0) >= 0.65) reasons.add('모션 강함');
    if (clip.audioHighlightStart != null) reasons.add('오디오 하이라이트');
    if (clip.speechHighlight != null) reasons.add('발화 하이라이트');
    if ((clip.shakeScore ?? 0) >= 0.45) reasons.add('흔들림 감점');
    if (clip.item.type == MediaType.video && clip.highlightStart != null) {
      reasons.add('영상 하이라이트');
    }
    if (reasons.isEmpty) reasons.add('균형 선택');
    return reasons;
  }

  bool _tooSimilar(ClipAnalysis a, ClipAnalysis b) {
    final overlap = a.keywords.toSet().intersection(b.keywords.toSet()).length;
    if (overlap >= 2) return true;
    if (a.hasPeople == b.hasPeople && a.timeOfDay == b.timeOfDay) {
      return a.scene == b.scene;
    }
    return false;
  }

  Duration _min(Duration a, Duration b) => a < b ? a : b;

  void _alignMotionToBgmEnergy(List<ClipAnalysis> picked, BeatAnalysis beat) {
    final rankedEnergy = beat.energySegments.toList()
      ..sort((a, b) => b.energy.compareTo(a.energy));
    final highEnergyCount = (picked.length / 3).ceil().clamp(1, picked.length);
    final highEnergySlots = rankedEnergy
        .take(highEnergyCount)
        .map((segment) => segment.start.inMilliseconds ~/ 4000)
        .where((idx) => idx >= 0 && idx < picked.length)
        .toSet();
    if (highEnergySlots.isEmpty) return;

    final highMotion =
        picked.where((clip) => (clip.motionScore ?? 0.0) >= 0.65).toList()
          ..sort(
            (a, b) => (b.motionScore ?? 0.0).compareTo(a.motionScore ?? 0.0),
          );
    if (highMotion.isEmpty) return;

    var motionIdx = 0;
    for (final slot in highEnergySlots.toList()..sort()) {
      if (motionIdx >= highMotion.length) break;
      final target = highMotion[motionIdx++];
      final current = picked.indexOf(target);
      if (current == -1 || current == slot) continue;
      picked.removeAt(current);
      picked.insert(slot.clamp(0, picked.length), target);
    }
  }

  /// desiredDuration을 BPM 비트 배수로 가장 가까운 값으로 스냅.
  /// 2, 4, 8비트 후보 중 desiredDuration에 가장 가까운 것 선택.
  Duration _snapToBeat(
    Duration desired,
    double bpm,
    Duration minDuration,
    Duration maxDuration,
  ) {
    final beatMs = 60000.0 / bpm;
    // 비트 배수 후보: 2, 4, 8비트
    final candidates = [2, 4, 8]
        .map((n) {
          final ms = (beatMs * n).round();
          return Duration(milliseconds: ms);
        })
        .where((d) => d >= minDuration && d <= maxDuration)
        .toList();

    if (candidates.isEmpty) return desired;

    // desired에 가장 가까운 후보 선택
    return candidates.reduce((a, b) {
      final da = (a.inMilliseconds - desired.inMilliseconds).abs();
      final db = (b.inMilliseconds - desired.inMilliseconds).abs();
      return da <= db ? a : b;
    });
  }

  Duration _snapToBeatGrid(
    Duration desired,
    Duration accumulated,
    BeatAnalysis beat,
    Duration minDuration,
    Duration maxDuration,
  ) {
    final beatMs = beat.beatDuration.inMilliseconds;
    if (beatMs <= 0) return desired;
    final offsetMs = beat.beatOffset.inMilliseconds;
    final currentMs = accumulated.inMilliseconds;
    final candidates = <Duration>[];

    for (final beats in const [2, 4, 8, 16]) {
      final base = Duration(milliseconds: beatMs * beats);
      if (base >= minDuration && base <= maxDuration) candidates.add(base);
    }

    final nextGrid = _nextGridMs(currentMs, offsetMs, beatMs);
    final gridDelta = nextGrid - currentMs;
    if (gridDelta > 0) {
      for (final beats in const [2, 4, 8, 16]) {
        final duration = Duration(milliseconds: gridDelta + beatMs * beats);
        if (duration >= minDuration && duration <= maxDuration) {
          candidates.add(duration);
        }
      }
    }

    if (candidates.isEmpty) return desired;
    return candidates.reduce((a, b) {
      final aStartDrift = _gridDriftMs(
        currentMs + a.inMilliseconds,
        offsetMs,
        beatMs,
      );
      final bStartDrift = _gridDriftMs(
        currentMs + b.inMilliseconds,
        offsetMs,
        beatMs,
      );
      if (aStartDrift != bStartDrift) {
        return aStartDrift <= bStartDrift ? a : b;
      }
      final da = (a.inMilliseconds - desired.inMilliseconds).abs();
      final db = (b.inMilliseconds - desired.inMilliseconds).abs();
      return da <= db ? a : b;
    });
  }

  int _nextGridMs(int currentMs, int offsetMs, int beatMs) {
    if (currentMs <= offsetMs) return offsetMs;
    final beats = ((currentMs - offsetMs) / beatMs).ceil();
    return offsetMs + beats * beatMs;
  }

  int _gridDriftMs(int ms, int offsetMs, int beatMs) {
    final delta = (ms - offsetMs).abs();
    final mod = delta % beatMs;
    return mod <= beatMs / 2 ? mod : beatMs - mod;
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
    final speechWeight = clip.speechHighlight?.score ?? 0.0;
    final shakePenalty = (clip.shakeScore ?? 0.0) * 0.35;

    // 둘 다 낮으면 minDuration에 가깝게 (지루하고 정적인 클립)
    final combined =
        (scoreWeight * 0.5 +
                motionWeight * 0.35 +
                speechWeight * 0.15 -
                shakePenalty)
            .clamp(0.0, 1.0);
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
    final speech = clip.speechHighlight;

    // Blend nearby visual/audio/speech signals. Distant signals keep visual
    // priority to avoid jumping away from the sampled scene highlight.
    final Duration center;
    final signals = <({Duration start, double weight})>[
      if (visual != null) (start: visual, weight: 0.50),
      if (audio != null) (start: audio, weight: 0.30),
      if (speech != null) (start: speech.start, weight: 0.20 * speech.score),
    ];
    if (signals.length > 1) {
      final anchor = visual ?? audio ?? speech!.start;
      final nearby = signals
          .where((s) => (s.start - anchor).inMilliseconds.abs() <= 5000)
          .toList();
      final source = nearby.isEmpty ? signals : nearby;
      final totalWeight = source.fold<double>(0.0, (sum, s) => sum + s.weight);
      final blended = source.fold<double>(
        0.0,
        (sum, s) => sum + s.start.inMilliseconds * s.weight,
      );
      center = Duration(milliseconds: (blended / totalWeight).round());
    } else {
      center = signals.isEmpty ? Duration.zero : signals.single.start;
    }

    final half = Duration(milliseconds: duration.inMilliseconds ~/ 2);
    var start = center - half;
    if (start < Duration.zero) start = Duration.zero;

    final latestStart = sourceDuration - duration;
    if (start > latestStart) return latestStart;
    return start;
  }
}
