import 'package:flutter_test/flutter_test.dart';
import 'package:autovlog/models/timeline_project.dart';
import 'package:autovlog/services/timeline_selection.dart';

void main() {
  group('TimelineSelection', () {
    test('single selection selects only the target clip', () {
      final project = _project(selectedClipIds: {'a', 'b'});

      final result = TimelineSelection.selectSingle(project, clipId: 'c');

      expect(result.selectedClipIds, {'c'});
    });

    test('single selection ignores a missing clip', () {
      final project = _project(selectedClipIds: {'a'});

      final result = TimelineSelection.selectSingle(project, clipId: 'missing');

      expect(identical(result, project), isTrue);
    });

    test('clear removes all selected clips', () {
      final project = _project(selectedClipIds: {'a', 'b'});

      final result = TimelineSelection.clear(project);

      expect(result.selectedClipIds, isEmpty);
    });

    test('toggle adds and removes clips from the selection', () {
      final project = _project(selectedClipIds: {'a'});

      final added = TimelineSelection.toggle(project, clipId: 'b');
      final removed = TimelineSelection.toggle(added, clipId: 'a');

      expect(added.selectedClipIds, {'a', 'b'});
      expect(removed.selectedClipIds, {'b'});
    });

    test('range selection selects same-layer clips inclusively', () {
      final project = _project();

      final result = TimelineSelection.selectRange(
        project,
        anchorClipId: 'a',
        targetClipId: 'c',
      );

      expect(result.selectedClipIds, {'a', 'b', 'c'});
    });

    test('range selection works when target is before anchor', () {
      final project = _project();

      final result = TimelineSelection.selectRange(
        project,
        anchorClipId: 'c',
        targetClipId: 'a',
      );

      expect(result.selectedClipIds, {'a', 'b', 'c'});
    });

    test('range selection ignores clips on different layers', () {
      final project = _project(selectedClipIds: {'a'});

      final result = TimelineSelection.selectRange(
        project,
        anchorClipId: 'a',
        targetClipId: 'subtitle_1',
      );

      expect(identical(result, project), isTrue);
    });

    test('selectToStart selects from clip to the first same-layer clip', () {
      final project = _project();

      final result = TimelineSelection.selectToStart(project, clipId: 'c');

      expect(result.selectedClipIds, {'a', 'b', 'c'});
    });

    test('selectToEnd selects from clip to the last same-layer clip', () {
      final project = _project();

      final result = TimelineSelection.selectToEnd(project, clipId: 'b');

      expect(result.selectedClipIds, {'b', 'c'});
    });

    test('box selection selects clips overlapping a time and layer range', () {
      final project = _project();

      final result = TimelineSelection.selectOverlappingRange(
        project,
        start: const Duration(milliseconds: 500),
        end: const Duration(milliseconds: 2500),
        layerIds: {'video'},
      );

      expect(result.selectedClipIds, {'a', 'b'});
    });

    test('box selection supports reversed drag direction', () {
      final project = _project();

      final result = TimelineSelection.selectOverlappingRange(
        project,
        start: const Duration(milliseconds: 2500),
        end: const Duration(milliseconds: 500),
        layerIds: {'video'},
      );

      expect(result.selectedClipIds, {'a', 'b'});
    });

    test('box selection can add to the current selection', () {
      final project = _project(selectedClipIds: {'subtitle_1'});

      final result = TimelineSelection.selectOverlappingRange(
        project,
        start: const Duration(seconds: 2),
        end: const Duration(seconds: 3),
        layerIds: {'video'},
        add: true,
      );

      expect(result.selectedClipIds, {'b', 'subtitle_1'});
    });

    test('point range selection selects clips containing that time', () {
      final project = _project();

      final result = TimelineSelection.selectOverlappingRange(
        project,
        start: const Duration(seconds: 2),
        end: const Duration(seconds: 2),
      );

      expect(result.selectedClipIds, {'b', 'subtitle_1'});
    });

    test('moveSelectedBy moves one selected clip by delta', () {
      final project = _project(selectedClipIds: {'b'});

      final result = TimelineSelection.moveSelectedBy(
        project,
        delta: const Duration(milliseconds: 500),
      );

      expect(_clipById(result, 'a').timelineStart, Duration.zero);
      expect(
        _clipById(result, 'b').timelineStart,
        const Duration(milliseconds: 1500),
      );
      expect(_clipById(result, 'c').timelineStart, const Duration(seconds: 3));
    });

    test('moveSelectedBy moves multiple selected clips together', () {
      final project = _project(selectedClipIds: {'b', 'subtitle_1'});

      final result = TimelineSelection.moveSelectedBy(
        project,
        delta: const Duration(seconds: 1),
      );

      expect(_clipById(result, 'b').timelineStart, const Duration(seconds: 2));
      expect(
        _clipById(result, 'subtitle_1').timelineStart,
        const Duration(seconds: 2),
      );
    });

    test('moveSelectedBy clamps movement at timeline zero', () {
      final project = _project(selectedClipIds: {'a', 'b'});

      final result = TimelineSelection.moveSelectedBy(
        project,
        delta: const Duration(seconds: -2),
      );

      expect(_clipById(result, 'a').timelineStart, Duration.zero);
      expect(_clipById(result, 'b').timelineStart, const Duration(seconds: 1));
    });

    test('moveSelectedBy preserves relative spacing when clamped', () {
      final project = _project(selectedClipIds: {'b', 'c'});

      final result = TimelineSelection.moveSelectedBy(
        project,
        delta: const Duration(seconds: -2),
      );

      expect(_clipById(result, 'b').timelineStart, Duration.zero);
      expect(_clipById(result, 'c').timelineStart, const Duration(seconds: 2));
    });

    test('moveSelectedBy ignores empty selections and zero movement', () {
      final project = _project();
      final selectedProject = _project(selectedClipIds: {'b'});

      final emptySelection = TimelineSelection.moveSelectedBy(
        project,
        delta: const Duration(seconds: 1),
      );
      final zeroDelta = TimelineSelection.moveSelectedBy(
        selectedProject,
        delta: Duration.zero,
      );

      expect(identical(emptySelection, project), isTrue);
      expect(identical(zeroDelta, selectedProject), isTrue);
    });
  });
}

TimelineProject _project({Set<String> selectedClipIds = const {}}) {
  return TimelineProject(
    id: 'project',
    name: 'Project',
    selectedClipIds: selectedClipIds,
    layers: [
      TimelineLayer(
        id: 'subtitle',
        type: TimelineLayerType.subtitle,
        name: 'Subtitle',
        clips: [
          _clip(
            id: 'subtitle_1',
            layerId: 'subtitle',
            kind: TimelineClipKind.subtitle,
            start: const Duration(seconds: 1),
            duration: const Duration(seconds: 2),
          ),
        ],
      ),
      TimelineLayer(
        id: 'video',
        type: TimelineLayerType.video,
        name: 'Video',
        clips: [
          _clip(
            id: 'a',
            start: Duration.zero,
            duration: const Duration(seconds: 1),
          ),
          _clip(
            id: 'b',
            start: const Duration(seconds: 1),
            duration: const Duration(seconds: 2),
          ),
          _clip(
            id: 'c',
            start: const Duration(seconds: 3),
            duration: const Duration(seconds: 1),
          ),
        ],
      ),
    ],
  );
}

TimelineClip _clip({
  required String id,
  String layerId = 'video',
  TimelineClipKind kind = TimelineClipKind.video,
  required Duration start,
  required Duration duration,
}) {
  return TimelineClip(
    id: id,
    sourceId: 'source_$id',
    layerId: layerId,
    kind: kind,
    timelineStart: start,
    timelineDuration: duration,
    sourceStart: Duration.zero,
    sourceDuration: duration,
  );
}

TimelineClip _clipById(TimelineProject project, String id) {
  for (final layer in project.layers) {
    for (final clip in layer.clips) {
      if (clip.id == id) return clip;
    }
  }
  throw StateError('Missing clip $id');
}
