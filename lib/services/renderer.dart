import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/clip_analysis.dart';
import 'stabilizer_service.dart';

typedef ProgressCallback = void Function(double progress, String status);

enum OutputFps {
  fps24(value: 24, label: '24fps'),
  fps30(value: 30, label: '30fps'),
  fps60(value: 60, label: '60fps');

  final int value;
  final String label;

  const OutputFps({required this.value, required this.label});
}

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

enum RenderResolution {
  fhd(
    shortLabel: 'FHD',
    label: '1080p',
    landscapeWidth: 1920,
    landscapeHeight: 1080,
  ),
  qhd(
    shortLabel: 'QHD',
    label: '1440p',
    landscapeWidth: 2560,
    landscapeHeight: 1440,
  ),
  uhd4k(
    shortLabel: '4K',
    label: '2160p',
    landscapeWidth: 3840,
    landscapeHeight: 2160,
  );

  final String shortLabel;
  final String label;
  final int landscapeWidth;
  final int landscapeHeight;

  const RenderResolution({
    required this.shortLabel,
    required this.label,
    required this.landscapeWidth,
    required this.landscapeHeight,
  });

  int widthFor(VideoAspectRatio aspectRatio) =>
      aspectRatio == VideoAspectRatio.landscape
      ? landscapeWidth
      : landscapeHeight;

  int heightFor(VideoAspectRatio aspectRatio) =>
      aspectRatio == VideoAspectRatio.landscape
      ? landscapeHeight
      : landscapeWidth;
}

enum RenderFitMode {
  crop(label: 'Crop'),
  pad(label: 'Pad'),
  blurBackground(label: 'Blur BG'),
  smartCrop(label: 'Smart Crop');

  final String label;

  const RenderFitMode({required this.label});
}

class _VideoEncoder {
  final String name;
  final List<String> args;

  const _VideoEncoder(this.name, this.args);
}

class Renderer {
  final _stabilizer = StabilizerService();
  _VideoEncoder? _encoder;

  /// Renders [plan] to an MP4 file. Returns output path.
  Future<String> render(
    EditPlan plan, {
    String? bgmPath,
    Duration bgmStartOffset = Duration.zero,
    Duration? bgmEndOffset,
    Duration bgmTimelineStart = Duration.zero,
    bool keepOriginalAudio = true,
    VideoAspectRatio aspectRatio = VideoAspectRatio.portrait,
    RenderResolution resolution = RenderResolution.fhd,
    RenderFitMode fitMode = RenderFitMode.crop,
    OutputFps outputFps = OutputFps.fps30,
    bool stabilizationEnabled = false,
    double stabilizationSmoothness = 0.5,
    StabilizationMethod stabilizationMethod = StabilizationMethod.vidstab,
    bool stabilizationCropBorders = true,
    double stabilizationShakeThreshold = 0.35,
    double gfMaxZoom = 130.0,
    double gfZoomWindow = 4.0,
    double gfLensCorrection = 1.0,
    double gfRollingShutter = 0.0,
    bool subtitleEnabled = true,
    String subtitleFontName = '',
    bool subtitleOutlineEnabled = true,
    double subtitleOutlineWidth = 2.0,
    bool subtitleBackgroundEnabled = false,
    ProgressCallback? onProgress,
  }) async {
    onProgress?.call(0.0, '임시 파일 준비 중...');

    final tmpDir = await _tmpDir();
    final outputPath = await _outputPath();
    final encoder = await _probeEncoder();

    // Step 1: Prepare individual clip segments
    final segmentPaths = <String>[];
    final stabilizationResults = <String, StabilizationResult>{};
    var timeOffset = Duration.zero;
    var plannedOffset = Duration.zero;

    for (var i = 0; i < plan.clips.length; i++) {
      onProgress?.call(
        i / plan.clips.length * 0.7,
        '클립 처리 중 ${i + 1}/${plan.clips.length}',
      );

      final editClip = plan.clips[i];
      final clip = editClip.analysis;
      final segPath = p.join(tmpDir, 'seg_$i.mp4');
      debugPrint(
        '[Renderer][sync] plan clip=$i type=${clip.item.type.name} '
        'start=${editClip.start.inMilliseconds}ms '
        'dur=${editClip.duration.inMilliseconds}ms '
        'plannedOffset=${plannedOffset.inMilliseconds}ms '
        'path=${clip.item.path}',
      );

      if (clip.item.type == MediaType.photo) {
        await _photoToClip(
          clip.item.path,
          segPath,
          editClip.duration,
          aspectRatio,
          resolution,
          fitMode,
          encoder,
          outputFps,
        );
        segmentPaths.add(segPath);
        final segmentDuration = await _probeMediaDuration(segPath);
        await _logSyncProbe('segment $i photo', segPath, editClip.duration);
        timeOffset += segmentDuration ?? editClip.duration;
      } else {
        final clipDur = editClip.duration;
        String sourcePath = clip.item.path;
        final shakeScore = clip.shakeScore ?? 0.0;
        debugPrint(
          '[Renderer] clip $i | shakeScore=$shakeScore | stabilizationEnabled=$stabilizationEnabled | method=$stabilizationMethod',
        );
        if (stabilizationEnabled && shakeScore >= stabilizationShakeThreshold) {
          debugPrint(
            '[Renderer] clip $i → stabilization cache lookup: ${clip.item.path}',
          );
          try {
            final stabProgress = i / plan.clips.length * 0.7;
            final stabCacheKey = _renderStabilizationKey(
              clip.item.path,
              smoothing: stabilizationSmoothness,
              method: stabilizationMethod,
              cropBorders: stabilizationCropBorders,
              gfMaxZoom: gfMaxZoom,
              gfZoomWindow: gfZoomWindow,
              gfLensCorrection: gfLensCorrection,
              gfRollingShutter: gfRollingShutter,
            );
            final memoizedResult = stabilizationResults[stabCacheKey];
            final stabResult =
                memoizedResult ??
                await _stabilizer.stabilizeDetailed(
                  clip.item.path,
                  smoothing: stabilizationSmoothness,
                  method: stabilizationMethod,
                  cropBorders: stabilizationCropBorders,
                  gfMaxZoom: gfMaxZoom,
                  gfZoomWindow: gfZoomWindow,
                  gfLensCorrection: gfLensCorrection,
                  gfRollingShutter: gfRollingShutter,
                  onProgress: (p) => onProgress?.call(
                    stabProgress + p * 0.05,
                    '손떨림 보정 중 ${i + 1}/${plan.clips.length}',
                  ),
                );
            stabilizationResults[stabCacheKey] = stabResult;
            sourcePath = stabResult.path;
            if (memoizedResult != null) {
              debugPrint(
                '[Renderer] clip $i → stabilization render-cache HIT: ${stabResult.cacheFileName} → $sourcePath',
              );
            } else if (stabResult.cacheHit) {
              debugPrint(
                '[Renderer] clip $i → stabilization cache HIT: ${stabResult.cacheFileName} → $sourcePath',
              );
            } else {
              debugPrint(
                '[Renderer] clip $i → stabilization cache MISS, stored: ${stabResult.cacheFileName} → $sourcePath',
              );
            }
          } catch (e, st) {
            debugPrint('[Renderer] clip $i → stabilization FAILED: $e\n$st');
            onProgress?.call(
              i / plan.clips.length * 0.7,
              '⚠️ 안정화 실패 (클립 ${i + 1}): 원본 사용',
            );
            sourcePath = clip.item.path;
          }
        } else {
          debugPrint(
            '[Renderer] clip $i → skipped stabilization (enabled=$stabilizationEnabled, score=$shakeScore)',
          );
        }
        await _trimVideo(
          sourcePath,
          segPath,
          editClip.start,
          clipDur,
          aspectRatio,
          resolution,
          fitMode,
          encoder,
          outputFps,
        );
        segmentPaths.add(segPath);
        final segmentDuration = await _probeMediaDuration(segPath);
        await _logSyncProbe('segment $i video', segPath, clipDur);
        timeOffset += segmentDuration ?? clipDur;
      }
      plannedOffset += editClip.duration;
    }

    // Step 2: Build global subtitles
    debugPrint(
      '[Renderer] plan.clips=${plan.clips.length}, segmentPaths=${segmentPaths.length}',
    );
    if (segmentPaths.isEmpty) {
      throw Exception('렌더링할 클립이 없습니다. 클립이 선택되었는지 확인해 주세요.');
    }
    onProgress?.call(0.75, '영상 합치는 중...');

    String? srtPath;
    final globalSrt = subtitleEnabled ? _buildGlobalSrt(plan) : null;
    if (globalSrt != null) {
      srtPath = p.join(tmpDir, 'subtitles.srt');
      await File(srtPath).writeAsString(globalSrt);
    }

    // Step 3: Concat + subtitle overlay + bgm
    onProgress?.call(0.85, '렌더링 중...');
    await _concatAndRender(
      segmentPaths,
      outputPath,
      bgmPath,
      bgmStartOffset,
      bgmEndOffset,
      bgmTimelineStart,
      keepOriginalAudio,
      null,
      timeOffset,
      srtPath: srtPath,
      encoder: encoder,
      workingDirectory: tmpDir,
      outputFps: outputFps,
      subtitleFontName: subtitleFontName,
      subtitleOutlineEnabled: subtitleOutlineEnabled,
      subtitleOutlineWidth: subtitleOutlineWidth,
      subtitleBackgroundEnabled: subtitleBackgroundEnabled,
    );
    await _logSyncProbe('final output', outputPath, timeOffset);

    // Cleanup tmp
    for (final s in segmentPaths) {
      await File(s).delete().catchError((_) => File(s));
    }
    if (srtPath != null) {
      await File(srtPath).delete().catchError((_) => File(srtPath!));
    }

    onProgress?.call(1.0, '완료!');
    return outputPath;
  }

  String _renderStabilizationKey(
    String inputVideoPath, {
    required double smoothing,
    required StabilizationMethod method,
    required bool cropBorders,
    required double gfMaxZoom,
    required double gfZoomWindow,
    required double gfLensCorrection,
    required double gfRollingShutter,
  }) {
    return [
      inputVideoPath,
      method.name,
      smoothing.toStringAsFixed(3),
      cropBorders,
      gfMaxZoom.toStringAsFixed(1),
      gfZoomWindow.toStringAsFixed(1),
      gfLensCorrection.toStringAsFixed(2),
      gfRollingShutter.toStringAsFixed(2),
    ].join('|');
  }

  Future<void> _photoToClip(
    String imagePath,
    String output,
    Duration duration,
    VideoAspectRatio aspectRatio,
    RenderResolution resolution,
    RenderFitMode fitMode,
    _VideoEncoder encoder,
    OutputFps outputFps,
  ) async {
    final seconds = duration.inMilliseconds / 1000.0;
    final fps = outputFps.value.toString();
    final timeScale = (outputFps.value * 1000).toString();
    await _ffmpegWithEncoderFallback([
      '-loop',
      '1',
      '-framerate',
      fps,
      '-i',
      imagePath,
      '-f',
      'lavfi',
      '-i',
      'anullsrc=r=44100:cl=stereo',
      '-vf',
      '${_fitFilter(aspectRatio, resolution, fitMode)},setsar=1,format=yuv420p,${_videoTimingFilter(fps)}',
      '-t',
      seconds.toStringAsFixed(3),
      ...encoder.args,
      '-bf',
      '0',
      '-c:a',
      'aac',
      '-pix_fmt',
      'yuv420p',
      '-fps_mode',
      'cfr',
      '-video_track_timescale',
      timeScale,
      '-r',
      fps,
      '-shortest',
      '-y',
      output,
    ], encoder);
  }

  Future<void> _trimVideo(
    String input,
    String output,
    Duration start,
    Duration dur,
    VideoAspectRatio aspectRatio,
    RenderResolution resolution,
    RenderFitMode fitMode,
    _VideoEncoder encoder,
    OutputFps outputFps,
  ) async {
    final startSeconds = start.inMilliseconds / 1000.0;
    final seconds = dur.inMilliseconds / 1000.0;
    final fps = outputFps.value.toString();
    final timeScale = (outputFps.value * 1000).toString();
    final hasAudio = await _hasAudioStream(input);
    final audioInputArgs = hasAudio
        ? const <String>[]
        : const <String>['-f', 'lavfi', '-i', 'anullsrc=r=44100:cl=stereo'];
    final audioSource = hasAudio ? '[0:a:0]' : '[1:a:0]';
    final audioTrim = hasAudio
        ? 'atrim=start=${startSeconds.toStringAsFixed(3)}:duration=${seconds.toStringAsFixed(3)}'
        : 'atrim=duration=${seconds.toStringAsFixed(3)}';
    final audioDuration = _frameAlignedSeconds(dur, outputFps);
    await _ffmpegWithEncoderFallback([
      '-fflags',
      '+genpts',
      '-i',
      input,
      ...audioInputArgs,
      '-filter_complex',
      '[0:v:0]trim=start=${startSeconds.toStringAsFixed(3)}:duration=${seconds.toStringAsFixed(3)},setpts=PTS-STARTPTS,${_fitFilter(aspectRatio, resolution, fitMode)},setsar=1,format=yuv420p,${_videoTimingFilter(fps)}[v];'
          '$audioSource$audioTrim,aresample=async=1:first_pts=0,apad=whole_dur=$audioDuration,atrim=duration=$audioDuration,asetpts=PTS-STARTPTS[a]',
      '-map',
      '[v]',
      '-map',
      '[a]',
      '-dn',
      ...encoder.args,
      '-bf',
      '0',
      '-c:a',
      'aac',
      '-pix_fmt',
      'yuv420p',
      '-fps_mode',
      'cfr',
      '-video_track_timescale',
      timeScale,
      '-r',
      fps,
      '-g',
      fps,
      '-y',
      output,
    ], encoder);
  }

  Future<void> _concatAndRender(
    List<String> segmentPaths,
    String output,
    String? bgmPath,
    Duration bgmStartOffset,
    Duration? bgmEndOffset,
    Duration bgmTimelineStart,
    bool keepOriginalAudio,
    String? chapterFilter,
    Duration totalDur, {
    String? srtPath,
    required _VideoEncoder encoder,
    String? workingDirectory,
    OutputFps outputFps = OutputFps.fps30,
    String subtitleFontName = '',
    bool subtitleOutlineEnabled = true,
    double subtitleOutlineWidth = 2.0,
    bool subtitleBackgroundEnabled = false,
  }) async {
    final args = <String>['-fflags', '+genpts'];
    for (final segmentPath in segmentPaths) {
      args.addAll(['-i', p.basename(segmentPath)]);
    }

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
      final styleParts = <String>[
        'FontSize=26',
        'PrimaryColour=&H00FFFFFF',
        'Alignment=2',
        'MarginV=60',
      ];
      if (subtitleFontName.isNotEmpty) {
        styleParts.add('FontName=$subtitleFontName');
      }
      if (subtitleOutlineEnabled) {
        styleParts.add('OutlineColour=&H00000000');
        styleParts.add('Outline=${subtitleOutlineWidth.toStringAsFixed(1)}');
        styleParts.add('Blur=2');
      } else {
        styleParts.add('Outline=0');
      }
      if (subtitleBackgroundEnabled) {
        styleParts.add('BorderStyle=3');
        styleParts.add('BackColour=&H80000000');
      }
      final forceStyle = styleParts.join(',');
      srtFilter = "subtitles='$escaped':force_style='$forceStyle'";
    }
    final parts = [
      _videoTimingFilter(outputFps.value.toString()),
      ?srtFilter,
      ?chapterFilter,
    ];
    final vf = parts.isEmpty ? 'null' : parts.join(',');
    final durSec = (totalDur.inMilliseconds / 1000.0).toStringAsFixed(3);
    final hasOriginalAudio = keepOriginalAudio && segmentPaths.isNotEmpty;
    final bgmInputIndex = segmentPaths.length;
    final concatInputs = StringBuffer();
    final concatPrep = StringBuffer();
    for (var i = 0; i < segmentPaths.length; i++) {
      concatPrep.write(
        '[$i:v:0]setpts=PTS-STARTPTS,setsar=1,format=yuv420p[v$i];'
        '[$i:a:0]aresample=async=1:first_pts=0,asetpts=PTS-STARTPTS[a$i];',
      );
      concatInputs.write('[v$i][a$i]');
    }
    final concatFilter =
        '${concatPrep.toString()}$concatInputs'
        'concat=n=${segmentPaths.length}:v=1:a=1[cv][ca]';

    // bgmEndOffset → atrim end, otherwise atrim duration
    final bgmAtrimMix = bgmEndOffset != null
        ? 'atrim=end=${(bgmEndOffset.inMilliseconds / 1000.0).toStringAsFixed(3)},asetpts=PTS-STARTPTS'
        : 'atrim=duration=$durSec';
    final bgmDelay = bgmTimelineStart > Duration.zero
        ? ',adelay=${bgmTimelineStart.inMilliseconds}:all=1'
        : '';
    final bgmTail = '$bgmDelay,apad=whole_dur=$durSec,atrim=duration=$durSec';

    if (bgmPath != null && hasOriginalAudio) {
      // mix original audio + bgm
      final bgmAtrim = bgmAtrimMix;
      args.addAll([
        '-filter_complex',
        '$concatFilter;[cv]$vf[v];[ca]aresample=async=1:first_pts=0,apad=whole_dur=$durSec,atrim=duration=$durSec,asetpts=PTS-STARTPTS,volume=1.0[orig];[$bgmInputIndex:a]aloop=loop=-1:size=2e+09,$bgmAtrim$bgmTail,volume=0.4[bgm];[orig][bgm]amix=inputs=2:duration=first[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
      ]);
    } else if (bgmPath != null) {
      // bgm only, no original audio
      final bgmAtrim = bgmAtrimMix;
      args.addAll([
        '-filter_complex',
        '$concatFilter;[cv]$vf[v];[$bgmInputIndex:a]aloop=loop=-1:size=2e+09,$bgmAtrim$bgmTail[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
      ]);
    } else if (hasOriginalAudio) {
      // original audio only
      args.addAll([
        '-filter_complex',
        '$concatFilter;[cv]$vf[v];[ca]aresample=async=1:first_pts=0,apad=whole_dur=$durSec,atrim=duration=$durSec,asetpts=PTS-STARTPTS,volume=1.0[a]',
        '-map',
        '[v]',
        '-map',
        '[a]',
      ]);
    } else {
      // silent
      args.addAll([
        '-filter_complex',
        '$concatFilter;[cv]$vf[v]',
        '-map',
        '[v]',
        '-an',
      ]);
    }

    args.addAll([
      ...encoder.args,
      '-bf',
      '0',
      '-c:a',
      'aac',
      '-b:a',
      '192k',
      '-dn',
      '-pix_fmt',
      'yuv420p',
      '-fps_mode',
      'cfr',
      '-video_track_timescale',
      (outputFps.value * 1000).toString(),
      '-r',
      outputFps.value.toString(),
      '-movflags',
      '+faststart',
      '-avoid_negative_ts',
      'make_zero',
      '-t',
      durSec,
      '-y',
      output,
    ]);

    await _ffmpegWithEncoderFallback(
      args,
      encoder,
      workingDirectory: workingDirectory,
    );
  }

  Future<bool> _hasAudioStream(String input) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'error',
        '-select_streams',
        'a:0',
        '-show_entries',
        'stream=index',
        '-of',
        'csv=p=0',
        input,
      ]);
      if (result.exitCode != 0) return false;
      return (result.stdout as String).trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<Duration?> _probeMediaDuration(String input) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'error',
        '-show_entries',
        'format=duration',
        '-of',
        'default=noprint_wrappers=1:nokey=1',
        input,
      ]);
      if (result.exitCode != 0) return null;
      final seconds = double.tryParse((result.stdout as String).trim());
      if (seconds == null || seconds <= 0) return null;
      return Duration(milliseconds: (seconds * 1000).round());
    } catch (_) {
      return null;
    }
  }

  Future<void> _logSyncProbe(
    String label,
    String input,
    Duration expected,
  ) async {
    try {
      final formatDur = await _probeMediaDuration(input);
      final videoDur = await _probeStreamDuration(input, 'v:0');
      final audioDur = await _probeStreamDuration(input, 'a:0');
      String fmt(Duration? d) => d == null ? 'n/a' : '${d.inMilliseconds}ms';
      final formatDelta = formatDur == null
          ? 'n/a'
          : '${formatDur.inMilliseconds - expected.inMilliseconds}ms';
      final avDelta = videoDur == null || audioDur == null
          ? 'n/a'
          : '${audioDur.inMilliseconds - videoDur.inMilliseconds}ms';
      debugPrint(
        '[Renderer][sync] $label expected=${expected.inMilliseconds}ms '
        'format=${fmt(formatDur)} video=${fmt(videoDur)} audio=${fmt(audioDur)} '
        'formatDelta=$formatDelta audioMinusVideo=$avDelta file=$input',
      );
    } catch (e) {
      debugPrint('[Renderer][sync] probe failed for $label: $e');
    }
  }

  Future<Duration?> _probeStreamDuration(String input, String stream) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'error',
        '-select_streams',
        stream,
        '-show_entries',
        'stream=duration',
        '-of',
        'default=noprint_wrappers=1:nokey=1',
        input,
      ]);
      if (result.exitCode != 0) return null;
      final lines = (result.stdout as String)
          .split(RegExp(r'\r?\n'))
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && line != 'N/A');
      final seconds = lines
          .map(double.tryParse)
          .whereType<double>()
          .firstOrNull;
      if (seconds == null || seconds <= 0) return null;
      return Duration(milliseconds: (seconds * 1000).round());
    } catch (_) {
      return null;
    }
  }

  String? _buildGlobalSrt(EditPlan plan) {
    final buffer = StringBuffer();
    var idx = 1;
    var timeOffset = Duration.zero;

    for (final editClip in plan.clips) {
      // Photos have no audio/subtitles.
      if (editClip.analysis.item.type == MediaType.photo) {
        timeOffset += editClip.duration;
        continue;
      }

      final subs = editClip.analysis.subtitles;
      final clipStart = editClip.start;
      final clipEnd = clipStart + editClip.duration;

      debugPrint(
        '[SRT] clip=${editClip.analysis.item.name} timeOffset=${timeOffset.inMilliseconds}ms clipStart=${clipStart.inMilliseconds}ms clipEnd=${clipEnd.inMilliseconds}ms subs=${subs.length}',
      );

      for (final seg in subs) {
        if (!seg.enabled) continue;
        // Only include segments within the trimmed range
        if (seg.end <= clipStart || seg.start >= clipEnd) {
          debugPrint(
            '[SRT]   SKIP seg=${seg.start.inMilliseconds}~${seg.end.inMilliseconds}ms "${seg.text}"',
          );
          continue;
        }

        // Clamp globalStart so subtitles starting before clip trim don't bleed back.
        final rawGlobalStart = timeOffset + (seg.start - clipStart);
        final globalStart = rawGlobalStart < timeOffset
            ? timeOffset
            : rawGlobalStart;
        final rawEnd = timeOffset + (seg.end - clipStart);
        final globalEnd = rawEnd < timeOffset + editClip.duration
            ? rawEnd
            : timeOffset + editClip.duration;

        if (globalEnd <= globalStart) continue;

        debugPrint(
          '[SRT]   INCLUDE seg=${seg.start.inMilliseconds}~${seg.end.inMilliseconds}ms → global=${globalStart.inMilliseconds}~${globalEnd.inMilliseconds}ms "${seg.text}"',
        );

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

  String _fitFilter(
    VideoAspectRatio aspectRatio,
    RenderResolution resolution,
    RenderFitMode fitMode,
  ) {
    final width = resolution.widthFor(aspectRatio);
    final height = resolution.heightFor(aspectRatio);
    return switch (fitMode) {
      RenderFitMode.crop =>
        'scale=$width:$height:force_original_aspect_ratio=increase,crop=$width:$height',
      RenderFitMode.pad =>
        'scale=$width:$height:force_original_aspect_ratio=decrease,pad=$width:$height:(ow-iw)/2:(oh-ih)/2:black',
      RenderFitMode.blurBackground =>
        'split=2[base][fg];[base]scale=$width:$height:force_original_aspect_ratio=increase,crop=$width:$height,boxblur=24:1[bg];[fg]scale=$width:$height:force_original_aspect_ratio=decrease[front];[bg][front]overlay=(W-w)/2:(H-h)/2',
      RenderFitMode.smartCrop =>
        'scale=$width:$height:force_original_aspect_ratio=increase,crop=$width:$height:(in_w-out_w)/2:(in_h-out_h)/2',
    };
  }

  String _videoTimingFilter(String fps) {
    return 'fps=$fps,settb=AVTB,setpts=N/($fps*TB)';
  }

  String _frameAlignedSeconds(Duration duration, OutputFps outputFps) {
    final frames =
        (duration.inMicroseconds *
                outputFps.value /
                Duration.microsecondsPerSecond)
            .ceil();
    return (frames / outputFps.value).toStringAsFixed(3);
  }

  static const _libx264Encoder = _VideoEncoder('libx264', [
    '-c:v',
    'libx264',
    '-preset',
    'medium',
    '-crf',
    '20',
  ]);

  Future<_VideoEncoder> _probeEncoder() async {
    if (_encoder != null) return _encoder!;

    final candidates = Platform.isWindows
        ? const ['h264_nvenc', 'h264_qsv', 'h264_amf']
        : Platform.isMacOS
        ? const ['h264_videotoolbox']
        : const <String>[];

    final available = <String>{};
    try {
      final result = await Process.run('ffmpeg', ['-hide_banner', '-encoders']);
      if (result.exitCode == 0) {
        final output = '${result.stdout}\n${result.stderr}';
        for (final candidate in candidates) {
          if (output.contains(candidate)) available.add(candidate);
        }
      }
    } catch (_) {
      // Use software encoding if ffmpeg cannot be probed.
    }

    for (final candidate in candidates) {
      if (available.contains(candidate)) {
        _encoder = _encoderFor(candidate);
        return _encoder!;
      }
    }

    _encoder = _libx264Encoder;
    return _encoder!;
  }

  _VideoEncoder _encoderFor(String name) {
    return switch (name) {
      'h264_nvenc' => const _VideoEncoder('h264_nvenc', [
        '-c:v',
        'h264_nvenc',
        '-preset',
        'p4',
        '-cq',
        '20',
      ]),
      'h264_qsv' => const _VideoEncoder('h264_qsv', [
        '-c:v',
        'h264_qsv',
        '-global_quality',
        '20',
      ]),
      'h264_amf' => const _VideoEncoder('h264_amf', [
        '-c:v',
        'h264_amf',
        '-quality',
        'balanced',
        '-qp_i',
        '20',
        '-qp_p',
        '20',
      ]),
      'h264_videotoolbox' => const _VideoEncoder('h264_videotoolbox', [
        '-c:v',
        'h264_videotoolbox',
        '-q:v',
        '65',
      ]),
      _ => _libx264Encoder,
    };
  }

  List<String> _replaceEncoder(List<String> args, _VideoEncoder fallback) {
    final output = <String>[];
    const encoderOptions = {
      '-c:v',
      '-preset',
      '-crf',
      '-cq',
      '-global_quality',
      '-quality',
      '-qp_i',
      '-qp_p',
      '-q:v',
    };
    for (var i = 0; i < args.length; i++) {
      if (encoderOptions.contains(args[i])) {
        i++;
      } else {
        output.add(args[i]);
      }
    }

    final insertAt = output.indexOf('-c:a');
    if (insertAt >= 0) {
      output.insertAll(insertAt, fallback.args);
    } else {
      output.addAll(fallback.args);
    }
    return output;
  }

  Future<void> _ffmpegWithEncoderFallback(
    List<String> args,
    _VideoEncoder encoder, {
    String? workingDirectory,
  }) async {
    try {
      await _ffmpeg(args, workingDirectory: workingDirectory);
    } catch (_) {
      if (encoder.name == 'libx264') rethrow;
      await _ffmpeg(
        _replaceEncoder(args, _libx264Encoder),
        workingDirectory: workingDirectory,
      );
    }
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

  Future<void> _ffmpeg(List<String> args, {String? workingDirectory}) async {
    final result = await Process.run(
      'ffmpeg',
      args,
      workingDirectory: workingDirectory,
    );
    if (result.exitCode != 0) {
      throw Exception('FFmpeg error: ${result.stderr}');
    }
  }
}
