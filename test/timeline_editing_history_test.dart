import 'package:autovlog/models/timeline_project.dart';
import 'package:autovlog/services/timeline_editing.dart';
import 'package:autovlog/services/timeline_editing_history.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('records an edit command and restores project with undo and redo', () {
    final project = _project(
      playhead: const Duration(seconds: 2),
      selectedClipIds: {'a'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 4),
        ),
      ],
    );
    final history = TimelineEditingHistory(project: project);

    final edited = history.apply(
      TimelineEditCommandType.split,
      TimelineEditing.splitSelectedAtPlayhead,
    );

    expect(edited.project.layers.single.clips, hasLength(2));
    expect(edited.undoStack.single.type, TimelineEditCommandType.split);
    expect(edited.redoStack, isEmpty);

    final undone = edited.undo();
    expect(identical(undone.project, project), isTrue);
    expect(undone.undoStack, isEmpty);
    expect(undone.redoStack.single.type, TimelineEditCommandType.split);

    final redone = undone.redo();
    expect(redone.project.layers.single.clips, hasLength(2));
    expect(redone.undoStack.single.type, TimelineEditCommandType.split);
    expect(redone.redoStack, isEmpty);
  });

  test('does not record commands that make no project change', () {
    final project = _project(
      playhead: const Duration(milliseconds: 50),
      selectedClipIds: {'a'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 4),
        ),
      ],
    );
    final history = TimelineEditingHistory(project: project);

    final unchanged = history.apply(
      TimelineEditCommandType.split,
      TimelineEditing.splitSelectedAtPlayhead,
    );

    expect(identical(unchanged, history), isTrue);
  });

  test('clears redo stack when a new command is applied after undo', () {
    final project = _project(
      playhead: const Duration(seconds: 2),
      selectedClipIds: {'a'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 4),
        ),
      ],
    );
    final split = TimelineEditingHistory(project: project).apply(
      TimelineEditCommandType.split,
      TimelineEditing.splitSelectedAtPlayhead,
    );
    final undone = split.undo();

    final deleted = undone.apply(
      TimelineEditCommandType.rippleDelete,
      TimelineEditing.rippleDeleteSelected,
    );

    expect(deleted.project.layers.single.clips, isEmpty);
    expect(deleted.undoStack.single.type, TimelineEditCommandType.rippleDelete);
    expect(deleted.redoStack, isEmpty);
  });

  test('undo and redo do nothing when their stacks are empty', () {
    final history = TimelineEditingHistory(project: _project(clips: const []));

    expect(identical(history.undo(), history), isTrue);
    expect(identical(history.redo(), history), isTrue);
  });
}

TimelineProject _project({
  Duration playhead = Duration.zero,
  Set<String> selectedClipIds = const {},
  required List<TimelineClip> clips,
}) {
  return TimelineProject(
    id: 'p',
    name: 'Project',
    playhead: playhead,
    selectedClipIds: selectedClipIds,
    layers: [
      TimelineLayer(
        id: 'video',
        type: TimelineLayerType.video,
        name: '영상',
        clips: clips,
      ),
    ],
  );
}

TimelineClip _clip({
  required String id,
  required Duration start,
  required Duration duration,
}) {
  return TimelineClip(
    id: id,
    sourceId: id,
    layerId: 'video',
    kind: TimelineClipKind.video,
    timelineStart: start,
    timelineDuration: duration,
    sourceStart: Duration.zero,
    sourceDuration: duration,
  );
}
