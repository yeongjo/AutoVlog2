import 'ffmpeg_runner.dart';

class MotionAnalyzer {
  /// Returns motion 0.0 (static) ~ 1.0 (high motion) and shake
  /// 0.0 (stable) ~ 1.0 (unstable jitter).
  /// Uses ffmpeg scdet filter on a 320px-wide downscaled stream for speed.
  Future<MotionAnalysis> analyze(String videoPath) async {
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

  double _sqrt(double value) {
    var x = value;
    var last = 0.0;
    while ((x - last).abs() > 0.000001) {
      last = x;
      x = (x + value / x) / 2;
    }
    return x;
  }
}

class MotionAnalysis {
  final double motionScore;
  final double shakeScore;

  const MotionAnalysis({required this.motionScore, required this.shakeScore});
}
