import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../models/clip_analysis.dart';

class WhisperTranscriber {
  static const _candidates = <List<String>>[
    ['faster-whisper'],
    ['whisper'],
    ['python', '-m', 'whisper'],
  ];

  List<String>? _availableCmd;
  bool _hasCuda = false;

  bool get _isFasterWhisper =>
      _availableCmd?.first == 'faster-whisper' ||
      (_availableCmd?.length == 2 && _availableCmd![1].endsWith('faster_whisper_cli.py'));

  Future<String?> _findWrapperScript() async {
    // Look for bundled faster_whisper_cli.py next to the executable
    final exeDir = p.dirname(Platform.resolvedExecutable);
    final candidates = [
      p.join(exeDir, 'assets', 'faster_whisper_cli.py'),
      p.join(exeDir, 'data', 'flutter_assets', 'assets', 'faster_whisper_cli.py'),
      'assets/faster_whisper_cli.py',
    ];
    for (final path in candidates) {
      if (File(path).existsSync()) return path;
    }
    return null;
  }

  Future<bool> isAvailable() async {
    if (_availableCmd != null) return true;

    // Prefer faster-whisper via bundled Python wrapper
    final wrapperPath = await _findWrapperScript();
    debugPrint('[Whisper] wrapperPath=$wrapperPath');
    if (wrapperPath != null) {
      try {
        final result = await Process.run('python', [wrapperPath, '--help']);
        debugPrint('[Whisper] wrapper exitCode=${result.exitCode} stderr=${result.stderr}');
        if (result.exitCode == 0 || result.exitCode == 1 || result.exitCode == 2) {
          _availableCmd = ['python', wrapperPath];
          _hasCuda = await _checkCuda();
          debugPrint('[Whisper] using wrapper: $wrapperPath hasCuda=$_hasCuda');
          return true;
        }
      } catch (e) {
        debugPrint('[Whisper] wrapper error: $e');
      }
    }

    for (final candidate in _candidates) {
      try {
        final result = await Process.run(candidate.first, [
          ...candidate.skip(1),
          '--help',
        ]);
        debugPrint('[Whisper] candidate=$candidate exitCode=${result.exitCode}');
        if (result.exitCode == 0 || result.exitCode == 1 || result.exitCode == 2) {
          _availableCmd = candidate;
          _hasCuda = await _checkCuda();
          debugPrint('[Whisper] using candidate=$candidate hasCuda=$_hasCuda');
          return true;
        }
      } catch (e) {
        debugPrint('[Whisper] candidate=$candidate error: $e');
      }
    }
    debugPrint('[Whisper] no whisper found, returning false');
    return false;
  }

  Future<List<SubtitleSegment>> transcribe(
    String videoPath, {
    String language = 'ko',
    String model = 'base',
    double noSpeechThreshold = 0.8,
    double temperature = 0.0,
    double compressionRatioThreshold = 2.4,
    bool vadFilter = true,
    double silenceDb = -25.0,
    void Function(double)? onProgress,
  }) async {
    final cmd = _availableCmd;
    if (cmd == null) return [];

    final tmpBase = await getTemporaryDirectory();
    final outDir = p.join(tmpBase.path, 'whisper_out');
    await Directory(outDir).create(recursive: true);

    final baseName = p.basenameWithoutExtension(videoPath);
    final wavPath = p.join(outDir, '$baseName.wav');

    // Extract mono 16kHz audio
    final ffmpegResult = await Process.run('ffmpeg', [
      '-y', '-i', videoPath,
      '-ar', '16000', '-ac', '1', '-c:a', 'pcm_s16le',
      wavPath,
    ]);
    if (ffmpegResult.exitCode != 0) return [];
    onProgress?.call(0.2);

    // Detect speech segments and build trimmed audio
    final speechSegments = await _detectSpeechSegments(wavPath, silenceDb: silenceDb);
    String whisperInput = wavPath;
    String? trimmedWavPath;
    if (speechSegments != null && speechSegments.isNotEmpty) {
      trimmedWavPath = p.join(outDir, '${baseName}_trimmed.wav');
      final ok = await _buildTrimmedAudio(wavPath, speechSegments, trimmedWavPath);
      if (ok) whisperInput = trimmedWavPath;
    }
    onProgress?.call(0.4);

    final srtBaseName = p.basenameWithoutExtension(whisperInput);
    final args = _buildArgs(whisperInput, language, outDir,
        model: model,
        noSpeechThreshold: noSpeechThreshold,
        temperature: temperature,
        compressionRatioThreshold: compressionRatioThreshold,
        vadFilter: vadFilter);
    final result = await Process.run(cmd.first, [...cmd.skip(1), ...args]);

    List<SubtitleSegment> segments = [];
    if (result.exitCode == 0) {
      final srtPath = p.join(outDir, '$srtBaseName.srt');
      final srtFile = File(srtPath);
      if (srtFile.existsSync()) {
        final srtContent = await srtFile.readAsString();
        final rawSegments = _parseSrt(srtContent);
        // Remap timestamps if we used trimmed audio
        segments = (speechSegments != null && trimmedWavPath != null)
            ? _remapTimestamps(rawSegments, speechSegments)
            : rawSegments;
        await srtFile.delete().catchError((_) => srtFile);
      }
      onProgress?.call(1.0);
    } else if (_isFasterWhisper) {
      // CUDA may have OOM'd — retry on CPU
      onProgress?.call(0.6);
      final cpuArgs = _buildArgs(whisperInput, language, outDir,
          model: model,
          noSpeechThreshold: noSpeechThreshold,
          temperature: temperature,
          compressionRatioThreshold: compressionRatioThreshold,
          vadFilter: vadFilter,
          forceCpu: true);
      final cpuResult = await Process.run(cmd.first, [...cmd.skip(1), ...cpuArgs]);
      if (cpuResult.exitCode == 0) {
        final srtPath = p.join(outDir, '$srtBaseName.srt');
        final srtFile = File(srtPath);
        if (srtFile.existsSync()) {
          final srtContent = await srtFile.readAsString();
          final rawSegments = _parseSrt(srtContent);
          segments = (speechSegments != null && trimmedWavPath != null)
              ? _remapTimestamps(rawSegments, speechSegments)
              : rawSegments;
          await srtFile.delete().catchError((_) => srtFile);
        }
      }
      onProgress?.call(1.0);
    }

    await File(wavPath).delete().catchError((_) => File(wavPath));
    if (trimmedWavPath != null) {
      await File(trimmedWavPath).delete().catchError((_) => File(trimmedWavPath!));
    }

    return segments;
  }

  List<String> _buildArgs(
    String audioPath,
    String language,
    String outDir, {
    String model = 'base',
    double noSpeechThreshold = 0.8,
    double temperature = 0.0,
    double compressionRatioThreshold = 2.4,
    bool vadFilter = true,
    bool forceCpu = false,
  }) {
    final tempStr = temperature.toStringAsFixed(2);
    final noSpeechStr = noSpeechThreshold.toStringAsFixed(2);
    final compStr = compressionRatioThreshold.toStringAsFixed(1);
    if (_isFasterWhisper) {
      return [
        audioPath,
        if (language != 'auto') ...['--language', language],
        '--model', model,
        '--output_format', 'srt',
        '--output_dir', outDir,
        '--temperature', tempStr,
        '--no_speech_threshold', noSpeechStr,
        '--compression_ratio_threshold', compStr,
        '--condition_on_previous_text', 'False',
        '--vad_filter', vadFilter ? 'True' : 'False',
        if (forceCpu) ...['--device', 'cpu'] else ...['--device', 'cuda', '--compute_type', 'int8'],
      ];
    }
    // openai-whisper
    return [
      audioPath,
      if (language != 'auto') ...['--language', language],
      '--model', model,
      '--output_format', 'srt',
      '--output_dir', outDir,
      '--temperature', tempStr,
      '--no_speech_threshold', noSpeechStr,
      '--compression_ratio_threshold', compStr,
      '--condition_on_previous_text', 'False',
      if (!forceCpu) ...['--device', 'cuda'],
    ];
  }

  Future<bool> _checkCuda() async {
    final result = await Process.run('python', [
      '-c', 'import torch; print(torch.cuda.is_available())',
    ]);
    return result.exitCode == 0 && result.stdout.toString().trim() == 'True';
  }

  Future<List<(double, double)>?> _detectSpeechSegments(String wavPath, {double silenceDb = -25.0}) async {
    final dbStr = silenceDb.toStringAsFixed(0);
    final result = await Process.run('ffmpeg', [
      '-i', wavPath,
      '-af', 'silencedetect=noise=${dbStr}dB:duration=0.5',
      '-f', 'null', '-',
    ], stdoutEncoding: const SystemEncoding(), stderrEncoding: const SystemEncoding());

    final output = '${result.stdout}\n${result.stderr}';
    final silences = _parseSilences(output);
    if (silences == null) return null;

    // Get total duration
    final durationMatch = RegExp(r'Duration:\s*(\d+):(\d+):([\d.]+)').firstMatch(output);
    if (durationMatch == null) return null;
    final totalSec = int.parse(durationMatch.group(1)!) * 3600 +
        int.parse(durationMatch.group(2)!) * 60 +
        double.parse(durationMatch.group(3)!);

    return _silencesToSpeech(silences, totalSec);
  }

  List<(double, double)>? _parseSilences(String output) {
    final startRe = RegExp(r'silence_start:\s*([\d.]+)');
    final endRe = RegExp(r'silence_end:\s*([\d.]+)');

    final starts = startRe.allMatches(output).map((m) => double.parse(m.group(1)!)).toList();
    final ends = endRe.allMatches(output).map((m) => double.parse(m.group(1)!)).toList();

    if (starts.isEmpty) return [];

    final silences = <(double, double)>[];
    for (var i = 0; i < starts.length; i++) {
      final end = i < ends.length ? ends[i] : double.infinity;
      silences.add((starts[i], end));
    }
    return silences;
  }

  List<(double, double)> _silencesToSpeech(
    List<(double, double)> silences,
    double totalSec,
  ) {
    final speech = <(double, double)>[];
    var cursor = 0.0;

    for (final (silStart, silEnd) in silences) {
      if (silStart > cursor + 0.05) {
        speech.add((cursor, silStart));
      }
      cursor = silEnd == double.infinity ? totalSec : silEnd;
    }
    if (cursor < totalSec - 0.05) {
      speech.add((cursor, totalSec));
    }
    return speech;
  }

  Future<bool> _buildTrimmedAudio(
    String wavPath,
    List<(double, double)> segments,
    String outPath,
  ) async {
    if (segments.isEmpty) return false;

    // Build ffmpeg filter: concat speech segments
    final filterParts = <String>[];
    for (var i = 0; i < segments.length; i++) {
      final (start, end) = segments[i];
      filterParts.add('atrim=start=${start.toStringAsFixed(3)}:end=${end.toStringAsFixed(3)},asetpts=PTS-STARTPTS[s$i]');
    }
    final labels = List.generate(segments.length, (i) => '[s$i]').join('');
    final filter = '${filterParts.asMap().entries.map((e) => '[0:a]${e.value}').join(';')};${labels}concat=n=${segments.length}:v=0:a=1[out]';

    final result = await Process.run('ffmpeg', [
      '-y', '-i', wavPath,
      '-filter_complex', filter,
      '-map', '[out]',
      '-c:a', 'pcm_s16le',
      outPath,
    ]);
    return result.exitCode == 0;
  }

  /// Remap whisper timestamps (from trimmed audio) back to original timeline.
  List<SubtitleSegment> _remapTimestamps(
    List<SubtitleSegment> segments,
    List<(double, double)> speechSegments,
  ) {
    // Build cumulative trimmed→original offset map
    final mapped = <SubtitleSegment>[];

    for (final seg in segments) {
      final startSec = seg.start.inMilliseconds / 1000.0;
      final endSec = seg.end.inMilliseconds / 1000.0;

      final origStart = _trimmedToOriginal(startSec, speechSegments);
      final origEnd = _trimmedToOriginal(endSec, speechSegments);

      if (origStart == null || origEnd == null) continue;
      mapped.add(SubtitleSegment(
        start: Duration(milliseconds: (origStart * 1000).round()),
        end: Duration(milliseconds: (origEnd * 1000).round()),
        text: seg.text,
      ));
    }
    return mapped;
  }

  double? _trimmedToOriginal(double trimmedSec, List<(double, double)> speechSegs) {
    var accumulated = 0.0;
    for (final (origStart, origEnd) in speechSegs) {
      final segLen = origEnd - origStart;
      if (trimmedSec <= accumulated + segLen) {
        return origStart + (trimmedSec - accumulated);
      }
      accumulated += segLen;
    }
    return null;
  }

  List<SubtitleSegment> _parseSrt(String content) {
    final segments = <SubtitleSegment>[];
    final blocks = content.trim().split(RegExp(r'\n\s*\n'));
    for (final block in blocks) {
      final lines = block.trim().split('\n');
      if (lines.length < 2) continue;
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
      if (_isRepetitiveHallucination(text)) continue;

      segments.add(SubtitleSegment(start: start, end: end, text: text));
    }
    return segments;
  }

  /// Returns true if text is a repetition hallucination (e.g. "한 번 한 번 한 번...")
  bool _isRepetitiveHallucination(String text) {
    final words = text.split(RegExp(r'\s+'));
    if (words.length < 6) return false;
    // Check if any 1-3 word phrase repeats more than 5 times
    for (var len = 1; len <= 3; len++) {
      if (words.length < len * 6) continue;
      final phrase = words.sublist(0, len).join(' ');
      var count = 0;
      for (var i = 0; i + len <= words.length; i += len) {
        if (words.sublist(i, i + len).join(' ') == phrase) {
          count++;
        } else {
          break;
        }
      }
      if (count >= 5) return true;
    }
    return false;
  }

  Duration? _parseSrtTime(String s) {
    final match = RegExp(r'(\d+):(\d+):(\d+)[,.](\d+)').firstMatch(s);
    if (match == null) return null;
    return Duration(
      hours: int.parse(match.group(1)!),
      minutes: int.parse(match.group(2)!),
      seconds: int.parse(match.group(3)!),
      milliseconds: int.parse(match.group(4)!.padRight(3, '0').substring(0, 3)),
    );
  }
}
