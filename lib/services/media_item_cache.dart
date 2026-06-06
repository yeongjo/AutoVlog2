import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import '../models/clip_analysis.dart';

class MediaItemCache {
  static const _version = 2;
  static const _fileName = 'media_item_cache.json';

  Future<String> _filePath() async {
    final dir = await getApplicationDocumentsDirectory();
    return p.join(dir.path, _fileName);
  }

  // fingerprint: sorted list of "path@mtime_ms" for all files in folders
  Future<String> computeFingerprint(List<String> folderPaths) async {
    final entries = <String>[];
    for (final folderPath in folderPaths) {
      final dir = Directory(folderPath);
      if (!await dir.exists()) continue;
      await for (final entity in dir.list(recursive: false)) {
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        const exts = {
          '.jpg',
          '.jpeg',
          '.png',
          '.heic',
          '.webp',
          '.mp4',
          '.mov',
          '.avi',
          '.mkv',
          '.m4v',
        };
        if (!exts.contains(ext)) continue;
        final stat = await entity.stat();
        entries.add('${entity.path}@${stat.modified.millisecondsSinceEpoch}');
      }
    }
    entries.sort();
    return entries.join('|');
  }

  Future<List<MediaItem>?> load(List<String> folderPaths) async {
    try {
      final file = File(await _filePath());
      if (!await file.exists()) return null;
      final json =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (json['version'] != _version) return null;
      if (json['folders'] == null) return null;

      final savedFolders = List<String>.from(json['folders'] as List);
      if (!_foldersMatch(savedFolders, folderPaths)) return null;

      final savedFingerprint = json['fingerprint'] as String?;
      if (savedFingerprint == null) return null;

      final currentFingerprint = await computeFingerprint(folderPaths);
      if (currentFingerprint != savedFingerprint) return null;

      final items = (json['items'] as List)
          .map((e) => MediaItem.fromJson(e as Map<String, dynamic>))
          .toList();
      return items;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(List<String> folderPaths, List<MediaItem> items) async {
    try {
      final fingerprint = await computeFingerprint(folderPaths);
      final file = File(await _filePath());
      await file.writeAsString(
        jsonEncode({
          'version': _version,
          'folders': folderPaths,
          'fingerprint': fingerprint,
          'items': items.map((e) => e.toJson()).toList(),
        }),
      );
    } catch (_) {}
  }

  Future<void> invalidate() async {
    try {
      final file = File(await _filePath());
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }

  bool _foldersMatch(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final sa = List.of(a)..sort();
    final sb = List.of(b)..sort();
    for (var i = 0; i < sa.length; i++) {
      if (sa[i] != sb[i]) return false;
    }
    return true;
  }
}
