import 'ffmpeg_runner.dart';

class AudioAnalyzer {
  /// Returns the timestamp of peak audio energy in a video file.
  Future<Duration?> detectHighlight(String videoPath) async {
    final cmd = '-i "$videoPath" '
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
    final rmsValues =
        rmsRe.allMatches(logs).map((m) => m.group(1)!).toList();

    if (times.isEmpty || rmsValues.isEmpty) return null;

    double bestRms = double.negativeInfinity;
    int bestIdx = 0;
    final count =
        times.length < rmsValues.length ? times.length : rmsValues.length;

    for (var i = 0; i < count; i++) {
      final raw = rmsValues[i];
      if (raw.contains('inf')) continue;
      final rms = double.tryParse(raw);
      if (rms != null && rms > bestRms) {
        bestRms = rms;
        bestIdx = i;
      }
    }

    if (bestRms == double.negativeInfinity) return null;
    final secs = double.tryParse(times[bestIdx]);
    if (secs == null) return null;
    return Duration(milliseconds: (secs * 1000).round());
  }
}
