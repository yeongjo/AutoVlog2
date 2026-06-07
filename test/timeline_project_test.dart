import 'package:autovlog/models/clip_analysis.dart';
import 'package:autovlog/models/timeline_project.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('export duration uses the latest enabled contributing clip end', () {
    final project = TimelineProject(
      id: 'p',
      name: 'Project',
      layers: [
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: [
            _clip(
              id: 'v1',
              layerId: 'video',
              start: Duration.zero,
              duration: const Duration(seconds: 3),
            ),
            _clip(
              id: 'v2',
              layerId: 'video',
              start: const Duration(seconds: 4),
              duration: const Duration(seconds: 2),
            ),
          ],
        ),
        TimelineLayer(
          id: 'subtitle',
          type: TimelineLayerType.subtitle,
          name: '자막',
          clips: [
            _clip(
              id: 's1',
              layerId: 'subtitle',
              kind: TimelineClipKind.subtitle,
              start: const Duration(seconds: 5),
              duration: const Duration(seconds: 4),
            ),
          ],
        ),
      ],
    );

    expect(project.exportDuration, const Duration(seconds: 9));
  });

  test('export duration ignores disabled and non-contributing layer clips', () {
    final project = TimelineProject(
      id: 'p',
      name: 'Project',
      layers: [
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          clips: [
            _clip(
              id: 'disabled',
              layerId: 'video',
              start: Duration.zero,
              duration: const Duration(seconds: 20),
              enabled: false,
            ),
            _clip(
              id: 'enabled',
              layerId: 'video',
              start: Duration.zero,
              duration: const Duration(seconds: 3),
            ),
          ],
        ),
        TimelineLayer(
          id: 'music',
          type: TimelineLayerType.music,
          name: '음악',
          muted: true,
          clips: [
            _clip(
              id: 'music',
              layerId: 'music',
              kind: TimelineClipKind.audio,
              start: Duration.zero,
              duration: const Duration(seconds: 30),
            ),
          ],
        ),
      ],
    );

    expect(project.exportDuration, const Duration(seconds: 3));
  });

  test('fromEditPlan creates default video music and subtitle layers', () {
    final plan = EditPlan(
      clips: [
        EditClip(
          analysis: _analysis(
            'a.mp4',
            subtitles: const [
              SubtitleSegment(
                start: Duration(milliseconds: 500),
                end: Duration(milliseconds: 1500),
                text: 'hello',
              ),
            ],
          ),
          start: Duration.zero,
          duration: const Duration(seconds: 2),
        ),
        EditClip(
          analysis: _analysis('b.jpg', type: MediaType.photo),
          start: Duration.zero,
          duration: const Duration(seconds: 3),
        ),
      ],
      story: const StoryPlan(title: '오늘', chapters: [], mood: 'calm'),
      targetDuration: const Duration(seconds: 5),
    );

    final project = TimelineProject.fromEditPlan(plan);

    expect(project.layers.map((layer) => layer.type), [
      TimelineLayerType.subtitle,
      TimelineLayerType.music,
      TimelineLayerType.video,
    ]);
    expect(project.exportDuration, const Duration(seconds: 5));

    final videoLayer = project.layers.singleWhere(
      (layer) => layer.type == TimelineLayerType.video,
    );
    expect(videoLayer.clips.map((clip) => clip.timelineStart), [
      Duration.zero,
      const Duration(seconds: 2),
    ]);
    expect(videoLayer.clips.map((clip) => clip.kind), [
      TimelineClipKind.video,
      TimelineClipKind.photo,
    ]);

    final subtitleLayer = project.layers.singleWhere(
      (layer) => layer.type == TimelineLayerType.subtitle,
    );
    expect(
      subtitleLayer.clips.single.timelineStart,
      const Duration(milliseconds: 500),
    );
    expect(
      subtitleLayer.clips.single.timelineDuration,
      const Duration(seconds: 1),
    );
    expect(subtitleLayer.clips.single.text, 'hello');
  });

  test('fromEditPlan creates a music clip from bgm settings', () {
    final plan = EditPlan(
      clips: [
        EditClip(
          analysis: _analysis('a.mp4'),
          start: Duration.zero,
          duration: const Duration(seconds: 5),
        ),
      ],
      story: const StoryPlan(title: '오늘', chapters: [], mood: 'calm'),
      targetDuration: const Duration(seconds: 5),
    );

    final project = TimelineProject.fromEditPlan(
      plan,
      bgmPath: 'music.mp3',
      bgmStartOffset: const Duration(seconds: 10),
      bgmEndOffset: const Duration(seconds: 20),
    );
    final musicLayer = project.layers.singleWhere(
      (layer) => layer.type == TimelineLayerType.music,
    );

    expect(musicLayer.clips, hasLength(1));
    expect(musicLayer.clips.single.sourceId, 'music.mp3');
    expect(musicLayer.clips.single.kind, TimelineClipKind.audio);
    expect(musicLayer.clips.single.sourceStart, const Duration(seconds: 10));
    expect(
      musicLayer.clips.single.timelineDuration,
      const Duration(seconds: 10),
    );
  });

  test('serializes and restores timeline project state', () {
    final project = TimelineProject(
      id: 'saved',
      name: 'Saved edit',
      playhead: const Duration(milliseconds: 1200),
      selectedClipIds: const {'video_0'},
      zoom: 1.5,
      scrollOffset: const Duration(seconds: 3),
      layers: [
        TimelineLayer(
          id: 'video',
          type: TimelineLayerType.video,
          name: '영상',
          visible: false,
          clips: [
            TimelineClip(
              id: 'video_0',
              sourceId: 'C:/media/photo.jpg',
              layerId: 'video',
              kind: TimelineClipKind.photo,
              timelineStart: Duration.zero,
              timelineDuration: const Duration(seconds: 2),
              sourceStart: Duration.zero,
              sourceDuration: const Duration(seconds: 2),
              enabled: false,
              name: 'photo.jpg',
            ),
          ],
        ),
      ],
    );

    final restored = TimelineProject.fromJson(project.toJson());

    expect(restored.id, project.id);
    expect(restored.name, project.name);
    expect(restored.playhead, project.playhead);
    expect(restored.selectedClipIds, project.selectedClipIds);
    expect(restored.zoom, project.zoom);
    expect(restored.scrollOffset, project.scrollOffset);
    expect(restored.layers.single.visible, isFalse);
    expect(restored.layers.single.clips.single.kind, TimelineClipKind.photo);
    expect(restored.layers.single.clips.single.enabled, isFalse);
  });
}

TimelineClip _clip({
  required String id,
  required String layerId,
  TimelineClipKind kind = TimelineClipKind.video,
  required Duration start,
  required Duration duration,
  bool enabled = true,
}) {
  return TimelineClip(
    id: id,
    sourceId: id,
    layerId: layerId,
    kind: kind,
    timelineStart: start,
    timelineDuration: duration,
    sourceStart: Duration.zero,
    sourceDuration: duration,
    enabled: enabled,
  );
}

ClipAnalysis _analysis(
  String path, {
  MediaType type = MediaType.video,
  List<SubtitleSegment> subtitles = const [],
}) {
  return ClipAnalysis(
    item: MediaItem(path: path, type: type),
    score: 8,
    keywords: const [],
    scene: path,
    timeOfDay: TimeOfDay.unknown,
    hasPeople: false,
    isBlurry: false,
    isDark: false,
    subtitles: subtitles,
  );
}
