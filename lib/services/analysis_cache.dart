import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/clip_analysis.dart';

class AnalysisCache {
  static const analyzerVersion = 'analysis-v1';

  Future<ClipAnalysis?> read(
    MediaItem item, {
    required List<Duration> sampleOffsets,
  }) async {
    try {
      final file = await _cacheFile(item, sampleOffsets: sampleOffsets);
      if (!await file.exists()) return null;

      final json = jsonDecode(await file.readAsString());
      if (json is! Map<String, dynamic>) return null;
      if (json['cache_key'] != await cacheKey(item, sampleOffsets)) return null;

      final value = json['analysis'];
      if (value is! Map<String, dynamic>) return null;
      return ClipAnalysis.fromJson(value, item);
    } catch (_) {
      return null;
    }
  }

  Future<void> write(
    ClipAnalysis analysis, {
    required List<Duration> sampleOffsets,
  }) async {
    try {
      final file = await _cacheFile(
        analysis.item,
        sampleOffsets: sampleOffsets,
      );
      await file.parent.create(recursive: true);
      final payload = {
        'cache_key': await cacheKey(analysis.item, sampleOffsets),
        'analyzer_version': analyzerVersion,
        'analysis': analysis.toJson(),
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (_) {
      // Cache failures must never fail the editing pipeline.
    }
  }

  Future<String> cacheKey(MediaItem item, List<Duration> sampleOffsets) async {
    final stat = await File(item.path).stat();
    final offsets = sampleOffsets.map((d) => d.inMilliseconds).join(',');
    return [
      analyzerVersion,
      item.path,
      stat.modified.millisecondsSinceEpoch,
      stat.size,
      offsets,
    ].join('|');
  }

  Future<File> _cacheFile(
    MediaItem item, {
    required List<Duration> sampleOffsets,
  }) async {
    final dir = await getApplicationSupportDirectory();
    final key = await cacheKey(item, sampleOffsets);
    final name = _fnv1a64(key).toRadixString(16);
    return File(p.join(dir.path, 'analysis_cache', '$name.json'));
  }

  int _fnv1a64(String value) {
    var hash = 0xcbf29ce484222325;
    for (final byte in utf8.encode(value)) {
      hash ^= byte;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return hash;
  }
}
