import 'package:flutter_test/flutter_test.dart';
import 'package:autovlog/models/clip_analysis.dart';
import 'package:autovlog/models/timeline_project.dart';
import 'package:autovlog/services/timeline_render_adapter.dart';

void main() {
  test(
    'converts enabled video layer clips to an EditPlan in timeline order',
    () {
      final basePlan = _basePlan();
      final project = TimelineProject(
        id: 'draft',
        name: 'Draft',
        layers: [
          TimelineLayer(
            id: 'video',
            type: TimelineLayerType.video,
            name: '영상',
            clips: [
              _clip(
                id: 'b',
                sourceId: 'b.mp4',
                timelineStart: const Duration(seconds: 3),
                timelineDuration: const Duration(seconds: 2),
                sourceStart: const Duration(seconds: 10),
              ),
              _clip(
                id: 'a',
                sourceId: 'a.mp4',
                timelineStart: Duration.zero,
                timelineDuration: const Duration(seconds: 3),
                sourceStart: const Duration(seconds: 1),
              ),
            ],
          ),
        ],
      );

      final result = TimelineRenderAdapter.toEditPlan(project, basePlan);

      expect(result.clips.map((clip) => clip.analysis.item.path), [
        'a.mp4',
        'b.mp4',
      ]);
      expect(result.clips[0].start, const Duration(seconds: 1));
      expect(result.clips[0].duration, const Duration(seconds: 3));
      expect(result.clips[1].start, const Duration(seconds: 10));
      expect(result.clips[1].duration, const Duration(seconds: 2));
      expect(result.targetDuration, const Duration(seconds: 5));
    },
  );

  test(
    'maps subtitle layer clips into the matching video clip source time',
    () {
      final basePlan = _basePlan();
      final project = TimelineProject(
        id: 'draft',
        name: 'Draft',
        layers: [
          TimelineLayer(
            id: 'subtitle',
            type: TimelineLayerType.subtitle,
            name: '자막',
            clips: [
              _clip(
                id: 's',
                sourceId: 'a.mp4',
                layerId: 'subtitle',
                kind: TimelineClipKind.subtitle,
                timelineStart: const Duration(milliseconds: 1500),
                timelineDuration: const Duration(seconds: 2),
                text: 'hello',
              ),
            ],
          ),
          TimelineLayer(
            id: 'video',
            type: TimelineLayerType.video,
            name: '영상',
            clips: [
              _clip(
                id: 'v',
                sourceId: 'a.mp4',
                timelineStart: const Duration(seconds: 1),
                timelineDuration: const Duration(seconds: 4),
                sourceStart: const Duration(seconds: 10),
              ),
            ],
          ),
        ],
      );

      final result = TimelineRenderAdapter.toEditPlan(project, basePlan);
      final subtitles = result.clips.single.analysis.subtitles;

      expect(subtitles, hasLength(1));
      expect(subtitles.single.start, const Duration(milliseconds: 10500));
      expect(subtitles.single.end, const Duration(milliseconds: 12500));
      expect(subtitles.single.text, 'hello');
    },
  );

  test('ignores hidden subtitle layers', () {
    final basePlan = _basePlan();
    final project = TimelineProject(
      id: 'draft',
      name: 'Draft',
      layers: [
        TimelineLayer(
          id: 'subtitle',
          type: TimelineLayerType.subtitle,
          name: '자막',
          visible: false,
          clips: [
            _clip(
              id: 's',
              sourceId: 'a.mp4',
              layerId: 'subtitle',
              kind: TimelineClipKind.subtitle,
              text: 'hidden',
            ),
          ],
        ),
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: [_clip(id: 'v', sourceId: 'a.mp4')],
        ),
      ],
    );

    final result = TimelineRenderAdapter.toEditPlan(project, basePlan);

    expect(result.clips.single.analysis.subtitles, isEmpty);
  });

  test('converts the first active music clip to render music input', () {
    final basePlan = _basePlan();
    final project = TimelineProject(
      id: 'draft',
      name: 'Draft',
      layers: [
        TimelineLayer(
          id: 'music',
          type: TimelineLayerType.music,
          name: '음악',
          clips: [
            _clip(
              id: 'm',
              sourceId: 'music.mp3',
              layerId: 'music',
              kind: TimelineClipKind.audio,
              timelineStart: const Duration(seconds: 2),
              timelineDuration: const Duration(seconds: 7),
              sourceStart: const Duration(seconds: 10),
            ),
          ],
        ),
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: [_clip(id: 'v', sourceId: 'a.mp4')],
        ),
      ],
    );

    final result = TimelineRenderAdapter.toRenderInput(project, basePlan);

    expect(result.music?.path, 'music.mp3');
    expect(result.music?.timelineStart, const Duration(seconds: 2));
    expect(result.music?.sourceStart, const Duration(seconds: 10));
    expect(result.music?.sourceDuration, const Duration(seconds: 7));
  });
}

EditPlan _basePlan() {
  return EditPlan(
    clips: [
      EditClip(
        analysis: _analysis('a.mp4', MediaType.video),
        start: Duration.zero,
        duration: const Duration(seconds: 5),
      ),
      EditClip(
        analysis: _analysis('b.mp4', MediaType.video),
        start: Duration.zero,
        duration: const Duration(seconds: 5),
      ),
    ],
    story: const StoryPlan(title: 'Story', chapters: [], mood: 'calm'),
    targetDuration: const Duration(seconds: 10),
  );
}

ClipAnalysis _analysis(String path, MediaType type) {
  return ClipAnalysis(
    item: MediaItem(path: path, type: type),
    score: 8,
    keywords: const [],
    scene: '',
    timeOfDay: TimeOfDay.unknown,
    hasPeople: false,
    isBlurry: false,
    isDark: false,
  );
}

TimelineClip _clip({
  required String id,
  required String sourceId,
  String layerId = 'video',
  TimelineClipKind kind = TimelineClipKind.video,
  Duration timelineStart = Duration.zero,
  Duration timelineDuration = const Duration(seconds: 1),
  Duration sourceStart = Duration.zero,
  String? text,
}) {
  return TimelineClip(
    id: id,
    sourceId: sourceId,
    layerId: layerId,
    kind: kind,
    timelineStart: timelineStart,
    timelineDuration: timelineDuration,
    sourceStart: sourceStart,
    sourceDuration: timelineDuration,
    text: text,
  );
}
