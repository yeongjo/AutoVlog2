import 'dart:io';
import 'dart:math' as math;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import '../models/clip_analysis.dart';

class MediaScanner {
  static const _photoExts = {'.jpg', '.jpeg', '.png', '.heic', '.webp'};
  static const _videoExts = {'.mp4', '.mov', '.avi', '.mkv', '.m4v'};
  static const _blurThreshold = 80.0;

  Future<List<MediaItem>> scanFolders(List<String> folderPaths) async {
    final all = <MediaItem>[];
    for (final path in folderPaths) {
      final items = await scanFolder(path);
      for (final item in items) {
        if (!all.any((e) => e.path == item.path)) all.add(item);
      }
    }
    all.sort(
      (a, b) => (a.takenAt ?? DateTime(0)).compareTo(b.takenAt ?? DateTime(0)),
    );
    return all;
  }

  Future<List<MediaItem>> scanFolder(String folderPath) async {
    final dir = Directory(folderPath);
    if (!await dir.exists()) return [];

    final items = <MediaItem>[];

    await for (final entity in dir.list(recursive: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();

      if (_photoExts.contains(ext)) {
        final stat = await entity.stat();
        items.add(
          MediaItem(
            path: entity.path,
            type: MediaType.photo,
            takenAt: stat.modified,
          ),
        );
      } else if (_videoExts.contains(ext)) {
        final stat = await entity.stat();
        final duration = await _getVideoDuration(entity.path);
        items.add(
          MediaItem(
            path: entity.path,
            type: MediaType.video,
            takenAt: stat.modified,
            duration: duration,
          ),
        );
      }
    }

    items.sort(
      (a, b) => (a.takenAt ?? DateTime(0)).compareTo(b.takenAt ?? DateTime(0)),
    );
    return _autoSelectPhotos(items);
  }

  Future<List<MediaItem>> _autoSelectPhotos(List<MediaItem> items) async {
    final signatures = <int, MediaItem>{};
    final filtered = <MediaItem>[];

    for (final item in items) {
      if (item.type != MediaType.photo) {
        filtered.add(item);
        continue;
      }

      final quality = await _photoQuality(item.path);
      if (quality == null) {
        filtered.add(item);
        continue;
      }

      final qualityScore = _computeQualityScore(quality);

      if (quality.blurScore < _blurThreshold) {
        filtered.add(item.copyWith(
          selected: false,
          filterReason: '흔들림 감지',
          qualityScore: qualityScore,
        ));
        continue;
      }

      final duplicateOf = _findDuplicate(signatures, quality.hash);
      if (duplicateOf != null) {
        filtered.add(
          item.copyWith(
            selected: false,
            filterReason: '중복: ${duplicateOf.name}',
            qualityScore: qualityScore,
          ),
        );
        continue;
      }

      signatures[quality.hash] = item;
      filtered.add(item.copyWith(qualityScore: qualityScore));
    }

    return filtered;
  }

  double _computeQualityScore(_PhotoQuality quality) {
    final sharpness = math.min(quality.blurScore / 500.0, 1.0);
    final exposure = _exposureScore(quality.avgLuma);
    final composition = quality.compositionScore;
    return sharpness * 0.5 + exposure * 0.25 + composition * 0.25;
  }

  double _exposureScore(double avgLuma) {
    if (avgLuma < 30) return avgLuma / 30.0;
    if (avgLuma > 220) return (255 - avgLuma) / 35.0;
    return 1.0;
  }

  // 삼분법: 3x3 구역별 엣지 밀도 계산 후 교차점 구역(0,2,6,8)이 높으면 좋은 구도
  double _compositionScore(img.Image image) {
    final w = image.width;
    final h = image.height;
    final cellW = w ~/ 3;
    final cellH = h ~/ 3;

    final edgeDensity = List.generate(9, (_) => 0.0);

    for (var cy = 0; cy < 3; cy++) {
      for (var cx = 0; cx < 3; cx++) {
        var edgeSum = 0.0;
        var count = 0;
        final x0 = cx * cellW;
        final y0 = cy * cellH;
        final x1 = (cx == 2 ? w : x0 + cellW) - 1;
        final y1 = (cy == 2 ? h : y0 + cellH) - 1;

        for (var y = math.max(y0, 1); y < math.min(y1, h - 1); y++) {
          for (var x = math.max(x0, 1); x < math.min(x1, w - 1); x++) {
            final gx = (_luma(image.getPixel(x + 1, y)) -
                    _luma(image.getPixel(x - 1, y)))
                .abs();
            final gy = (_luma(image.getPixel(x, y + 1)) -
                    _luma(image.getPixel(x, y - 1)))
                .abs();
            edgeSum += math.sqrt(gx * gx + gy * gy);
            count++;
          }
        }
        edgeDensity[cy * 3 + cx] = count > 0 ? edgeSum / count : 0;
      }
    }

    final total = edgeDensity.reduce((a, b) => a + b);
    if (total == 0) return 0.5;

    // 삼분법 교차점(4개 코너 구역)에 엣지가 집중될수록 높은 점수
    final cornerEdge = edgeDensity[0] +
        edgeDensity[2] +
        edgeDensity[6] +
        edgeDensity[8];
    final score = cornerEdge / total; // 0~1 범위

    // 0.4~0.8 구간을 좋은 구도로 봄 (너무 한쪽 극단이면 낮게)
    if (score < 0.3) return score / 0.3 * 0.5;
    if (score > 0.85) return 0.7;
    return 0.5 + (score - 0.3) / 0.55 * 0.5;
  }

  MediaItem? _findDuplicate(Map<int, MediaItem> signatures, int hash) {
    for (final entry in signatures.entries) {
      if (_hammingDistance(entry.key, hash) <= 6) return entry.value;
    }
    return null;
  }

  int _hammingDistance(int a, int b) {
    var value = a ^ b;
    var count = 0;
    while (value != 0) {
      count++;
      value &= value - 1;
    }
    return count;
  }

  Future<_PhotoQuality?> _photoQuality(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final decoded = img.decodeImage(bytes);
      if (decoded == null) return null;

      final small = img.copyResize(decoded, width: 64);
      return _PhotoQuality(
        blurScore: _laplacianVariance(small),
        hash: _averageHash(small),
        avgLuma: _averageLuma(small),
        compositionScore: _compositionScore(small),
      );
    } catch (_) {
      return null;
    }
  }

  double _averageLuma(img.Image image) {
    var sum = 0.0;
    final total = image.width * image.height;
    for (var y = 0; y < image.height; y++) {
      for (var x = 0; x < image.width; x++) {
        sum += _luma(image.getPixel(x, y));
      }
    }
    return sum / total;
  }

  double _laplacianVariance(img.Image image) {
    if (image.width < 3 || image.height < 3) return _blurThreshold;

    final values = <double>[];
    for (var y = 1; y < image.height - 1; y++) {
      for (var x = 1; x < image.width - 1; x++) {
        final center = _luma(image.getPixel(x, y)) * 4;
        final edges =
            _luma(image.getPixel(x - 1, y)) +
            _luma(image.getPixel(x + 1, y)) +
            _luma(image.getPixel(x, y - 1)) +
            _luma(image.getPixel(x, y + 1));
        values.add((center - edges).abs());
      }
    }

    final mean = values.reduce((a, b) => a + b) / values.length;
    final variance =
        values
            .map((v) => math.pow(v - mean, 2).toDouble())
            .reduce((a, b) => a + b) /
        values.length;
    return variance;
  }

  int _averageHash(img.Image image) {
    final thumb = img.copyResize(image, width: 8, height: 8);
    final values = <int>[];
    for (var y = 0; y < 8; y++) {
      for (var x = 0; x < 8; x++) {
        values.add(_luma(thumb.getPixel(x, y)).round());
      }
    }

    final avg = values.reduce((a, b) => a + b) / values.length;
    var hash = 0;
    for (var i = 0; i < values.length; i++) {
      if (values[i] >= avg) hash |= 1 << i;
    }
    return hash;
  }

  double _luma(img.Pixel pixel) {
    return 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
  }

  Future<Duration?> _getVideoDuration(String path) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'quiet',
        '-print_format',
        'json',
        '-show_format',
        path,
      ]);
      if (result.exitCode != 0) return null;

      final output = result.stdout as String;
      final match = RegExp(r'"duration"\s*:\s*"([0-9.]+)"').firstMatch(output);
      if (match == null) return null;

      final seconds = double.tryParse(match.group(1)!) ?? 0;
      return Duration(milliseconds: (seconds * 1000).round());
    } catch (_) {
      return null;
    }
  }
}

class _PhotoQuality {
  final double blurScore;
  final int hash;
  final double avgLuma;
  final double compositionScore;

  const _PhotoQuality({
    required this.blurScore,
    required this.hash,
    required this.avgLuma,
    required this.compositionScore,
  });
}
