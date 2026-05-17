import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:path_provider/path_provider.dart';
import 'ffmpeg_runner.dart';

class BeatAnalysis {
  final double bpm;
  final Duration beatOffset;
  final double confidence;
  final List<AudioEnergySegment> energySegments;

  const BeatAnalysis({
    required this.bpm,
    required this.beatOffset,
    required this.confidence,
    this.energySegments = const [],
  });

  Duration get beatDuration => Duration(milliseconds: (60000.0 / bpm).round());

  bool get isReliable => bpm.isFinite && bpm > 0 && confidence >= 0.08;
}

class AudioEnergySegment {
  final Duration start;
  final Duration duration;
  final double energy;

  const AudioEnergySegment({
    required this.start,
    required this.duration,
    required this.energy,
  });
}

class BpmAnalyzer {
  /// BGM 파일에서 beat grid 정보를 추출. 실패 시 null.
  Future<BeatAnalysis?> analyze(
    String audioPath, {
    Duration startOffset = Duration.zero,
  }) async {
    final tmp = await getTemporaryDirectory();
    final outPath =
        '${tmp.path}/bpm_pcm_${DateTime.now().millisecondsSinceEpoch}.wav';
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
      return _detectBeatGrid(pcm, 11025);
    } finally {
      final f = File(outPath);
      if (f.existsSync()) f.deleteSync();
    }
  }

  BeatAnalysis? _detectBeatGrid(Uint8List pcm, int sampleRate) {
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
    var corrSum = 0.0;
    var corrCount = 0;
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
      corrSum += corr;
      corrCount++;
    }

    var bpm = 60.0 / (bestLag * hopSecs);
    // 배음 보정: 너무 빠르면 절반으로
    if (bpm > 180) bpm /= 2;
    // 너무 느리면 두 배로
    if (bpm < 70) bpm *= 2;

    if (!bpm.isFinite || bpm <= 0) return null;

    final avgCorr = corrCount == 0 ? 0.0 : corrSum / corrCount;
    final confidence = bestCorr <= 0
        ? 0.0
        : (bestCorr / (avgCorr.abs() + bestCorr)).clamp(0.0, 1.0);
    final offsetFrame = _bestBeatOffset(onset, bestLag);
    final offset = Duration(
      milliseconds: (offsetFrame * hopSecs * 1000).round(),
    );

    return BeatAnalysis(
      bpm: bpm,
      beatOffset: offset,
      confidence: confidence,
      energySegments: _energySegments(energy, hopSecs),
    );
  }

  int _bestBeatOffset(Float64List onset, int lag) {
    var bestOffset = 0;
    var bestScore = double.negativeInfinity;
    for (var offset = 0; offset < lag; offset++) {
      var score = 0.0;
      for (var i = offset; i < onset.length; i += lag) {
        score += onset[i];
      }
      if (score > bestScore) {
        bestScore = score;
        bestOffset = offset;
      }
    }
    return bestOffset;
  }

  List<AudioEnergySegment> _energySegments(Float64List energy, double hopSecs) {
    if (energy.isEmpty) return const [];
    const windowSecs = 4.0;
    final windowFrames = math.max(1, (windowSecs / hopSecs).round());
    final segments = <AudioEnergySegment>[];
    for (var i = 0; i < energy.length; i += windowFrames) {
      final end = math.min(energy.length, i + windowFrames);
      var sum = 0.0;
      for (var j = i; j < end; j++) {
        sum += energy[j];
      }
      segments.add(
        AudioEnergySegment(
          start: Duration(milliseconds: (i * hopSecs * 1000).round()),
          duration: Duration(
            milliseconds: ((end - i) * hopSecs * 1000).round(),
          ),
          energy: sum / (end - i),
        ),
      );
    }
    if (segments.isEmpty) return segments;
    final maxEnergy = segments
        .map((s) => s.energy)
        .reduce((a, b) => a > b ? a : b);
    if (maxEnergy <= 0) return segments;
    return segments
        .map(
          (s) => AudioEnergySegment(
            start: s.start,
            duration: s.duration,
            energy: (s.energy / maxEnergy).clamp(0.0, 1.0),
          ),
        )
        .toList();
  }
}
