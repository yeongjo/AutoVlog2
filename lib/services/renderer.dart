import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/clip_analysis.dart';
import 'stabilizer_service.dart';

typedef ProgressCallback = void Function(double progress, String status);

enum VideoAspectRatio {
  landscape(width: 1920, height: 1080, label: '16:9'),
  portrait(width: 1080, height: 1920, label: '9:16');

  final int width;
  final int height;
  final String label;

  const VideoAspectRatio({
    required this.width,
    required this.height,
    required this.label,
  });
}

class Renderer {
  final _stabilizer = StabilizerService();

  /// Renders [plan] to an MP4 file. Returns output path.
  Future<String> render(
    EditPlan plan, {
    String? bgmPath,
    Duration bgmStartOffset = Duration.zero,
    bool keepOriginalAudio = true,
    VideoAspectRatio aspectRatio = VideoAspectRatio.portrait,
    bool stabilizationEnabled = false,
    double stabilizationSmoothness = 0.5,
    ProgressCallback? onProgress,
  }) async {
    onProgress?.call(0.0, '임시 파일 준비 중...');

    final tmpDir = await _tmpDir();
    final outputPath = await _outputPath();

    // Step 1: Prepare individual clip segments
    final segmentPaths = <String>[];
    final subtitleEntries = <_SubEntry>[];
    var timeOffset = Duration.zero;

    for (var i = 0; i < plan.clips.length; i++) {
      onProgress?.call(
        i / plan.clips.length * 0.7,
        '클립 처리 중 ${i + 1}/${plan.clips.length}',
      );

      final editClip = plan.clips[i];
      final clip = editClip.analysis;
      final segPath = p.join(tmpDir, 'seg_$i.mp4');

      if (clip.item.type == MediaType.photo) {
        await _photoToClip(
          clip.item.path,
          segPath,
          editClip.duration,
          aspectRatio,
        );
        final dur = editClip.duration;
        segmentPaths.add(segPath);

        final chapter = _chapterForClip(plan.story, i);
        if (chapter != null && chapter.clipIndices.first == i) {
          subtitleEntries.add(_SubEntry(timeOffset, chapter.label));
        }
        timeOffset += dur;
      } else {
        final clipDur = editClip.duration;
        // Optionally stabilize source video before trimming
        String sourcePath = clip.item.path;
        if (stabilizationEnabled && StabilizerService.isAvailable) {
          try {
            final stabProgress = i / plan.clips.length * 0.7;
            sourcePath = await _stabilizer.stabilize(
              clip.item.path,
              smoothing: stabilizationSmoothness,
              onProgress: (p) => onProgress?.call(
                stabProgress + p * 0.05,
                '손떨림 보정 중 ${i + 1}/${plan.clips.length}',
              ),
            );
          } catch (e) {
            // Fall back to original if stabilization fails
            sourcePath = clip.item.path;
          }
        }
        await _trimVideo(
          sourcePath,
          segPath,
          editClip.start,
          clipDur,
          aspectRatio,
        );
        segmentPaths.add(segPath);

        final chapter = _chapterForClip(plan.story, i);
        if (chapter != null && chapter.clipIndices.first == i) {
          subtitleEntries.add(_SubEntry(timeOffset, chapter.label));
        }
        timeOffset += clipDur;
      }
    }

    // Step 2: Write concat list
    onProgress?.call(0.75, '영상 합치는 중...');
    final concatFile = p.join(tmpDir, 'concat.txt');
    final concatLines = segmentPaths
        .map((s) => "file '${s.replaceAll("'", "'\\''")}'\n")
        .join();
    await File(concatFile).writeAsString(concatLines);

    // Build global SRT from clip subtitles
    String? srtPath;
    final globalSrt = _buildGlobalSrt(plan);
    if (globalSrt != null) {
      srtPath = p.join(tmpDir, 'subtitles.srt');
      await File(srtPath).writeAsString(globalSrt);
    }

    // Step 3: Concat + subtitle overlay + bgm
    onProgress?.call(0.85, '렌더링 중...');
    final chapterFilter = _buildSubtitleFilter(subtitleEntries);
    await _concatAndRender(
      concatFile,
      outputPath,
      bgmPath,
      bgmStartOffset,
      keepOriginalAudio,
      chapterFilter,
      timeOffset,
      srtPath: srtPath,
    );

    // Cleanup tmp
    for (final s in segmentPaths) {
      await File(s).delete().catchError((_) => File(s));
    }
    await File(concatFile).delete().catchError((_) => File(concatFile));
    if (srtPath != null) {
      await File(srtPath).delete().catchError((_) => File(srtPath!));
    }

    onProgress?.call(1.0, '완료!');
    return outputPath;
  }

  Future<void> _photoToClip(
    String imagePath,
    String output,
    Duration duration,
    VideoAspectRatio aspectRatio,
  ) async {
    final width = aspectRatio.width;
    final height = aspectRatio.height;
    final seconds = duration.inMilliseconds / 1000.0;
    final frames = (seconds * 30).round().clamp(1, 240);
    await _ffmpeg([
      '-loop',
      '1',
      '-r',
      '30',
      '-i',
      imagePath,
      '-t',
      seconds.toStringAsFixed(3),
      '-vf',
      'scale=$width:$height:force_original_aspect_ratio=decrease,pad=$width:$height:(ow-iw)/2:(oh-ih)/2,zoompan=z=\'min(zoom+0.0015,1.5)\':d=$frames:s=${width}x$height',
      '-c:v',
      'libx264',
      '-pix_fmt',
      'yuv420p',
      '-r',
      '30',
      '-an',
      output,
    ]);
  }

  Future<void> _trimVideo(
    String input,
    String output,
    Duration start,
    Duration dur,
    VideoAspectRatio aspectRatio,
  ) async {
    final startSeconds = start.inMilliseconds / 1000.0;
    final seconds = dur.inMilliseconds / 1000.0;
    final width = aspectRatio.width;
    final height = aspectRatio.height;
    await _ffmpeg([
      '-ss',
      startSeconds.toStringAsFixed(3),
      '-i',
      input,
      '-t',
      seconds.toStringAsFixed(3),
      '-vf',
      'scale=$width:$height:force_original_aspect_ratio=decrease,pad=$width:$height:(ow-iw)/2:(oh-ih)/2',
      '-c:v',
      'libx264',
      '-c:a',
      'aac',
      '-pix_fmt',
      'yuv420p',
      '-r',
      '30',
      output,
    ]);
  }

  Future<void> _concatAndRender(
    String concatFile,
    String output,
    String? bgmPath,
    Duration bgmStartOffset,
    bool keepOriginalAudio,
    String? chapterFilter,
    Duration totalDur, {
    String? srtPath,
  }) async {
    final args = <String>['-f', 'concat', '-safe', '0', '-i', concatFile];

    if (bgmPath != null) {
      args.addAll(['-ss', (bgmStartOffset.inMilliseconds / 1000.0).toStringAsFixed(3), '-stream_loop', '-1', '-i', bgmPath]);
    }

    // Build vf chain: speech subtitles first, then chapter labels on top
    String? srtFilter;
    if (srtPath != null) {
      final escaped = _escapeFilterValue(srtPath);
      srtFilter = "subtitles='$escaped':force_style='FontSize=26,PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,Outline=2,Alignment=2,MarginV=60'";
    }
    final parts = [
      if (srtFilter != null) srtFilter,
      if (chapterFilter != null) chapterFilter,
    ];
    final vf = parts.isEmpty ? 'null' : parts.join(',');
    final durSec = totalDur.inSeconds;

    if (bgmPath != null && keepOriginalAudio) {
      // mix original audio + bgm
      args.addAll([
        '-filter_complex',
        '[0:v]$vf[v];[1:a]aloop=loop=-1:size=2e+09,atrim=duration=$durSec,volume=0.4[bgm];[0:a]volume=1.0[orig];[orig][bgm]amix=inputs=2:duration=first[a]',
        '-map', '[v]',
        '-map', '[a]',
      ]);
    } else if (bgmPath != null) {
      // bgm only, no original audio
      args.addAll([
        '-filter_complex',
        '[0:v]$vf[v];[1:a]aloop=loop=-1:size=2e+09,atrim=duration=$durSec[a]',
        '-map', '[v]',
        '-map', '[a]',
      ]);
    } else if (keepOriginalAudio) {
      // original audio only
      args.addAll(['-vf', vf]);
    } else {
      // silent
      args.addAll(['-vf', vf, '-an']);
    }

    args.addAll([
      '-c:v', 'libx264',
      '-c:a', 'aac',
      '-pix_fmt', 'yuv420p',
      '-movflags', '+faststart',
      '-y', output,
    ]);

    await _ffmpeg(args);
  }

  String? _buildGlobalSrt(EditPlan plan) {
    final buffer = StringBuffer();
    var idx = 1;
    var timeOffset = Duration.zero;

    for (final editClip in plan.clips) {
      final subs = editClip.analysis.subtitles;
      final clipStart = editClip.start;
      final clipEnd = clipStart + editClip.duration;

      for (final seg in subs) {
        // Only include segments within the trimmed range
        if (seg.end <= clipStart || seg.start >= clipEnd) continue;

        final globalStart = timeOffset + (seg.start - clipStart);
        final rawEnd = timeOffset + (seg.end - clipStart);
        final globalEnd = rawEnd < timeOffset + editClip.duration
            ? rawEnd
            : timeOffset + editClip.duration;

        buffer.writeln(idx++);
        buffer.writeln('${_formatSrtTime(globalStart)} --> ${_formatSrtTime(globalEnd)}');
        buffer.writeln(seg.text);
        buffer.writeln();
      }

      timeOffset += editClip.duration;
    }

    final result = buffer.toString().trim();
    return result.isEmpty ? null : result;
  }

  String _formatSrtTime(Duration d) {
    final h = d.inHours.toString().padLeft(2, '0');
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    final ms = (d.inMilliseconds % 1000).toString().padLeft(3, '0');
    return '$h:$m:$s,$ms';
  }

  String? _buildSubtitleFilter(List<_SubEntry> entries) {
    if (entries.isEmpty) return null;
    final fontOption = _subtitleFontOption();
    final parts = entries
        .map((e) {
          final start = e.offset.inSeconds;
          final end = start + 3;
          return "drawtext=${fontOption}text='${_escapeText(e.text)}':fontsize=48:fontcolor=white:borderw=3:bordercolor=black:x=(w-text_w)/2:y=h-100:enable='between(t,$start,$end)'";
        })
        .join(',');
    return parts;
  }

  String _subtitleFontOption() {
    if (Platform.isWindows) {
      return "font='Malgun Gothic':";
    }

    final fontFile = _subtitleFontFile();
    if (fontFile == null) return '';
    return "fontfile='${_escapeFilterValue(fontFile)}':";
  }

  String? _subtitleFontFile() {
    const candidates = [
      r'C:\Windows\Fonts\malgun.ttf',
      r'C:\Windows\Fonts\malgunbd.ttf',
      '/System/Library/Fonts/AppleSDGothicNeo.ttc',
      '/System/Library/Fonts/AppleGothic.ttf',
      '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
      '/usr/share/fonts/truetype/noto/NotoSansCJK-Regular.ttc',
      '/usr/share/fonts/truetype/nanum/NanumGothic.ttf',
      '/system/fonts/NotoSansCJK-Regular.ttc',
      '/system/fonts/NotoSansKR-Regular.otf',
    ];

    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  String _escapeText(String text) {
    return text
        .replaceAll(r'\', r'\\')
        .replaceAll("'", r"\'")
        .replaceAll(':', r'\:')
        .replaceAll('[', r'\[')
        .replaceAll(']', r'\]')
        .replaceAll('%', r'\%')
        .replaceAll('\n', ' ');
  }

  String _escapeFilterValue(String value) {
    return value
        .replaceAll(r'\', '/')
        .replaceAll(':', r'\:')
        .replaceAll("'", r"\'");
  }

  StoryChapter? _chapterForClip(StoryPlan story, int clipIndex) {
    for (final ch in story.chapters) {
      if (ch.clipIndices.contains(clipIndex)) return ch;
    }
    return null;
  }

  Future<String> _tmpDir() async {
    final base = await getTemporaryDirectory();
    final dir = Directory(p.join(base.path, 'autovlog_render'));
    await dir.create(recursive: true);
    return dir.path;
  }

  Future<String> _outputPath() async {
    final base = await getApplicationDocumentsDirectory();
    final now = DateTime.now();
    final name =
        'autovlog_${now.year}${_pad(now.month)}${_pad(now.day)}_${_pad(now.hour)}${_pad(now.minute)}.mp4';
    return p.join(base.path, name);
  }

  String _pad(int n) => n.toString().padLeft(2, '0');

  Future<void> _ffmpeg(List<String> args) async {
    final result = await Process.run('ffmpeg', args);
    if (result.exitCode != 0) {
      throw Exception('FFmpeg error: ${result.stderr}');
    }
  }
}

class _SubEntry {
  final Duration offset;
  final String text;
  const _SubEntry(this.offset, this.text);
}
