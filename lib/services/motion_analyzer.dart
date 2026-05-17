import 'dart:io';
import 'dart:math' as math;

import 'ffmpeg_runner.dart';

class MotionAnalyzer {
  /// Returns motion 0.0 (static) ~ 1.0 (high motion) and shake
  /// 0.0 (stable) ~ 1.0 (unstable jitter).
  /// Tries ffmpeg vidstabdetect first, then falls back to scdet if unavailable.
  Future<MotionAnalysis> analyze(String videoPath) async {
    final vidstab = await _analyzeWithVidstab(videoPath);
    if (vidstab != null) return vidstab;
    return _analyzeWithScdet(videoPath);
  }

  Future<MotionAnalysis?> _analyzeWithVidstab(String videoPath) async {
    final tempDir = await Directory.systemTemp.createTemp('autovlog_motion_');
    final transformFile = File(
      '${tempDir.path}${Platform.pathSeparator}motion.trf',
    );
    try {
      final transformPath = _ffmpegFilterPath(transformFile.path);
      await runFfmpeg(
        '-i "$videoPath" -vf "scale=320:-2,vidstabdetect=shakiness=10:accuracy=15:stepsize=6:mincontrast=0.25:result=$transformPath" -f null -',
      );

      if (!await transformFile.exists()) return null;
      final content = await transformFile.readAsString();
      final localMotions = _parseLocalMotions(content);
      if (localMotions.length < 2) return null;

      final magnitudes = localMotions.map((m) => m.magnitude).toList();
      final angles = localMotions.map((m) => m.angle.abs()).toList();
      final magnitudeMedian = _median(magnitudes);
      final magnitudeStddev = _stddev(magnitudes);
      final angleStddev = _stddev(angles);
      final jitterRatio =
          localMotions
              .where((m) => (m.magnitude - magnitudeMedian).abs() > 4.0)
              .length /
          localMotions.length;

      // Smooth pans have sustained magnitude but low frame-to-frame variance.
      // Handheld shake shows high translational/rotational variance and spikes.
      final motionScore = (_percentile(magnitudes, 0.85) / 18.0).clamp(
        0.0,
        1.0,
      );
      final shakeScore =
          (magnitudeStddev / 8.0 * 0.50 +
                  angleStddev / 0.08 * 0.25 +
                  jitterRatio * 0.25)
              .clamp(0.0, 1.0);

      return MotionAnalysis(motionScore: motionScore, shakeScore: shakeScore);
    } catch (_) {
      return null;
    } finally {
      try {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup only.
      }
    }
  }

  Future<MotionAnalysis> _analyzeWithScdet(String videoPath) async {
    final output = await runFfmpeg(
      '-i "$videoPath" -vf "scale=320:-2,scdet=threshold=10" -f null -',
    );

    final scores = <double>[];
    for (final line in output.split('\n')) {
      // scdet prints: lavfi.scd.score=0.123456
      final match = RegExp(r'lavfi\.scd\.score=(\d+\.?\d*)').firstMatch(line);
      if (match != null) {
        final v = double.tryParse(match.group(1)!);
        if (v != null) {
          scores.add(v);
        }
      }
    }

    if (scores.isEmpty) {
      return const MotionAnalysis(motionScore: 0.0, shakeScore: 0.0);
    }

    // Average scene change score, normalized from 0-100 range to 0-1
    final avg = scores.reduce((a, b) => a + b) / scores.length;
    final sorted = [...scores]..sort();
    final median = sorted[sorted.length ~/ 2];
    final variance =
        scores
            .map((s) {
              final d = s - avg;
              return d * d;
            })
            .reduce((a, b) => a + b) /
        scores.length;
    final stddev = variance <= 0 ? 0.0 : _sqrt(variance);

    final motionScore = (avg / 35.0).clamp(0.0, 1.0);
    final jitter = ((stddev / 25.0) + ((avg - median).abs() / 30.0)) / 2.0;
    final spikeRatio =
        scores.where((s) => s > median + 20).length / scores.length;
    final shakeScore = (jitter * 0.7 + spikeRatio * 0.3).clamp(0.0, 1.0);

    return MotionAnalysis(motionScore: motionScore, shakeScore: shakeScore);
  }

  List<_LocalMotion> _parseLocalMotions(String content) {
    final motions = <_LocalMotion>[];
    for (final line in content.split('\n')) {
      if (!line.contains('LM')) continue;
      final nums = RegExp(
        r'-?\d+(?:\.\d+)?',
      ).allMatches(line).map((m) => double.parse(m.group(0)!)).toList();
      if (nums.length < 7) continue;

      // vidstab stores local motion records as numeric tuples. The last fields
      // are the measured translation, with an optional rotation/confidence near
      // the tail depending on the linked vidstab version.
      final dx = nums[nums.length - 2];
      final dy = nums[nums.length - 1];
      final angle = nums.length >= 8 ? nums[nums.length - 3] : 0.0;
      motions.add(_LocalMotion(dx: dx, dy: dy, angle: angle));
    }
    return motions;
  }

  String _ffmpegFilterPath(String path) {
    final normalized = path.replaceAll(r'\', '/');
    return normalized.replaceFirstMapped(
      RegExp(r'^([A-Za-z]):'),
      (match) => '${match.group(1)}\\:',
    );
  }

  double _sqrt(double value) {
    if (value <= 0) return 0.0;
    var x = value;
    var last = 0.0;
    while ((x - last).abs() > 0.000001) {
      last = x;
      x = (x + value / x) / 2;
    }
    return x;
  }

  double _median(List<double> values) => _percentile(values, 0.5);

  double _percentile(List<double> values, double p) {
    if (values.isEmpty) return 0.0;
    final sorted = [...values]..sort();
    final idx = ((sorted.length - 1) * p).round().clamp(0, sorted.length - 1);
    return sorted[idx];
  }

  double _stddev(List<double> values) {
    if (values.length < 2) return 0.0;
    final avg = values.reduce((a, b) => a + b) / values.length;
    final variance =
        values
            .map((v) {
              final d = v - avg;
              return d * d;
            })
            .reduce((a, b) => a + b) /
        values.length;
    return _sqrt(variance);
  }
}

class MotionAnalysis {
  final double motionScore;
  final double shakeScore;

  const MotionAnalysis({required this.motionScore, required this.shakeScore});
}

class _LocalMotion {
  final double dx;
  final double dy;
  final double angle;

  const _LocalMotion({required this.dx, required this.dy, required this.angle});

  double get magnitude => math.sqrt(dx * dx + dy * dy);
}
