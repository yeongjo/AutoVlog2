import 'dart:io';
import 'dart:math' as math;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class FrameExtractor {
  Future<Duration?> getVideoDuration(String videoPath) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'quiet',
        '-print_format',
        'json',
        '-show_format',
        videoPath,
      ]);
      if (result.exitCode != 0) return null;

      final output = result.stdout as String;
      final match = RegExp(r'"duration"\s*:\s*"([0-9.]+)"').firstMatch(output);
      if (match == null) return null;

      final seconds = double.tryParse(match.group(1)!) ?? 0;
      if (seconds <= 0) return null;
      return Duration(milliseconds: (seconds * 1000).round());
    } catch (_) {
      return null;
    }
  }

  Future<String?> extractThumbnail(
    String videoPath, {
    double atSecond = 1.0,
  }) async {
    final tmp = await getTemporaryDirectory();
    final atMs = (atSecond * 1000).round();
    final outPath = p.join(tmp.path, 'thumb_${videoPath.hashCode}_$atMs.jpg');

    final result = await Process.run('ffmpeg', [
      '-ss',
      atSecond.toStringAsFixed(3),
      '-i',
      videoPath,
      '-vframes',
      '1',
      '-vf',
      'scale=-2:\'min(ih,1080)\'',
      '-q:v',
      '2',
      '-y',
      outPath,
    ]);

    if (result.exitCode != 0) return null;
    return File(outPath).exists().then((e) => e ? outPath : null);
  }

  Future<List<FrameSample>> extractSamples(
    String videoPath,
    Duration duration, {
    int maxSamples = 10,
    Duration minSampleGap = const Duration(seconds: 2),
  }) async {
    final offsets = await _sampleOffsets(
      videoPath,
      duration,
      minSampleGap: minSampleGap,
      maxSamples: maxSamples,
    );
    final samples = <FrameSample>[];

    for (final offset in offsets) {
      final second = offset.inMilliseconds / 1000.0;
      final path = await extractThumbnail(videoPath, atSecond: second);
      if (path == null) continue;
      samples.add(FrameSample(path: path, offset: offset));
    }

    return samples;
  }

  Future<List<Duration>> _sampleOffsets(
    String videoPath,
    Duration duration, {
    required Duration minSampleGap,
    required int maxSamples,
  }) async {
    final totalMs = duration.inMilliseconds;
    if (totalMs <= 0 || maxSamples <= 0) return const [];

    final gapMs = minSampleGap.inMilliseconds;
    final probes = await _probeFrames(videoPath, duration, minSampleGap);
    if (probes.isEmpty) return const [];

    final segments = <_QualitySegment>[];
    var start = probes.first.offset;
    var currentGood = probes.first.isGood;

    for (var i = 1; i < probes.length; i++) {
      final probe = probes[i];
      if (probe.isGood != currentGood) {
        segments.add(_QualitySegment(start, probes[i - 1].offset, currentGood));
        start = probe.offset;
        currentGood = probe.isGood;
      }
    }
    segments.add(_QualitySegment(start, probes.last.offset, currentGood));

    final goodSegments = segments.where((s) => s.isGood).toList();
    final sourceSegments = goodSegments.isNotEmpty ? goodSegments : segments;
    final rawOffsets = <int>[];

    for (final segment in sourceSegments) {
      final startMs = segment.start.inMilliseconds;
      final endMs = segment.end.inMilliseconds;
      final lengthMs = math.max(endMs - startMs, gapMs);
      final candidates = <int>[
        startMs,
        startMs + lengthMs ~/ 2,
        endMs,
      ].where((ms) => ms > 0 && ms < totalMs).toList()..sort();

      for (final candidate in candidates) {
        if (rawOffsets.every((offset) => (candidate - offset).abs() >= gapMs)) {
          rawOffsets.add(candidate);
        }
      }
    }

    rawOffsets.sort();
    if (rawOffsets.length <= maxSamples) {
      return rawOffsets.map((ms) => Duration(milliseconds: ms)).toList();
    }

    final selected = <int>[];
    final step = maxSamples == 1
        ? 0.0
        : (rawOffsets.length - 1) / (maxSamples - 1);
    for (var i = 0; i < maxSamples; i++) {
      selected.add(rawOffsets[(i * step).round()]);
    }

    return selected.toSet().map((ms) => Duration(milliseconds: ms)).toList()
      ..sort();
  }

  Future<List<_FrameProbe>> _probeFrames(
    String videoPath,
    Duration duration,
    Duration interval,
  ) async {
    final totalMs = duration.inMilliseconds;
    final stepMs = interval.inMilliseconds;
    final probes = <_FrameProbe>[];
    img.Image? previous;

    for (var ms = stepMs ~/ 2; ms < totalMs; ms += stepMs) {
      final path = await _extractProbeFrame(videoPath, ms / 1000.0);
      if (path == null) continue;

      final bytes = await File(path).readAsBytes();
      final frame = img.decodeImage(bytes);
      if (frame == null) continue;

      final resized = img.copyResize(frame, width: 96);
      final metrics = _qualityMetrics(resized, previous);
      probes.add(
        _FrameProbe(
          offset: Duration(milliseconds: ms),
          isGood: metrics.isGood,
        ),
      );
      previous = resized;
    }

    return probes;
  }

  Future<String?> _extractProbeFrame(String videoPath, double atSecond) async {
    final tmp = await getTemporaryDirectory();
    final atMs = (atSecond * 1000).round();
    final outPath = p.join(tmp.path, 'probe_${videoPath.hashCode}_$atMs.jpg');

    final result = await Process.run('ffmpeg', [
      '-ss',
      atSecond.toStringAsFixed(3),
      '-i',
      videoPath,
      '-vf',
      'scale=96:-1',
      '-vframes',
      '1',
      '-q:v',
      '5',
      '-y',
      outPath,
    ]);

    if (result.exitCode != 0) return null;
    return File(outPath).exists().then((exists) => exists ? outPath : null);
  }

  _FrameMetrics _qualityMetrics(img.Image frame, img.Image? previous) {
    var brightnessSum = 0.0;
    var edgeSum = 0.0;
    var motionSum = 0.0;
    var motionCount = 0;

    for (var y = 1; y < frame.height - 1; y++) {
      for (var x = 1; x < frame.width - 1; x++) {
        final center = _luma(frame.getPixel(x, y));
        brightnessSum += center;
        edgeSum += (center - _luma(frame.getPixel(x - 1, y))).abs();
        edgeSum += (center - _luma(frame.getPixel(x, y - 1))).abs();

        if (previous != null && x < previous.width && y < previous.height) {
          motionSum += (center - _luma(previous.getPixel(x, y))).abs();
          motionCount++;
        }
      }
    }

    final pixelCount = math.max(1, (frame.width - 2) * (frame.height - 2));
    final brightness = brightnessSum / pixelCount;
    final sharpness = edgeSum / (pixelCount * 2);
    final motion = motionCount == 0 ? 0.0 : motionSum / motionCount;
    final isGood =
        brightness >= 35 && brightness <= 225 && sharpness >= 5 && motion <= 45;

    return _FrameMetrics(isGood: isGood);
  }

  double _luma(img.Pixel pixel) {
    return 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
  }
}

class FrameSample {
  final String path;
  final Duration offset;

  const FrameSample({required this.path, required this.offset});
}

class _FrameProbe {
  final Duration offset;
  final bool isGood;

  const _FrameProbe({required this.offset, required this.isGood});
}

class _QualitySegment {
  final Duration start;
  final Duration end;
  final bool isGood;

  const _QualitySegment(this.start, this.end, this.isGood);
}

class _FrameMetrics {
  final bool isGood;

  const _FrameMetrics({required this.isGood});
}
