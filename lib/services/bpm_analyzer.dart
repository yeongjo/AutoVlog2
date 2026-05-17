import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'ffmpeg_runner.dart';

class BpmAnalyzer {
  /// BGM 파일에서 BPM 추출. 실패 시 null.
  Future<double?> analyze(
    String audioPath, {
    Duration startOffset = Duration.zero,
  }) async {
    final tmp = await getTemporaryDirectory();
    final outPath = '${tmp.path}/bpm_pcm_${DateTime.now().millisecondsSinceEpoch}.wav';
    try {
      final ss = (startOffset.inMilliseconds / 1000.0).toStringAsFixed(3);
      // 모노 11025Hz WAV 60초 추출 (BPM 탐지에 충분)
      final cmd = '-y -ss $ss -t 60 -i "$audioPath" -ac 1 -ar 11025 "$outPath"';
      await runFfmpeg(cmd);

      final file = File(outPath);
      if (!file.existsSync()) return null;
      final bytes = await file.readAsBytes();
      // WAV 헤더 44바이트 스킵
      if (bytes.length < 44 + 11025 * 2) return null;
      final pcm = bytes.sublist(44);
      return _detectBpm(pcm, 11025);
    } finally {
      final f = File(outPath);
      if (f.existsSync()) f.deleteSync();
    }
  }

  double? _detectBpm(Uint8List pcm, int sampleRate) {
    final numSamples = pcm.length ~/ 2;
    final bd = pcm.buffer.asByteData();

    // 10ms 윈도우로 에너지 계산
    final windowSize = (sampleRate * 0.01).round();
    final hopSize = (windowSize / 2).round();
    final numFrames = (numSamples - windowSize) ~/ hopSize;
    if (numFrames < 100) return null;

    final energy = Float64List(numFrames);
    for (var i = 0; i < numFrames; i++) {
      var sum = 0.0;
      final offset = i * hopSize;
      for (var j = 0; j < windowSize; j++) {
        final idx = (offset + j) * 2;
        if (idx + 1 >= pcm.length) break;
        var val = bd.getInt16(idx, Endian.little);
        final s = val / 32768.0;
        sum += s * s;
      }
      energy[i] = math.sqrt(sum / windowSize);
    }

    // 양수 에너지 차이 = onset strength
    final onset = Float64List(numFrames);
    for (var i = 1; i < numFrames; i++) {
      onset[i] = math.max(0.0, energy[i] - energy[i - 1]);
    }

    // 자기상관으로 BPM 60~200 범위 탐색
    final hopSecs = hopSize / sampleRate;
    final minLag = (60.0 / 200 / hopSecs).round();
    final maxLag = (60.0 / 60 / hopSecs).round();

    double bestCorr = -1;
    int bestLag = minLag;
    for (var lag = minLag; lag <= maxLag; lag++) {
      var corr = 0.0;
      final limit = numFrames - lag;
      for (var i = 0; i < limit; i++) {
        corr += onset[i] * onset[i + lag];
      }
      corr /= limit;
      if (corr > bestCorr) {
        bestCorr = corr;
        bestLag = lag;
      }
    }

    final bpm = 60.0 / (bestLag * hopSecs);
    // 배음 보정: 너무 빠르면 절반으로
    if (bpm > 180) return bpm / 2;
    // 너무 느리면 두 배로
    if (bpm < 70) return bpm * 2;
    return bpm;
  }
}
