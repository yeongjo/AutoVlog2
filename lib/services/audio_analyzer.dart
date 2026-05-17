import 'ffmpeg_runner.dart';

class AudioAnalyzer {
  /// Returns the timestamp of peak audio energy in a video file.
  Future<Duration?> detectHighlight(String videoPath) async {
    final cmd =
        '-i "$videoPath" '
        '-af "astats=metadata=1:reset=1,ametadata=print:key=lavfi.astats.Overall.RMS_level" '
        '-f null -';

    final logs = await runFfmpeg(cmd);
    return _peakTimestamp(logs);
  }

  Duration? _peakTimestamp(String logs) {
    final frameRe = RegExp(r'pts_time:(\d+(?:\.\d+)?)');
    final rmsRe = RegExp(
      r'lavfi\.astats\.Overall\.RMS_level=([-\d.]+(?:inf)?)',
    );

    final times = frameRe.allMatches(logs).map((m) => m.group(1)!).toList();
    final rmsValues = rmsRe.allMatches(logs).map((m) => m.group(1)!).toList();

    if (times.isEmpty || rmsValues.isEmpty) return null;

    final values = <_AudioPoint>[];
    final count = times.length < rmsValues.length
        ? times.length
        : rmsValues.length;

    for (var i = 0; i < count; i++) {
      final raw = rmsValues[i];
      if (raw.contains('inf')) continue;
      final rms = double.tryParse(raw);
      final secs = double.tryParse(times[i]);
      if (rms != null && secs != null) {
        values.add(
          _AudioPoint(Duration(milliseconds: (secs * 1000).round()), rms),
        );
      }
    }

    if (values.isEmpty) return null;

    double bestEnergy = double.negativeInfinity;
    int bestIdx = 0;

    for (var i = 0; i < values.length; i++) {
      final window = values.where((p) {
        final delta = (p.time - values[i].time).inMilliseconds.abs();
        return delta <= 750;
      }).toList();
      if (window.length < 2) continue;
      final avg =
          window.map((p) => p.rms).reduce((a, b) => a + b) / window.length;
      final peak = window.map((p) => p.rms).reduce((a, b) => a > b ? a : b);
      final transientPenalty = (peak - avg).clamp(0.0, 18.0) / 18.0;
      final energy = avg - transientPenalty * 6.0;
      if (energy > bestEnergy) {
        bestEnergy = energy;
        bestIdx = i;
      }
    }

    if (bestEnergy == double.negativeInfinity) return null;
    return values[bestIdx].time;
  }
}

class _AudioPoint {
  final Duration time;
  final double rms;

  const _AudioPoint(this.time, this.rms);
}
