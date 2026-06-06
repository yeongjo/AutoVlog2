import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class CacheManager {
  static const int defaultMaxBytes = 20 * 1024 * 1024 * 1024;

  Future<Directory> rootDir() async {
    final dir = await getApplicationSupportDirectory();
    return Directory(p.join(dir.path, 'cache'));
  }

  Future<Directory> stabilizedDir() => _dir('stabilized');
  Future<Directory> transcriptsDir() => _dir('transcripts');
  Future<Directory> renderSegmentsDir() => _dir('render_segments');

  Future<File?> readFile(String namespace, String key, String extension) async {
    final file = await fileFor(namespace, key, extension);
    if (!await file.exists()) return null;
    await touch(file);
    return file;
  }

  Future<File> fileFor(String namespace, String key, String extension) async {
    final dir = await _dir(namespace);
    await dir.create(recursive: true);
    return File(p.join(dir.path, '${hashKey(key)}$extension'));
  }

  Future<void> touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } catch (_) {
      // Cache metadata updates must not interrupt the pipeline.
    }
  }

  Future<void> enforceLimit({int maxBytes = defaultMaxBytes}) async {
    final root = await rootDir();
    if (!await root.exists()) return;

    final files = <File>[];
    await for (final entity in root.list(recursive: true)) {
      if (entity is File) files.add(entity);
    }

    var total = 0;
    final entries = <({File file, int size, DateTime modified})>[];
    for (final file in files) {
      try {
        final stat = await file.stat();
        total += stat.size;
        entries.add((file: file, size: stat.size, modified: stat.modified));
      } catch (_) {}
    }

    if (total <= maxBytes) return;

    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in entries) {
      if (total <= maxBytes) break;
      try {
        await entry.file.delete();
        total -= entry.size;
      } catch (_) {}
    }
  }

  Future<int> clear({
    bool stabilized = false,
    bool transcripts = false,
    bool analysis = false,
    bool mediaItems = false,
    bool photoScores = false,
    bool renderSegments = false,
    bool tempRender = false,
    bool allGenerated = false,
  }) async {
    var bytes = 0;

    if (allGenerated || stabilized) {
      bytes += await _deleteDir(await stabilizedDir());
      final tmp = await getTemporaryDirectory();
      bytes += await _deleteTempFiles(
        tmp,
        (name) =>
            name.startsWith('stabilized_') ||
            name.startsWith('gf_in_') ||
            name.startsWith('vidstab_') ||
            name.startsWith('gf_probe_'),
      );
    }
    if (allGenerated || transcripts) {
      bytes += await _deleteDir(await transcriptsDir());
      final tmp = await getTemporaryDirectory();
      bytes += await _deleteDir(Directory(p.join(tmp.path, 'whisper_out')));
    }
    if (allGenerated || renderSegments) {
      bytes += await _deleteDir(await renderSegmentsDir());
    }
    if (allGenerated || tempRender) {
      final tmp = await getTemporaryDirectory();
      bytes += await _deleteDir(Directory(p.join(tmp.path, 'autovlog_render')));
    }
    if (allGenerated || analysis) {
      final appSupport = await getApplicationSupportDirectory();
      bytes += await _deleteDir(
        Directory(p.join(appSupport.path, 'analysis_cache')),
      );
    }
    if (allGenerated || mediaItems) {
      final appSupport = await getApplicationSupportDirectory();
      bytes += await _deleteFile(
        File(p.join(appSupport.path, 'media_item_cache.json')),
      );
    }
    if (allGenerated || photoScores) {
      final appSupport = await getApplicationSupportDirectory();
      bytes += await _deleteFile(
        File(p.join(appSupport.path, 'photo_score_cache.json')),
      );
    }

    return bytes;
  }

  Future<Directory> _dir(String namespace) async {
    final root = await rootDir();
    return Directory(p.join(root.path, namespace));
  }

  Future<int> _deleteDir(Directory dir) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final entity in dir.list(recursive: true)) {
      if (entity is File) {
        total += await entity.length().catchError((_) => 0);
      }
    }
    await dir.delete(recursive: true).catchError((_) => dir);
    return total;
  }

  Future<int> _deleteFile(File file) async {
    if (!await file.exists()) return 0;
    final size = await file.length().catchError((_) => 0);
    await file.delete().catchError((_) => file);
    return size;
  }

  Future<int> _deleteTempFiles(
    Directory dir,
    bool Function(String name) shouldDelete,
  ) async {
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final entity in dir.list()) {
      if (entity is! File || !shouldDelete(p.basename(entity.path))) continue;
      total += await entity.length().catchError((_) => 0);
      await entity.delete().catchError((_) => entity);
    }
    return total;
  }

  static String hashKey(String value) => _fnv1a64(value).toRadixString(16);

  static String fileIdentity(String path) {
    final stat = File(path).statSync();
    return [path, stat.modified.millisecondsSinceEpoch, stat.size].join('|');
  }

  static int _fnv1a64(String value) {
    var hash = 0xcbf29ce484222325;
    for (final byte in utf8.encode(value)) {
      hash ^= byte;
      hash = (hash * 0x100000001b3) & 0x7fffffffffffffff;
    }
    return hash;
  }
}
