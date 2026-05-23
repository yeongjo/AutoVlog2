import 'dart:io';

enum MediaType { photo, video }

class SubtitleSegment {
  final Duration start;
  final Duration end;
  final String text;
  final bool enabled;

  const SubtitleSegment({
    required this.start,
    required this.end,
    required this.text,
    this.enabled = true,
  });

  SubtitleSegment copyWith({Duration? start, Duration? end, String? text, bool? enabled}) {
    return SubtitleSegment(
      start: start ?? this.start,
      end: end ?? this.end,
      text: text ?? this.text,
      enabled: enabled ?? this.enabled,
    );
  }

  factory SubtitleSegment.fromJson(Map<String, dynamic> json) {
    return SubtitleSegment(
      start: Duration(milliseconds: (json['start_ms'] as num?)?.toInt() ?? 0),
      end: Duration(milliseconds: (json['end_ms'] as num?)?.toInt() ?? 0),
      text: json['text'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
    'start_ms': start.inMilliseconds,
    'end_ms': end.inMilliseconds,
    'text': text,
    'enabled': enabled,
  };
}

class SpeechHighlight {
  final Duration start;
  final double score;

  const SpeechHighlight({required this.start, required this.score});

  factory SpeechHighlight.fromJson(Map<String, dynamic> json) {
    return SpeechHighlight(
      start: Duration(milliseconds: (json['start_ms'] as num?)?.toInt() ?? 0),
      score: ((json['score'] as num?)?.toDouble() ?? 0.0).clamp(0.0, 1.0),
    );
  }

  Map<String, dynamic> toJson() => {
    'start_ms': start.inMilliseconds,
    'score': score,
  };
}

enum TimeOfDay { morning, afternoon, evening, night, unknown }

class MediaItem {
  final String path;
  final MediaType type;
  final DateTime? takenAt;
  final Duration? duration; // video only
  final bool selected;
  final String? filterReason;
  final double? qualityScore; // 0.0~1.0, null = 미분석
  final bool pinned; // true = AI 점수 무시하고 강제 포함

  const MediaItem({
    required this.path,
    required this.type,
    this.takenAt,
    this.duration,
    this.selected = true,
    this.filterReason,
    this.qualityScore,
    this.pinned = false,
  });

  File get file => File(path);
  String get name => path.split(Platform.pathSeparator).last;

  factory MediaItem.fromJson(Map<String, dynamic> json) => MediaItem(
    path: json['path'] as String,
    type: MediaType.values.firstWhere((e) => e.name == json['type']),
    takenAt: json['takenAt'] != null ? DateTime.fromMillisecondsSinceEpoch(json['takenAt'] as int) : null,
    duration: json['duration'] != null ? Duration(milliseconds: json['duration'] as int) : null,
    selected: json['selected'] as bool? ?? true,
    filterReason: json['filterReason'] as String?,
    qualityScore: json['qualityScore'] != null ? (json['qualityScore'] as num).toDouble() : null,
    pinned: json['pinned'] as bool? ?? false,
  );

  Map<String, dynamic> toJson() => {
    'path': path,
    'type': type.name,
    if (takenAt != null) 'takenAt': takenAt!.millisecondsSinceEpoch,
    if (duration != null) 'duration': duration!.inMilliseconds,
    'selected': selected,
    if (filterReason != null) 'filterReason': filterReason,
    if (qualityScore != null) 'qualityScore': qualityScore,
    'pinned': pinned,
  };

  MediaItem copyWith({
    String? path,
    MediaType? type,
    DateTime? takenAt,
    Duration? duration,
    bool? selected,
    String? filterReason,
    bool clearFilterReason = false,
    double? qualityScore,
    bool? pinned,
  }) {
    return MediaItem(
      path: path ?? this.path,
      type: type ?? this.type,
      takenAt: takenAt ?? this.takenAt,
      duration: duration ?? this.duration,
      selected: selected ?? this.selected,
      filterReason: clearFilterReason
          ? null
          : filterReason ?? this.filterReason,
      qualityScore: qualityScore ?? this.qualityScore,
      pinned: pinned ?? this.pinned,
    );
  }
}

class ClipAnalysis {
  final MediaItem item;
  final int score;
  final List<String> keywords;
  final String scene;
  final TimeOfDay timeOfDay;
  final bool hasPeople;
  final bool isBlurry;
  final bool isDark;
  final int photoQuality; // 0~10, 사진 전용 photographer 기준 점수
  final Duration? highlightStart;
  final Duration? audioHighlightStart;
  final List<String> sampleScenes;
  String? thumbnailPath;
  final List<SubtitleSegment> subtitles;
  final SpeechHighlight? speechHighlight;
  // 0.0 = 완전 정지, 1.0 = 변화 많음. null = 미분석
  final double? motionScore;
  // 0.0 = 안정적, 1.0 = 심한 흔들림. null = 미분석
  final double? shakeScore;

  ClipAnalysis({
    required this.item,
    required this.score,
    required this.keywords,
    required this.scene,
    required this.timeOfDay,
    required this.hasPeople,
    required this.isBlurry,
    required this.isDark,
    this.photoQuality = 0,
    this.highlightStart,
    this.audioHighlightStart,
    this.sampleScenes = const [],
    this.thumbnailPath,
    this.subtitles = const [],
    this.speechHighlight,
    this.motionScore,
    this.shakeScore,
  });

  bool get isUsable {
    final tooShaky = item.type == MediaType.video && (shakeScore ?? 0) >= 0.78;
    return score >= 4 && !isBlurry && !isDark && !tooShaky;
  }

  factory ClipAnalysis.fromJson(Map<String, dynamic> json, MediaItem item) {
    return ClipAnalysis(
      item: item,
      score: (json['score'] as num?)?.toInt() ?? 5,
      keywords: List<String>.from(json['keywords'] ?? []),
      scene: json['scene'] as String? ?? '',
      timeOfDay: _parseTimeOfDay(json['time_of_day'] as String?),
      hasPeople: json['has_people'] as bool? ?? false,
      isBlurry: json['is_blurry'] as bool? ?? false,
      isDark: json['is_dark'] as bool? ?? false,
      photoQuality: (json['photo_quality'] as num?)?.toInt() ?? 0,
      highlightStart: _durationFromMs(json['highlight_start_ms']),
      audioHighlightStart: _durationFromMs(json['audio_highlight_start_ms']),
      sampleScenes: List<String>.from(json['sample_scenes'] ?? []),
      thumbnailPath: json['thumbnail_path'] as String?,
      subtitles: (json['subtitles'] as List<dynamic>? ?? [])
          .whereType<Map<String, dynamic>>()
          .map(SubtitleSegment.fromJson)
          .toList(),
      speechHighlight: json['speech_highlight'] is Map<String, dynamic>
          ? SpeechHighlight.fromJson(
              json['speech_highlight'] as Map<String, dynamic>,
            )
          : null,
      motionScore: (json['motion_score'] as num?)?.toDouble(),
      shakeScore: (json['shake_score'] as num?)?.toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
    'score': score,
    'keywords': keywords,
    'scene': scene,
    'time_of_day': timeOfDay.name,
    'has_people': hasPeople,
    'is_blurry': isBlurry,
    'is_dark': isDark,
    'photo_quality': photoQuality,
    'highlight_start_ms': highlightStart?.inMilliseconds,
    'audio_highlight_start_ms': audioHighlightStart?.inMilliseconds,
    'sample_scenes': sampleScenes,
    'thumbnail_path': thumbnailPath,
    'subtitles': subtitles.map((s) => s.toJson()).toList(),
    'speech_highlight': speechHighlight?.toJson(),
    'motion_score': motionScore,
    'shake_score': shakeScore,
  };

  ClipAnalysis copyWith({
    MediaItem? item,
    int? score,
    List<String>? keywords,
    String? scene,
    TimeOfDay? timeOfDay,
    bool? hasPeople,
    bool? isBlurry,
    bool? isDark,
    int? photoQuality,
    Duration? highlightStart,
    Duration? audioHighlightStart,
    List<String>? sampleScenes,
    String? thumbnailPath,
    List<SubtitleSegment>? subtitles,
    SpeechHighlight? speechHighlight,
    double? motionScore,
    double? shakeScore,
  }) {
    return ClipAnalysis(
      item: item ?? this.item,
      score: score ?? this.score,
      keywords: keywords ?? this.keywords,
      scene: scene ?? this.scene,
      timeOfDay: timeOfDay ?? this.timeOfDay,
      hasPeople: hasPeople ?? this.hasPeople,
      isBlurry: isBlurry ?? this.isBlurry,
      isDark: isDark ?? this.isDark,
      photoQuality: photoQuality ?? this.photoQuality,
      highlightStart: highlightStart ?? this.highlightStart,
      audioHighlightStart: audioHighlightStart ?? this.audioHighlightStart,
      sampleScenes: sampleScenes ?? this.sampleScenes,
      thumbnailPath: thumbnailPath ?? this.thumbnailPath,
      subtitles: subtitles ?? this.subtitles,
      speechHighlight: speechHighlight ?? this.speechHighlight,
      motionScore: motionScore ?? this.motionScore,
      shakeScore: shakeScore ?? this.shakeScore,
    );
  }

  static TimeOfDay _parseTimeOfDay(String? value) {
    switch (value) {
      case 'morning':
        return TimeOfDay.morning;
      case 'afternoon':
        return TimeOfDay.afternoon;
      case 'evening':
        return TimeOfDay.evening;
      case 'night':
        return TimeOfDay.night;
      default:
        return TimeOfDay.unknown;
    }
  }

  static Duration? _durationFromMs(dynamic value) {
    final ms = (value as num?)?.toInt();
    return ms == null ? null : Duration(milliseconds: ms);
  }
}

class StoryChapter {
  final String label;
  final String description;
  final List<int> clipIndices;
  final List<String> clipPaths;

  const StoryChapter({
    required this.label,
    required this.description,
    required this.clipIndices,
    this.clipPaths = const [],
  });

  factory StoryChapter.fromJson(Map<String, dynamic> json) {
    return StoryChapter(
      label: json['label'] as String? ?? '',
      description: json['description'] as String? ?? '',
      clipIndices: List<int>.from(json['clip_indices'] ?? []),
      clipPaths: List<String>.from(json['clip_paths'] ?? []),
    );
  }

  StoryChapter copyWith({
    String? label,
    String? description,
    List<int>? clipIndices,
    List<String>? clipPaths,
  }) {
    return StoryChapter(
      label: label ?? this.label,
      description: description ?? this.description,
      clipIndices: clipIndices ?? this.clipIndices,
      clipPaths: clipPaths ?? this.clipPaths,
    );
  }
}

class StoryPlan {
  final String title;
  final List<StoryChapter> chapters;
  final String mood;

  const StoryPlan({
    required this.title,
    required this.chapters,
    required this.mood,
  });

  factory StoryPlan.fromJson(Map<String, dynamic> json) {
    return StoryPlan(
      title: json['title'] as String? ?? '오늘의 하루',
      chapters:
          (json['chapters'] as List<dynamic>?)
              ?.map((c) => StoryChapter.fromJson(c as Map<String, dynamic>))
              .toList() ??
          [],
      mood: json['mood'] as String? ?? 'calm',
    );
  }

  StoryPlan withResolvedClipPaths(List<ClipAnalysis> orderedClips) {
    return StoryPlan(
      title: title,
      chapters: chapters.map((chapter) {
        final paths = <String>[
          ...chapter.clipPaths.where((path) => path.isNotEmpty),
          for (final idx in chapter.clipIndices)
            if (idx >= 0 && idx < orderedClips.length)
              orderedClips[idx].item.path,
        ];
        return chapter.copyWith(clipPaths: paths.toSet().toList());
      }).toList(),
      mood: mood,
    );
  }
}

class EditPlan {
  final List<EditClip> clips;
  final StoryPlan story;
  final Duration targetDuration;

  const EditPlan({
    required this.clips,
    required this.story,
    required this.targetDuration,
  });

  List<ClipAnalysis> get selectedClips => clips.map((c) => c.analysis).toList();
}

class EditClip {
  final ClipAnalysis analysis;
  final Duration start;
  final Duration duration;
  final List<String> selectionReasons;

  const EditClip({
    required this.analysis,
    required this.start,
    required this.duration,
    this.selectionReasons = const [],
  });

  EditClip copyWith({
    Duration? start,
    Duration? duration,
    List<String>? selectionReasons,
  }) {
    return EditClip(
      analysis: analysis,
      start: start ?? this.start,
      duration: duration ?? this.duration,
      selectionReasons: selectionReasons ?? this.selectionReasons,
    );
  }
}

class EditPlanEditor {
  List<EditClip> clips;
  final StoryPlan story;
  final Duration targetDuration;

  late final Map<String, String> _chapterLabels;

  EditPlanEditor({
    required List<EditClip> clips,
    required this.story,
    required this.targetDuration,
  }) : clips = List.of(clips) {
    final map = <String, String>{};
    for (final chapter in story.chapters) {
      if (chapter.clipPaths.isNotEmpty) {
        for (final path in chapter.clipPaths) {
          map[path] = chapter.label;
        }
      } else {
        for (final idx in chapter.clipIndices) {
          if (idx >= 0 && idx < this.clips.length) {
            map[this.clips[idx].analysis.item.path] = chapter.label;
          }
        }
      }
    }
    _chapterLabels = map;
  }

  String? chapterLabel(EditClip clip) =>
      _chapterLabels[clip.analysis.item.path];

  factory EditPlanEditor.from(EditPlan plan) => EditPlanEditor(
    clips: plan.clips,
    story: plan.story,
    targetDuration: plan.targetDuration,
  );

  void reorder(int oldIndex, int newIndex) {
    if (newIndex > oldIndex) newIndex--;
    final clip = clips.removeAt(oldIndex);
    clips.insert(newIndex, clip);
  }

  void remove(int index) => clips.removeAt(index);

  void trimClip(int index, Duration start, Duration duration) {
    clips[index] = clips[index].copyWith(start: start, duration: duration);
  }

  void updateSubtitle(int clipIndex, int subtitleIndex, SubtitleSegment updated) {
    final clip = clips[clipIndex];
    final subs = List<SubtitleSegment>.of(clip.analysis.subtitles);
    subs[subtitleIndex] = updated;
    clips[clipIndex] = EditClip(
      analysis: clip.analysis.copyWith(subtitles: subs),
      start: clip.start,
      duration: clip.duration,
      selectionReasons: clip.selectionReasons,
    );
  }

  EditPlan toEditPlan() => EditPlan(
    clips: List.unmodifiable(clips),
    story: story,
    targetDuration: targetDuration,
  );
}
