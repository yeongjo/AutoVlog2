import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/clip_analysis.dart';

class WhisperTranscriber {
  static const _candidates = <List<String>>[
    ['whisper'],
    ['faster-whisper'],
    ['python', '-m', 'whisper'],
  ];

  List<String>? _availableCmd;

  Future<bool> isAvailable() async {
    if (_availableCmd != null) return true;
    for (final candidate in _candidates) {
      try {
        final result = await Process.run(candidate.first, [
          ...candidate.skip(1),
          '--help',
        ]);
        if (result.exitCode == 0 || result.exitCode == 1) {
          _availableCmd = candidate;
          return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Transcribes [videoPath] and returns subtitle segments relative to clip start.
  Future<List<SubtitleSegment>> transcribe(
    String videoPath, {
    String language = 'ko',
  }) async {
    final cmd = _availableCmd;
    if (cmd == null) return [];

    final tmpBase = await getTemporaryDirectory();
    final outDir = p.join(tmpBase.path, 'whisper_out');
    await Directory(outDir).create(recursive: true);

    final wavPath = p.join(outDir, '${p.basenameWithoutExtension(videoPath)}.wav');

    // Extract mono 16kHz audio (Whisper's preferred input)
    final ffmpegResult = await Process.run('ffmpeg', [
      '-y', '-i', videoPath,
      '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le',
      wavPath,
    ]);
    if (ffmpegResult.exitCode != 0) return [];

    final args = [
      wavPath,
      if (language != 'auto') ...['--language', language],
      '--output_format', 'srt',
      '--output_dir', outDir,
      '--temperature', '0',              // 랜덤성 제거
      '--no_speech_threshold', '0.6',    // 무음 구간 필터링 (기본 0.6, 더 올릴 수도 있음)
      '--logprob_threshold', '-0.5',     // 확신 낮은 세그먼트 제거 (기본 -1.0)
      '--condition_on_previous_text', 'False', // 앞 문맥 환각 차단
    ];

    final result = await Process.run(cmd.first, [...cmd.skip(1), ...args]);
    if (result.exitCode != 0) return [];

    final srtPath = p.join(outDir, '${p.basenameWithoutExtension(wavPath)}.srt');
    final srtFile = File(srtPath);
    if (!srtFile.existsSync()) return [];

    final srtContent = await srtFile.readAsString();
    final segments = _parseSrt(srtContent);

    // Cleanup temp audio + srt
    await File(wavPath).delete().catchError((_) => File(wavPath));
    await srtFile.delete().catchError((_) => srtFile);

    return segments;
  }

  List<SubtitleSegment> _parseSrt(String content) {
    final segments = <SubtitleSegment>[];
    // Split on blank lines
    final blocks = content.trim().split(RegExp(r'\n\s*\n'));
    for (final block in blocks) {
      final lines = block.trim().split('\n');
      if (lines.length < 2) continue;
      // Find the timing line (contains -->)
      int timingIdx = -1;
      for (var i = 0; i < lines.length; i++) {
        if (lines[i].contains('-->')) {
          timingIdx = i;
          break;
        }
      }
      if (timingIdx < 0) continue;

      final timing = lines[timingIdx].split('-->');
      if (timing.length != 2) continue;

      final start = _parseSrtTime(timing[0].trim());
      final end = _parseSrtTime(timing[1].trim());
      if (start == null || end == null) continue;

      final text = lines.sublist(timingIdx + 1).join(' ').trim();
      if (text.isEmpty) continue;

      segments.add(SubtitleSegment(start: start, end: end, text: text));
    }
    return segments;
  }

  Duration? _parseSrtTime(String s) {
    // HH:MM:SS,mmm or HH:MM:SS.mmm
    final match = RegExp(
      r'(\d+):(\d+):(\d+)[,.](\d+)',
    ).firstMatch(s);
    if (match == null) return null;
    return Duration(
      hours: int.parse(match.group(1)!),
      minutes: int.parse(match.group(2)!),
      seconds: int.parse(match.group(3)!),
      milliseconds: int.parse(match.group(4)!.padRight(3, '0').substring(0, 3)),
    );
  }
}
