import '../models/timeline_project.dart';

class TimelineSelection {
  const TimelineSelection._();

  static TimelineProject clear(TimelineProject project) {
    if (project.selectedClipIds.isEmpty) return project;
    return project.copyWith(selectedClipIds: {});
  }

  static TimelineProject selectSingle(
    TimelineProject project, {
    required String clipId,
  }) {
    if (!_containsClip(project, clipId)) return project;
    return project.copyWith(selectedClipIds: {clipId});
  }

  static TimelineProject toggle(
    TimelineProject project, {
    required String clipId,
  }) {
    if (!_containsClip(project, clipId)) return project;

    final selected = Set<String>.from(project.selectedClipIds);
    if (!selected.add(clipId)) {
      selected.remove(clipId);
    }
    return project.copyWith(selectedClipIds: selected);
  }

  static TimelineProject selectRange(
    TimelineProject project, {
    required String anchorClipId,
    required String targetClipId,
  }) {
    final anchor = _findClip(project, anchorClipId);
    final target = _findClip(project, targetClipId);
    if (anchor == null || target == null) return project;
    if (anchor.layerIndex != target.layerIndex) return project;

    final clips = project.layers[anchor.layerIndex].clips;
    return project.copyWith(
      selectedClipIds: _clipIdsBetween(
        clips,
        anchor.clipIndex,
        target.clipIndex,
      ),
    );
  }

  static TimelineProject selectToStart(
    TimelineProject project, {
    required String clipId,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final clips = project.layers[location.layerIndex].clips;
    return project.copyWith(
      selectedClipIds: _clipIdsBetween(clips, 0, location.clipIndex),
    );
  }

  static TimelineProject selectToEnd(
    TimelineProject project, {
    required String clipId,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final clips = project.layers[location.layerIndex].clips;
    return project.copyWith(
      selectedClipIds: _clipIdsBetween(
        clips,
        location.clipIndex,
        clips.length - 1,
      ),
    );
  }

  static TimelineProject selectOverlappingRange(
    TimelineProject project, {
    required Duration start,
    required Duration end,
    Set<String>? layerIds,
    bool add = false,
  }) {
    final rangeStart = start <= end ? start : end;
    final rangeEnd = start <= end ? end : start;
    final selected = add
        ? Set<String>.from(project.selectedClipIds)
        : <String>{};

    for (final layer in project.layers) {
      if (layerIds != null && !layerIds.contains(layer.id)) continue;
      for (final clip in layer.clips) {
        if (_overlapsRange(clip, rangeStart, rangeEnd)) {
          selected.add(clip.id);
        }
      }
    }

    return project.copyWith(selectedClipIds: selected);
  }

  static TimelineProject moveSelectedBy(
    TimelineProject project, {
    required Duration delta,
  }) {
    if (project.selectedClipIds.isEmpty || delta == Duration.zero) {
      return project;
    }

    final selectedIds = project.selectedClipIds;
    final selectedClips = _selectedClips(project, selectedIds);
    if (selectedClips.isEmpty) return project;

    final adjustedDelta = _clampDeltaToTimelineStart(selectedClips, delta);
    if (adjustedDelta == Duration.zero) return project;

    final layers = project.layers.map((layer) {
      var changed = false;
      final clips = layer.clips.map((clip) {
        if (!selectedIds.contains(clip.id)) return clip;
        changed = true;
        return clip.copyWith(timelineStart: clip.timelineStart + adjustedDelta);
      }).toList();

      if (!changed) return layer;
      return layer.copyWith(clips: clips);
    }).toList();

    return project.copyWith(layers: layers);
  }

  static bool _containsClip(TimelineProject project, String clipId) {
    return _findClip(project, clipId) != null;
  }

  static List<TimelineClip> _selectedClips(
    TimelineProject project,
    Set<String> selectedIds,
  ) {
    final clips = <TimelineClip>[];
    for (final layer in project.layers) {
      for (final clip in layer.clips) {
        if (selectedIds.contains(clip.id)) clips.add(clip);
      }
    }
    return clips;
  }

  static Duration _clampDeltaToTimelineStart(
    List<TimelineClip> clips,
    Duration delta,
  ) {
    if (delta >= Duration.zero) return delta;

    final earliestStart = clips
        .map((clip) => clip.timelineStart)
        .reduce((a, b) => a <= b ? a : b);
    final maxNegativeDelta = -earliestStart;
    return delta < maxNegativeDelta ? maxNegativeDelta : delta;
  }

  static _ClipLocation? _findClip(TimelineProject project, String clipId) {
    for (var layerIndex = 0; layerIndex < project.layers.length; layerIndex++) {
      final clips = project.layers[layerIndex].clips;
      for (var clipIndex = 0; clipIndex < clips.length; clipIndex++) {
        if (clips[clipIndex].id == clipId) {
          return _ClipLocation(layerIndex, clipIndex);
        }
      }
    }
    return null;
  }

  static Set<String> _clipIdsBetween(
    List<TimelineClip> clips,
    int startIndex,
    int endIndex,
  ) {
    final start = startIndex <= endIndex ? startIndex : endIndex;
    final end = startIndex <= endIndex ? endIndex : startIndex;
    return clips.sublist(start, end + 1).map((clip) => clip.id).toSet();
  }

  static bool _overlapsRange(
    TimelineClip clip,
    Duration rangeStart,
    Duration rangeEnd,
  ) {
    if (rangeStart == rangeEnd) {
      return clip.timelineStart <= rangeStart && clip.timelineEnd >= rangeStart;
    }
    return clip.timelineStart < rangeEnd && clip.timelineEnd > rangeStart;
  }
}

class _ClipLocation {
  final int layerIndex;
  final int clipIndex;

  const _ClipLocation(this.layerIndex, this.clipIndex);
}
