import 'package:autovlog/models/timeline_project.dart';
import 'package:autovlog/services/timeline_editing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('E splits the selected clip at the playhead', () {
    final project = _project(
      playhead: const Duration(seconds: 2),
      selectedClipIds: {'a'},
      clips: [
        _clip(
          id: 'a',
          start: const Duration(seconds: 1),
          duration: const Duration(seconds: 4),
          sourceStart: const Duration(seconds: 10),
        ),
      ],
    );

    final edited = TimelineEditing.splitSelectedAtPlayhead(project);
    final clips = _videoClips(edited);

    expect(clips, hasLength(2));
    expect(clips[0].id, 'a');
    expect(clips[0].timelineStart, const Duration(seconds: 1));
    expect(clips[0].timelineDuration, const Duration(seconds: 1));
    expect(clips[0].sourceStart, const Duration(seconds: 10));

    expect(clips[1].id, 'a_split_1');
    expect(clips[1].timelineStart, const Duration(seconds: 2));
    expect(clips[1].timelineDuration, const Duration(seconds: 3));
    expect(clips[1].sourceStart, const Duration(seconds: 11));
    expect(clips[1].sourceDuration, const Duration(seconds: 3));
    expect(edited.selectedClipIds, {'a_split_1'});
  });

  test('B MVP split uses the same playhead split operation as E', () {
    final project = _project(
      playhead: const Duration(milliseconds: 1500),
      selectedClipIds: {'a'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 3),
        ),
      ],
    );

    final edited = TimelineEditing.splitSelectedAtPlayhead(project);
    final clips = _videoClips(edited);

    expect(clips.map((clip) => clip.timelineDuration), [
      const Duration(milliseconds: 1500),
      const Duration(milliseconds: 1500),
    ]);
  });

  test('split does nothing near clip boundaries', () {
    final project = _project(
      playhead: const Duration(milliseconds: 50),
      selectedClipIds: {'a'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 3),
        ),
      ],
    );

    final edited = TimelineEditing.splitSelectedAtPlayhead(project);

    expect(identical(edited, project), isTrue);
  });

  test('split does nothing when selection is empty or multi-selection', () {
    final project = _project(
      playhead: const Duration(seconds: 1),
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 3),
        ),
        _clip(
          id: 'b',
          start: const Duration(seconds: 3),
          duration: const Duration(seconds: 3),
        ),
      ],
    );

    expect(
      identical(TimelineEditing.splitSelectedAtPlayhead(project), project),
      isTrue,
    );

    final multiSelected = project.copyWith(selectedClipIds: {'a', 'b'});
    expect(
      identical(
        TimelineEditing.splitSelectedAtPlayhead(multiSelected),
        multiSelected,
      ),
      isTrue,
    );
  });

  test(
    'Q trims the left side and ripples following clips on the same layer',
    () {
      final project = _project(
        playhead: const Duration(seconds: 2),
        selectedClipIds: {'a'},
        clips: [
          _clip(
            id: 'a',
            start: const Duration(seconds: 1),
            duration: const Duration(seconds: 4),
            sourceStart: const Duration(seconds: 10),
          ),
          _clip(
            id: 'b',
            start: const Duration(seconds: 5),
            duration: const Duration(seconds: 2),
          ),
        ],
      );

      final edited = TimelineEditing.rippleTrimStartSelectedAtPlayhead(project);
      final clips = _videoClips(edited);

      expect(clips[0].timelineStart, const Duration(seconds: 1));
      expect(clips[0].timelineDuration, const Duration(seconds: 3));
      expect(clips[0].sourceStart, const Duration(seconds: 11));
      expect(clips[0].sourceDuration, const Duration(seconds: 3));
      expect(clips[1].timelineStart, const Duration(seconds: 4));
      expect(clips[1].timelineDuration, const Duration(seconds: 2));
      expect(edited.selectedClipIds, {'a'});
    },
  );

  test(
    'W trims the right side and ripples following clips on the same layer',
    () {
      final project = _project(
        playhead: const Duration(seconds: 3),
        selectedClipIds: {'a'},
        clips: [
          _clip(
            id: 'a',
            start: const Duration(seconds: 1),
            duration: const Duration(seconds: 4),
            sourceStart: const Duration(seconds: 10),
          ),
          _clip(
            id: 'b',
            start: const Duration(seconds: 5),
            duration: const Duration(seconds: 2),
          ),
        ],
      );

      final edited = TimelineEditing.rippleTrimEndSelectedAtPlayhead(project);
      final clips = _videoClips(edited);

      expect(clips[0].timelineStart, const Duration(seconds: 1));
      expect(clips[0].timelineDuration, const Duration(seconds: 2));
      expect(clips[0].sourceStart, const Duration(seconds: 10));
      expect(clips[0].sourceDuration, const Duration(seconds: 2));
      expect(clips[1].timelineStart, const Duration(seconds: 3));
      expect(clips[1].timelineDuration, const Duration(seconds: 2));
      expect(edited.selectedClipIds, {'a'});
    },
  );

  test('ripple trim only moves following clips in the edited layer', () {
    final project = TimelineProject(
      id: 'p',
      name: 'Project',
      playhead: const Duration(seconds: 2),
      selectedClipIds: {'video_a'},
      layers: [
        TimelineLayer(
          id: 'subtitle',
          type: TimelineLayerType.subtitle,
          name: '자막',
          clips: [
            _clip(
              id: 'subtitle_a',
              layerId: 'subtitle',
              kind: TimelineClipKind.subtitle,
              start: const Duration(seconds: 5),
              duration: const Duration(seconds: 2),
            ),
          ],
        ),
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: [
            _clip(
              id: 'video_a',
              start: const Duration(seconds: 1),
              duration: const Duration(seconds: 4),
            ),
            _clip(
              id: 'video_b',
              start: const Duration(seconds: 5),
              duration: const Duration(seconds: 2),
            ),
          ],
        ),
      ],
    );

    final edited = TimelineEditing.rippleTrimStartSelectedAtPlayhead(project);

    expect(
      edited.layers[0].clips.single.timelineStart,
      const Duration(seconds: 5),
    );
    expect(edited.layers[1].clips[1].timelineStart, const Duration(seconds: 4));
  });

  test(
    'ripple trim does nothing when the remaining clip would be too short',
    () {
      final project = _project(
        playhead: const Duration(milliseconds: 2950),
        selectedClipIds: {'a'},
        clips: [
          _clip(
            id: 'a',
            start: Duration.zero,
            duration: const Duration(seconds: 3),
          ),
        ],
      );

      expect(
        identical(
          TimelineEditing.rippleTrimStartSelectedAtPlayhead(project),
          project,
        ),
        isTrue,
      );
    },
  );

  test(
    'Delete ripple deletes selected clip and pulls following clips forward',
    () {
      final project = _project(
        selectedClipIds: {'b'},
        clips: [
          _clip(
            id: 'a',
            start: Duration.zero,
            duration: const Duration(seconds: 2),
          ),
          _clip(
            id: 'b',
            start: const Duration(seconds: 2),
            duration: const Duration(seconds: 3),
          ),
          _clip(
            id: 'c',
            start: const Duration(seconds: 5),
            duration: const Duration(seconds: 2),
          ),
        ],
      );

      final edited = TimelineEditing.rippleDeleteSelected(project);
      final clips = _videoClips(edited);

      expect(clips.map((clip) => clip.id), ['a', 'c']);
      expect(clips[0].timelineStart, Duration.zero);
      expect(clips[1].timelineStart, const Duration(seconds: 2));
      expect(edited.selectedClipIds, {'c'});
    },
  );

  test('Delete selects previous clip when deleting the last clip', () {
    final project = _project(
      selectedClipIds: {'b'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 2),
        ),
        _clip(
          id: 'b',
          start: const Duration(seconds: 2),
          duration: const Duration(seconds: 3),
        ),
      ],
    );

    final edited = TimelineEditing.rippleDeleteSelected(project);

    expect(_videoClips(edited).map((clip) => clip.id), ['a']);
    expect(edited.selectedClipIds, {'a'});
  });

  test('Backspace lift delete removes clip without moving following clips', () {
    final project = _project(
      selectedClipIds: {'b'},
      clips: [
        _clip(
          id: 'a',
          start: Duration.zero,
          duration: const Duration(seconds: 2),
        ),
        _clip(
          id: 'b',
          start: const Duration(seconds: 2),
          duration: const Duration(seconds: 3),
        ),
        _clip(
          id: 'c',
          start: const Duration(seconds: 5),
          duration: const Duration(seconds: 2),
        ),
      ],
    );

    final edited = TimelineEditing.liftDeleteSelected(project);
    final clips = _videoClips(edited);

    expect(clips.map((clip) => clip.id), ['a', 'c']);
    expect(clips[1].timelineStart, const Duration(seconds: 5));
    expect(edited.selectedClipIds, isEmpty);
  });

  test('delete operations only affect the selected clip layer', () {
    final project = TimelineProject(
      id: 'p',
      name: 'Project',
      selectedClipIds: {'video_a'},
      layers: [
        TimelineLayer(
          id: 'subtitle',
          type: TimelineLayerType.subtitle,
          name: '자막',
          clips: [
            _clip(
              id: 'subtitle_a',
              layerId: 'subtitle',
              kind: TimelineClipKind.subtitle,
              start: const Duration(seconds: 5),
              duration: const Duration(seconds: 2),
            ),
          ],
        ),
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: [
            _clip(
              id: 'video_a',
              start: Duration.zero,
              duration: const Duration(seconds: 2),
            ),
            _clip(
              id: 'video_b',
              start: const Duration(seconds: 2),
              duration: const Duration(seconds: 2),
            ),
          ],
        ),
      ],
    );

    final edited = TimelineEditing.rippleDeleteSelected(project);

    expect(
      edited.layers[0].clips.single.timelineStart,
      const Duration(seconds: 5),
    );
    expect(edited.layers[1].clips.single.id, 'video_b');
    expect(edited.layers[1].clips.single.timelineStart, Duration.zero);
  });

  test(
    'delete operations do nothing when selection is empty or multi-selection',
    () {
      final project = _project(
        clips: [
          _clip(
            id: 'a',
            start: Duration.zero,
            duration: const Duration(seconds: 2),
          ),
          _clip(
            id: 'b',
            start: const Duration(seconds: 2),
            duration: const Duration(seconds: 2),
          ),
        ],
      );

      expect(
        identical(TimelineEditing.rippleDeleteSelected(project), project),
        isTrue,
      );
      expect(
        identical(TimelineEditing.liftDeleteSelected(project), project),
        isTrue,
      );

      final multiSelected = project.copyWith(selectedClipIds: {'a', 'b'});
      expect(
        identical(
          TimelineEditing.rippleDeleteSelected(multiSelected),
          multiSelected,
        ),
        isTrue,
      );
      expect(
        identical(
          TimelineEditing.liftDeleteSelected(multiSelected),
          multiSelected,
        ),
        isTrue,
      );
    },
  );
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
  String layerId = 'video',
  TimelineClipKind kind = TimelineClipKind.video,
  required Duration start,
  required Duration duration,
  Duration sourceStart = Duration.zero,
}) {
  return TimelineClip(
    id: id,
    sourceId: id,
    layerId: layerId,
    kind: kind,
    timelineStart: start,
    timelineDuration: duration,
    sourceStart: sourceStart,
    sourceDuration: duration,
  );
}

List<TimelineClip> _videoClips(TimelineProject project) {
  return project.layers.single.clips;
}
