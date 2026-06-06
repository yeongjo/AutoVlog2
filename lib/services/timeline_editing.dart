import '../models/timeline_project.dart';

class TimelineEditing {
  static const minClipDuration = Duration(milliseconds: 100);

  static TimelineProject splitSelectedAtPlayhead(TimelineProject project) {
    if (project.selectedClipIds.length != 1) return project;
    return splitClipAt(
      project,
      clipId: project.selectedClipIds.single,
      time: project.playhead,
    );
  }

  static TimelineProject splitClipAt(
    TimelineProject project, {
    required String clipId,
    required Duration time,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final layer = project.layers[location.layerIndex];
    final clip = layer.clips[location.clipIndex];
    if (!_canSplit(clip, time)) return project;

    final splitOffset = time - clip.timelineStart;
    final left = clip.copyWith(timelineDuration: splitOffset);
    final right = clip.copyWith(
      id: _nextSplitId(layer.clips, clip.id),
      timelineStart: time,
      timelineDuration: clip.timelineEnd - time,
      sourceStart: clip.sourceStart + splitOffset,
      sourceDuration: clip.sourceDuration - splitOffset,
    );

    final clips = [...layer.clips];
    clips
      ..removeAt(location.clipIndex)
      ..insertAll(location.clipIndex, [left, right]);

    final layers = [...project.layers];
    layers[location.layerIndex] = layer.copyWith(clips: clips);

    return project.copyWith(layers: layers, selectedClipIds: {right.id});
  }

  static TimelineProject rippleTrimStartSelectedAtPlayhead(
    TimelineProject project,
  ) {
    if (project.selectedClipIds.length != 1) return project;
    return rippleTrimStartAt(
      project,
      clipId: project.selectedClipIds.single,
      time: project.playhead,
    );
  }

  static TimelineProject rippleTrimStartAt(
    TimelineProject project, {
    required String clipId,
    required Duration time,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final layer = project.layers[location.layerIndex];
    final clip = layer.clips[location.clipIndex];
    final removedDuration = time - clip.timelineStart;
    final remainingDuration = clip.timelineEnd - time;
    if (removedDuration <= Duration.zero ||
        remainingDuration < minClipDuration) {
      return project;
    }

    final clips = _rippleFollowingClips(
      layer.clips,
      pivotIndex: location.clipIndex,
      delta: -removedDuration,
      replacePivotWith: clip.copyWith(
        timelineDuration: remainingDuration,
        sourceStart: clip.sourceStart + removedDuration,
        sourceDuration: clip.sourceDuration - removedDuration,
      ),
    );

    final layers = [...project.layers];
    layers[location.layerIndex] = layer.copyWith(clips: clips);
    return project.copyWith(layers: layers, selectedClipIds: {clip.id});
  }

  static TimelineProject rippleTrimEndSelectedAtPlayhead(
    TimelineProject project,
  ) {
    if (project.selectedClipIds.length != 1) return project;
    return rippleTrimEndAt(
      project,
      clipId: project.selectedClipIds.single,
      time: project.playhead,
    );
  }

  static TimelineProject rippleTrimEndAt(
    TimelineProject project, {
    required String clipId,
    required Duration time,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final layer = project.layers[location.layerIndex];
    final clip = layer.clips[location.clipIndex];
    final remainingDuration = time - clip.timelineStart;
    final removedDuration = clip.timelineEnd - time;
    if (remainingDuration < minClipDuration ||
        removedDuration <= Duration.zero) {
      return project;
    }

    final clips = _rippleFollowingClips(
      layer.clips,
      pivotIndex: location.clipIndex,
      delta: -removedDuration,
      replacePivotWith: clip.copyWith(
        timelineDuration: remainingDuration,
        sourceDuration: clip.sourceDuration - removedDuration,
      ),
    );

    final layers = [...project.layers];
    layers[location.layerIndex] = layer.copyWith(clips: clips);
    return project.copyWith(layers: layers, selectedClipIds: {clip.id});
  }

  static TimelineProject rippleDeleteSelected(TimelineProject project) {
    if (project.selectedClipIds.length != 1) return project;
    return rippleDeleteClip(project, clipId: project.selectedClipIds.single);
  }

  static TimelineProject rippleDeleteClip(
    TimelineProject project, {
    required String clipId,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final layer = project.layers[location.layerIndex];
    final clip = layer.clips[location.clipIndex];
    final clips = [
      for (var i = 0; i < layer.clips.length; i++)
        if (i > location.clipIndex)
          layer.clips[i].copyWith(
            timelineStart: layer.clips[i].timelineStart - clip.timelineDuration,
          )
        else if (i < location.clipIndex)
          layer.clips[i],
    ];

    final layers = [...project.layers];
    layers[location.layerIndex] = layer.copyWith(clips: clips);
    return project.copyWith(
      layers: layers,
      selectedClipIds: _selectionAfterRippleDelete(clips, location.clipIndex),
    );
  }

  static TimelineProject liftDeleteSelected(TimelineProject project) {
    if (project.selectedClipIds.length != 1) return project;
    return liftDeleteClip(project, clipId: project.selectedClipIds.single);
  }

  static TimelineProject liftDeleteClip(
    TimelineProject project, {
    required String clipId,
  }) {
    final location = _findClip(project, clipId);
    if (location == null) return project;

    final layer = project.layers[location.layerIndex];
    final clips = [
      for (var i = 0; i < layer.clips.length; i++)
        if (i != location.clipIndex) layer.clips[i],
    ];

    final layers = [...project.layers];
    layers[location.layerIndex] = layer.copyWith(clips: clips);
    return project.copyWith(layers: layers, selectedClipIds: {});
  }

  static bool _canSplit(TimelineClip clip, Duration time) {
    final leftDuration = time - clip.timelineStart;
    final rightDuration = clip.timelineEnd - time;
    return leftDuration >= minClipDuration && rightDuration >= minClipDuration;
  }

  static _ClipLocation? _findClip(TimelineProject project, String clipId) {
    for (var layerIndex = 0; layerIndex < project.layers.length; layerIndex++) {
      final layer = project.layers[layerIndex];
      for (var clipIndex = 0; clipIndex < layer.clips.length; clipIndex++) {
        if (layer.clips[clipIndex].id == clipId) {
          return _ClipLocation(layerIndex, clipIndex);
        }
      }
    }
    return null;
  }

  static List<TimelineClip> _rippleFollowingClips(
    List<TimelineClip> clips, {
    required int pivotIndex,
    required Duration delta,
    required TimelineClip replacePivotWith,
  }) {
    return [
      for (var i = 0; i < clips.length; i++)
        if (i == pivotIndex)
          replacePivotWith
        else if (i > pivotIndex)
          clips[i].copyWith(timelineStart: clips[i].timelineStart + delta)
        else
          clips[i],
    ];
  }

  static String _nextSplitId(List<TimelineClip> clips, String clipId) {
    var index = 1;
    var candidate = '${clipId}_split_$index';
    final ids = clips.map((clip) => clip.id).toSet();
    while (ids.contains(candidate)) {
      index++;
      candidate = '${clipId}_split_$index';
    }
    return candidate;
  }

  static Set<String> _selectionAfterRippleDelete(
    List<TimelineClip> clips,
    int deletedIndex,
  ) {
    if (clips.isEmpty) return {};
    if (deletedIndex < clips.length) return {clips[deletedIndex].id};
    return {clips.last.id};
  }
}

class _ClipLocation {
  final int layerIndex;
  final int clipIndex;

  const _ClipLocation(this.layerIndex, this.clipIndex);
}
