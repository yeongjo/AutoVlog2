import 'package:autovlog/models/clip_analysis.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('story clip indices resolve to stable clip paths', () {
    final clips = [_analysis('a.mp4'), _analysis('b.mp4'), _analysis('c.mp4')];
    final story = StoryPlan(
      title: '오늘',
      chapters: const [
        StoryChapter(label: '시작', description: '첫 장면', clipIndices: [1]),
      ],
      mood: 'calm',
    ).withResolvedClipPaths(clips);

    expect(story.chapters.single.clipPaths, ['b.mp4']);
  });

  test('chapter labels survive edit reordering and deletion', () {
    final a = EditClip(
      analysis: _analysis('a.mp4'),
      start: Duration.zero,
      duration: const Duration(seconds: 3),
    );
    final b = EditClip(
      analysis: _analysis('b.mp4'),
      start: Duration.zero,
      duration: const Duration(seconds: 3),
    );
    final c = EditClip(
      analysis: _analysis('c.mp4'),
      start: Duration.zero,
      duration: const Duration(seconds: 3),
    );
    final story = const StoryPlan(
      title: '오늘',
      chapters: [
        StoryChapter(
          label: '중심',
          description: '중요 장면',
          clipIndices: [1],
          clipPaths: ['b.mp4'],
        ),
      ],
      mood: 'calm',
    );
    final editor = EditPlanEditor(
      clips: [a, b, c],
      story: story,
      targetDuration: const Duration(seconds: 9),
    );

    editor.reorder(1, 3);
    editor.remove(0);

    expect(editor.chapterLabel(b), '중심');
    expect(editor.chapterLabel(c), isNull);
  });
}

ClipAnalysis _analysis(String path) {
  return ClipAnalysis(
    item: MediaItem(path: path, type: MediaType.video),
    score: 8,
    keywords: const [],
    scene: path,
    timeOfDay: TimeOfDay.unknown,
    hasPeople: false,
    isBlurry: false,
    isDark: false,
  );
}
