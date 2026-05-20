import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

class PhotoScoreCache {
  static const _version = 1;
  static const _fileName = 'photo_score_cache.json';

  Map<String, CachedScore> _data = {};
  bool _dirty = false;

  Future<void> load() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, _fileName));
      if (!await file.exists()) return;
      final json = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (json['version'] != _version) return;
      final entries = json['entries'] as Map<String, dynamic>;
      _data = entries.map(
        (k, v) => MapEntry(k, CachedScore.fromJson(v as Map<String, dynamic>)),
      );
    } catch (_) {}
  }

  Future<void> save() async {
    if (!_dirty) return;
    try {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, _fileName));
      await file.writeAsString(jsonEncode({
        'version': _version,
        'entries': _data.map((k, v) => MapEntry(k, v.toJson())),
      }));
      _dirty = false;
    } catch (_) {}
  }

  CachedScore? get(String path, DateTime mtime) =>
      _data[_key(path, mtime)];

  void put(String path, DateTime mtime, CachedScore score) {
    _data[_key(path, mtime)] = score;
    _dirty = true;
  }

  String _key(String path, DateTime mtime) =>
      '$path@${mtime.millisecondsSinceEpoch}';
}

class CachedScore {
  final double blurScore;
  final int hash;
  final double avgLuma;
  final double compositionScore;
  final double? nimaScore; // raw aesthetic score before normalization

  const CachedScore({
    required this.blurScore,
    required this.hash,
    required this.avgLuma,
    required this.compositionScore,
    this.nimaScore,
  });

  factory CachedScore.fromJson(Map<String, dynamic> json) => CachedScore(
    blurScore: (json['b'] as num).toDouble(),
    hash: json['h'] as int,
    avgLuma: (json['l'] as num).toDouble(),
    compositionScore: (json['c'] as num).toDouble(),
    nimaScore: json['n'] != null ? (json['n'] as num).toDouble() : null,
  );

  Map<String, dynamic> toJson() => {
    'b': blurScore,
    'h': hash,
    'l': avgLuma,
    'c': compositionScore,
    if (nimaScore != null) 'n': nimaScore,
  };
}
