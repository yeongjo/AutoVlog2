import 'ffmpeg_runner.dart';

class MotionAnalyzer {
  /// Returns a motion score 0.0 (static) ~ 1.0 (high motion).
  /// Uses ffmpeg scdet filter on a 320px-wide downscaled stream for speed.
  Future<double> analyze(String videoPath) async {
    final output = await runFfmpeg(
      '-i "$videoPath" -vf "scale=320:-2,scdet=threshold=10" -f null -',
    );

    final scores = <double>[];
    for (final line in output.split('\n')) {
      // scdet prints: lavfi.scd.score=0.123456
      final match = RegExp(r'lavfi\.scd\.score=(\d+\.?\d*)').firstMatch(line);
      if (match != null) {
        final v = double.tryParse(match.group(1)!);
        if (v != null) scores.add(v);
      }
    }

    if (scores.isEmpty) return 0.0;

    // Average scene change score, normalized from 0-100 range to 0-1
    final avg = scores.reduce((a, b) => a + b) / scores.length;
    return (avg / 100.0).clamp(0.0, 1.0);
  }
}
