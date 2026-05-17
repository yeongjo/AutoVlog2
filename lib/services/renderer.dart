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
        segmentPaths.add(segPath);
        timeOffset += editClip.duration;
      } else {
        final clipDur = editClip.duration;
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

    // Build global SRT from clip subtitles (Whisper)
    String? srtPath;
    final globalSrt = _buildGlobalSrt(plan);
    if (globalSrt != null) {
      srtPath = p.join(tmpDir, 'subtitles.srt');
      await File(srtPath).writeAsString(globalSrt);
    }

    // Step 3: Concat + subtitle overlay + bgm
    onProgress?.call(0.85, '렌더링 중...');
    await _concatAndRender(
      concatFile,
      outputPath,
      bgmPath,
      bgmStartOffset,
      keepOriginalAudio,
      null,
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
    final seconds = duration.inMilliseconds / 1000.0;
    await _ffmpeg([
      '-loop',
      '1',
      '-framerate',
      '30',
      '-i',
      imagePath,
      '-vf',
      _fitFilter(aspectRatio),
      '-t',
      seconds.toStringAsFixed(3),
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-crf',
      '18',
      '-pix_fmt',
      'yuv420p',
      '-r',
      '30',
      '-an',
      '-y',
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
    await _ffmpeg([
      '-ss',
      startSeconds.toStringAsFixed(3),
      '-i',
      input,
      '-t',
      seconds.toStringAsFixed(3),
      '-vf',
      _fitFilter(aspectRatio),
      '-c:v',
      'libx264',
      '-preset',
      'veryfast',
      '-crf',
      '18',
      '-c:a',
      'aac',
      '-pix_fmt',
      'yuv420p',
      '-r',
      '30',
      '-y',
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
      args.addAll([
        '-ss',
        (bgmStartOffset.inMilliseconds / 1000.0).toStringAsFixed(3),
        '-stream_loop',
        '-1',
        '-i',
        bgmPath,
      ]);
    }

    // Build vf chain: speech subtitles first, then chapter labels on top
    String? srtFilter;
    if (srtPath != null) {
      final escaped = _escapeFilterValue(srtPath);
      srtFilter =
          "subtitles='$escaped':force_style='FontSize=26,PrimaryColour=&H00FFFFFF,OutlineColour=&H00000000,Outline=2,Alignment=2,MarginV=60'";
    }
    final parts = [?srtFilter, ?chapterFilter];
    final vf = parts.isEmpty ? 'null' : parts.join(',');
    final durSec = (totalDur.inMilliseconds / 1000.0).toStringAsFixed(3);

    if (bgmPath != null && keepOriginalAudio) {
      // mix original audio + bgm
      args.addAll([
        '-filter_complex',
        '[0:v]$vf[v];[1:a]aloop=loop=-1:size=2e+09,atrim=duration=$durSec,volume=0.4[bgm];[0:a]volume=1.0[orig];[orig][bgm]amix=inputs=2:duration=first[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
      ]);
    } else if (bgmPath != null) {
      // bgm only, no original audio
      args.addAll([
        '-filter_complex',
        '[0:v]$vf[v];[1:a]aloop=loop=-1:size=2e+09,atrim=duration=$durSec[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
      ]);
    } else if (keepOriginalAudio) {
      // original audio only
      args.addAll(['-vf', vf]);
    } else {
      // silent
      args.addAll(['-vf', vf, '-an']);
    }

    args.addAll([
      '-c:v',
      'libx264',
      '-preset',
      'medium',
      '-crf',
      '20',
      '-c:a',
      'aac',
      '-b:a',
      '192k',
      '-pix_fmt',
      'yuv420p',
      '-movflags',
      '+faststart',
      '-shortest',
      '-y',
      output,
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
        buffer.writeln(
          '${_formatSrtTime(globalStart)} --> ${_formatSrtTime(globalEnd)}',
        );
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

  String _escapeFilterValue(String value) {
    return value
        .replaceAll(r'\', '/')
        .replaceAll(':', r'\:')
        .replaceAll("'", r"\'");
  }

  String _fitFilter(VideoAspectRatio aspectRatio) {
    final width = aspectRatio.width;
    final height = aspectRatio.height;
    return 'scale=$width:$height:force_original_aspect_ratio=increase,crop=$width:$height';
  }

  Future<String> _tmpDir() async {
    final base = await getTemporaryDirectory();
    final dir = Directory(p.join(base.path, 'autovlog_render'));
    if (await dir.exists()) await dir.delete(recursive: true);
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
