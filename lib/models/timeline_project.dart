import 'clip_analysis.dart';

enum TimelineLayerType { video, music, subtitle }

enum TimelineClipKind { video, photo, audio, subtitle }

class TimelineProject {
  final String id;
  final String name;
  final List<TimelineLayer> layers;
  final Duration playhead;
  final Set<String> selectedClipIds;
  final double zoom;
  final Duration scrollOffset;

  const TimelineProject({
    required this.id,
    required this.name,
    required this.layers,
    this.playhead = Duration.zero,
    this.selectedClipIds = const {},
    this.zoom = 1.0,
    this.scrollOffset = Duration.zero,
  });

  Duration get exportDuration {
    var end = Duration.zero;
    for (final layer in layers) {
      if (!layer.contributesToExportDuration) continue;
      for (final clip in layer.clips) {
        if (!clip.enabled) continue;
        final clipEnd = clip.timelineEnd;
        if (clipEnd > end) end = clipEnd;
      }
    }
    return end;
  }

  TimelineProject copyWith({
    String? id,
    String? name,
    List<TimelineLayer>? layers,
    Duration? playhead,
    Set<String>? selectedClipIds,
    double? zoom,
    Duration? scrollOffset,
  }) {
    return TimelineProject(
      id: id ?? this.id,
      name: name ?? this.name,
      layers: layers ?? this.layers,
      playhead: playhead ?? this.playhead,
      selectedClipIds: selectedClipIds ?? this.selectedClipIds,
      zoom: zoom ?? this.zoom,
      scrollOffset: scrollOffset ?? this.scrollOffset,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'name': name,
      'layers': layers.map((layer) => layer.toJson()).toList(),
      'playheadMs': playhead.inMilliseconds,
      'selectedClipIds': selectedClipIds.toList(),
      'zoom': zoom,
      'scrollOffsetMs': scrollOffset.inMilliseconds,
    };
  }

  factory TimelineProject.fromJson(Map<String, Object?> json) {
    return TimelineProject(
      id: json['id'] as String? ?? 'draft',
      name: json['name'] as String? ?? 'Final edit',
      layers: (json['layers'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (layer) => TimelineLayer.fromJson(Map<String, Object?>.from(layer)),
          )
          .toList(),
      playhead: Duration(milliseconds: json['playheadMs'] as int? ?? 0),
      selectedClipIds: (json['selectedClipIds'] as List<dynamic>? ?? const [])
          .whereType<String>()
          .toSet(),
      zoom: (json['zoom'] as num?)?.toDouble() ?? 1.0,
      scrollOffset: Duration(milliseconds: json['scrollOffsetMs'] as int? ?? 0),
    );
  }

  factory TimelineProject.fromEditPlan(
    EditPlan plan, {
    String id = 'draft',
    String name = 'Final edit',
    String? bgmPath,
    Duration bgmStartOffset = Duration.zero,
    Duration? bgmEndOffset,
  }) {
    var cursor = Duration.zero;
    final videoClips = <TimelineClip>[];
    final subtitleClips = <TimelineClip>[];

    for (var i = 0; i < plan.clips.length; i++) {
      final editClip = plan.clips[i];
      final sourcePath = editClip.analysis.item.path;
      final timelineStart = cursor;
      final kind = editClip.analysis.item.type == MediaType.photo
          ? TimelineClipKind.photo
          : TimelineClipKind.video;

      videoClips.add(
        TimelineClip(
          id: 'video_$i',
          sourceId: sourcePath,
          layerId: 'video',
          kind: kind,
          timelineStart: timelineStart,
          timelineDuration: editClip.duration,
          sourceStart: editClip.start,
          sourceDuration: editClip.duration,
          name: editClip.analysis.item.name,
        ),
      );

      for (var j = 0; j < editClip.analysis.subtitles.length; j++) {
        final subtitle = editClip.analysis.subtitles[j];
        if (!subtitle.enabled) continue;
        final clipStart = editClip.start;
        final clipEnd = editClip.start + editClip.duration;
        if (subtitle.end <= clipStart || subtitle.start >= clipEnd) continue;

        final localStart = _maxDuration(subtitle.start, clipStart) - clipStart;
        final localEnd = _minDuration(subtitle.end, clipEnd) - clipStart;
        subtitleClips.add(
          TimelineClip(
            id: 'subtitle_${i}_$j',
            sourceId: sourcePath,
            layerId: 'subtitle',
            kind: TimelineClipKind.subtitle,
            timelineStart: timelineStart + localStart,
            timelineDuration: localEnd - localStart,
            sourceStart: subtitle.start,
            sourceDuration: subtitle.end - subtitle.start,
            text: subtitle.text,
            name: subtitle.text,
          ),
        );
      }

      cursor += editClip.duration;
    }

    final musicDuration = bgmEndOffset != null && bgmEndOffset > bgmStartOffset
        ? bgmEndOffset - bgmStartOffset
        : cursor;
    final musicClips = bgmPath == null
        ? const <TimelineClip>[]
        : [
            TimelineClip(
              id: 'music_0',
              sourceId: bgmPath,
              layerId: 'music',
              kind: TimelineClipKind.audio,
              timelineStart: Duration.zero,
              timelineDuration: musicDuration,
              sourceStart: bgmStartOffset,
              sourceDuration: musicDuration,
              name: bgmPath.split(RegExp(r'[\\/]')).last,
            ),
          ];

    return TimelineProject(
      id: id,
      name: name,
      layers: [
        TimelineLayer(
          id: 'subtitle',
          type: TimelineLayerType.subtitle,
          name: '자막',
          clips: subtitleClips,
        ),
        TimelineLayer(
          id: 'music',
          type: TimelineLayerType.music,
          name: '음악',
          clips: musicClips,
        ),
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: videoClips,
        ),
      ],
    );
  }
}

class TimelineLayer {
  final String id;
  final TimelineLayerType type;
  final String name;
  final bool locked;
  final bool visible;
  final bool muted;
  final List<TimelineClip> clips;

  const TimelineLayer({
    required this.id,
    required this.type,
    required this.name,
    this.locked = false,
    this.visible = true,
    this.muted = false,
    this.clips = const [],
  });

  bool get contributesToExportDuration {
    if (type == TimelineLayerType.video || type == TimelineLayerType.subtitle) {
      return visible;
    }
    if (type == TimelineLayerType.music) return !muted;
    return true;
  }

  TimelineLayer copyWith({
    String? id,
    TimelineLayerType? type,
    String? name,
    bool? locked,
    bool? visible,
    bool? muted,
    List<TimelineClip>? clips,
  }) {
    return TimelineLayer(
      id: id ?? this.id,
      type: type ?? this.type,
      name: name ?? this.name,
      locked: locked ?? this.locked,
      visible: visible ?? this.visible,
      muted: muted ?? this.muted,
      clips: clips ?? this.clips,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'type': type.name,
      'name': name,
      'locked': locked,
      'visible': visible,
      'muted': muted,
      'clips': clips.map((clip) => clip.toJson()).toList(),
    };
  }

  factory TimelineLayer.fromJson(Map<String, Object?> json) {
    return TimelineLayer(
      id: json['id'] as String? ?? '',
      type: TimelineLayerType.values.firstWhere(
        (type) => type.name == json['type'],
        orElse: () => TimelineLayerType.video,
      ),
      name: json['name'] as String? ?? '',
      locked: json['locked'] as bool? ?? false,
      visible: json['visible'] as bool? ?? true,
      muted: json['muted'] as bool? ?? false,
      clips: (json['clips'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map((clip) => TimelineClip.fromJson(Map<String, Object?>.from(clip)))
          .toList(),
    );
  }
}

class TimelineClip {
  final String id;
  final String sourceId;
  final String layerId;
  final TimelineClipKind kind;
  final Duration timelineStart;
  final Duration timelineDuration;
  final Duration sourceStart;
  final Duration sourceDuration;
  final double speed;
  final double volume;
  final bool enabled;
  final String? text;
  final Map<String, Object?> style;
  final String? name;

  const TimelineClip({
    required this.id,
    required this.sourceId,
    required this.layerId,
    required this.kind,
    required this.timelineStart,
    required this.timelineDuration,
    required this.sourceStart,
    required this.sourceDuration,
    this.speed = 1.0,
    this.volume = 1.0,
    this.enabled = true,
    this.text,
    this.style = const {},
    this.name,
  });

  Duration get timelineEnd => timelineStart + timelineDuration;

  TimelineClip copyWith({
    String? id,
    String? sourceId,
    String? layerId,
    TimelineClipKind? kind,
    Duration? timelineStart,
    Duration? timelineDuration,
    Duration? sourceStart,
    Duration? sourceDuration,
    double? speed,
    double? volume,
    bool? enabled,
    String? text,
    Map<String, Object?>? style,
    String? name,
  }) {
    return TimelineClip(
      id: id ?? this.id,
      sourceId: sourceId ?? this.sourceId,
      layerId: layerId ?? this.layerId,
      kind: kind ?? this.kind,
      timelineStart: timelineStart ?? this.timelineStart,
      timelineDuration: timelineDuration ?? this.timelineDuration,
      sourceStart: sourceStart ?? this.sourceStart,
      sourceDuration: sourceDuration ?? this.sourceDuration,
      speed: speed ?? this.speed,
      volume: volume ?? this.volume,
      enabled: enabled ?? this.enabled,
      text: text ?? this.text,
      style: style ?? this.style,
      name: name ?? this.name,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'id': id,
      'sourceId': sourceId,
      'layerId': layerId,
      'kind': kind.name,
      'timelineStartMs': timelineStart.inMilliseconds,
      'timelineDurationMs': timelineDuration.inMilliseconds,
      'sourceStartMs': sourceStart.inMilliseconds,
      'sourceDurationMs': sourceDuration.inMilliseconds,
      'speed': speed,
      'volume': volume,
      'enabled': enabled,
      'text': text,
      'style': style,
      'name': name,
    };
  }

  factory TimelineClip.fromJson(Map<String, Object?> json) {
    return TimelineClip(
      id: json['id'] as String? ?? '',
      sourceId: json['sourceId'] as String? ?? '',
      layerId: json['layerId'] as String? ?? '',
      kind: TimelineClipKind.values.firstWhere(
        (kind) => kind.name == json['kind'],
        orElse: () => TimelineClipKind.video,
      ),
      timelineStart: Duration(
        milliseconds: json['timelineStartMs'] as int? ?? 0,
      ),
      timelineDuration: Duration(
        milliseconds: json['timelineDurationMs'] as int? ?? 0,
      ),
      sourceStart: Duration(milliseconds: json['sourceStartMs'] as int? ?? 0),
      sourceDuration: Duration(
        milliseconds: json['sourceDurationMs'] as int? ?? 0,
      ),
      speed: (json['speed'] as num?)?.toDouble() ?? 1.0,
      volume: (json['volume'] as num?)?.toDouble() ?? 1.0,
      enabled: json['enabled'] as bool? ?? true,
      text: json['text'] as String?,
      style: Map<String, Object?>.from(
        json['style'] as Map<dynamic, dynamic>? ?? const {},
      ),
      name: json['name'] as String?,
    );
  }
}

Duration _maxDuration(Duration a, Duration b) => a > b ? a : b;

Duration _minDuration(Duration a, Duration b) => a < b ? a : b;
