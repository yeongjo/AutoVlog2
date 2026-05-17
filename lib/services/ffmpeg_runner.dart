import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';

/// Runs an ffmpeg command and returns combined stdout+stderr.
/// Android/iOS → ffmpeg_kit; Desktop → bundled or PATH ffmpeg process.
Future<String> runFfmpeg(String args) async {
  if (Platform.isAndroid || Platform.isIOS) {
    final session = await FFmpegKit.execute(args);
    return await session.getAllLogsAsString() ?? '';
  }
  return _runProcess(args);
}

Future<String> _runProcess(String args) async {
  final exe = _exePath();
  final result = await Process.run(
    exe,
    _splitArgs(args),
    runInShell: false,
    stdoutEncoding: const SystemEncoding(),
    stderrEncoding: const SystemEncoding(),
  );
  return '${result.stdout}\n${result.stderr}';
}

String _exePath() {
  final name = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
  final bundled = p.join(p.dirname(Platform.resolvedExecutable), name);
  if (File(bundled).existsSync()) return bundled;
  return 'ffmpeg';
}

List<String> _splitArgs(String args) {
  final result = <String>[];
  final buf = StringBuffer();
  var inQuote = false;
  for (final c in args.split('')) {
    if (c == '"') {
      inQuote = !inQuote;
    } else if (c == ' ' && !inQuote) {
      if (buf.isNotEmpty) {
        result.add(buf.toString());
        buf.clear();
      }
    } else {
      buf.write(c);
    }
  }
  if (buf.isNotEmpty) result.add(buf.toString());
  return result;
}
