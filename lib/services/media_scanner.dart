import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import '../models/clip_analysis.dart';
import 'nima_scorer.dart';
import 'aesthetic_scorer.dart';
import 'score_cache.dart';

class MediaScanner {
  static const _photoExts = {'.jpg', '.jpeg', '.png', '.heic', '.webp'};
  static const _videoExts = {'.mp4', '.mov', '.avi', '.mkv', '.m4v'};
  static const _blurThreshold = 80.0;
  static const _burstGap = Duration(milliseconds: 1500);
  static const _burstSimilarityThreshold = 15; // 해밍 거리, 중복(6)보다 느슨하게

  final NimaScorer? _nima;
  final AestheticScorer? _aesthetic;
  final _scoreCache = PhotoScoreCache();

  MediaScanner({NimaScorer? nima, AestheticScorer? aesthetic})
    : _nima = nima,
      _aesthetic = aesthetic;

  Future<void> init() => _scoreCache.load();

  Future<List<MediaItem>> scanFolders(
    List<String> folderPaths, {
    void Function(double progress, String message)? onProgress,
  }) async {
    final all = <MediaItem>[];
    for (final path in folderPaths) {
      final items = await scanFolder(path, onProgress: onProgress);
      for (final item in items) {
        if (!all.any((e) => e.path == item.path)) all.add(item);
      }
    }
    all.sort(
      (a, b) => (a.takenAt ?? DateTime(0)).compareTo(b.takenAt ?? DateTime(0)),
    );
    return all;
  }

  Future<List<MediaItem>> scanFolder(
    String folderPath, {
    void Function(double progress, String message)? onProgress,
  }) async {
    final dir = Directory(folderPath);
    if (!await dir.exists()) return [];

    final items = <MediaItem>[];

    await for (final entity in dir.list(recursive: false)) {
      if (entity is! File) continue;
      final ext = p.extension(entity.path).toLowerCase();

      if (_photoExts.contains(ext)) {
        final stat = await entity.stat();
        final exifDate = await _readExifDate(entity.path);
        items.add(
          MediaItem(
            path: entity.path,
            type: MediaType.photo,
            takenAt: exifDate ?? stat.modified,
          ),
        );
      } else if (_videoExts.contains(ext)) {
        final stat = await entity.stat();
        final duration = await _getVideoDuration(entity.path);
        final creationTime = await _readVideoCreationTime(entity.path);
        items.add(
          MediaItem(
            path: entity.path,
            type: MediaType.video,
            takenAt: creationTime ?? stat.modified,
            duration: duration,
          ),
        );
      }
    }

    items.sort(
      (a, b) => (a.takenAt ?? DateTime(0)).compareTo(b.takenAt ?? DateTime(0)),
    );
    return _autoSelectPhotos(items, onProgress: onProgress);
  }

  Future<List<MediaItem>> _autoSelectPhotos(
    List<MediaItem> items, {
    void Function(double progress, String message)? onProgress,
  }) async {
    final photos = items.where((e) => e.type == MediaType.photo).toList();
    final total = photos.length;
    if (total == 0) return items;

    // Pipeline: 세마포어로 CPU isolate 수 제한 → batchSize 누적 즉시 GPU 투입
    // img.decodeImage도 isolate 내부(_cpuPreprocess2)에서 수행 → 메인스레드 블록 없음
    const batchSize = 16;
    // 코어 수만큼 isolate 병렬 실행 (GPU는 별도 스레드이므로 코어 전부 CPU에 써도 됨)
    final maxConcurrent = Platform.numberOfProcessors;

    // 캐시 히트 분리 — 이미 분석된 사진은 CPU/GPU 스킵
    final qualities = <String, _PhotoQuality>{};
    final photosToProcess = <MediaItem>[];
    for (final photo in photos) {
      if (photo.takenAt != null) {
        final cached = _scoreCache.get(photo.path, photo.takenAt!);
        if (cached != null) {
          qualities[photo.path] = _PhotoQuality(
            blurScore: cached.blurScore,
            hash: cached.hash,
            avgLuma: cached.avgLuma,
            compositionScore: cached.compositionScore,
            nimaScore: cached.nimaScore,
          );
          continue;
        }
      }
      photosToProcess.add(photo);
    }

    final processTotal = photosToProcess.length;
    final cachedCount = photos.length - processTotal;
    onProgress?.call(
      cachedCount / total,
      processTotal > 0
          ? '사진 분석 중 ($cachedCount/$total 캐시 적중)...'
          : '캐시에서 로드 완료',
    );
    await Future.delayed(Duration.zero);

    int done = cachedCount;
    final hasClip = _aesthetic?.hasClip == true;

    // 세마포어: Completer 체인 방식 — polling 없이 즉시 깨어남
    var semCount = 0;
    final semQueue = <Completer<void>>[];
    Future<void> acquireSem() async {
      if (semCount < maxConcurrent) {
        semCount++;
        return;
      }
      final c = Completer<void>();
      semQueue.add(c);
      await c.future;
      semCount++;
    }

    void releaseSem() {
      semCount--;
      if (semQueue.isNotEmpty) {
        semQueue.removeAt(0).complete();
      }
    }

    // 스트리밍 배치: CPU 결과가 batchSize 쌓이면 즉시 GPU 투입
    final pendingBatch = <({MediaItem item, _CpuMetrics2 cpu})>[];
    var gpuQueue = Future<void>.value();

    Future<void> flushBatch(
      List<({MediaItem item, _CpuMetrics2 cpu})> batch,
    ) async {
      if (batch.isEmpty) return;

      List<double?> aestheticScores;
      if (hasClip) {
        // 이미 isolate에서 전처리된 Float32List 사용 → 메인스레드 디코딩 없음
        final preprocessed = batch.map((e) => e.cpu.clipInput).toList();
        final rawScores = await _aesthetic!.scoreBatchPreprocessed(
          preprocessed,
        );
        aestheticScores = rawScores
            .map((s) => s != null ? ((s - 1.0) / 9.0).clamp(0.0, 1.0) : null)
            .toList();
      } else {
        aestheticScores = List.filled(batch.length, null);
      }

      for (var i = 0; i < batch.length; i++) {
        final item = batch[i].item;
        final cpu = batch[i].cpu;
        double? aestheticScore = aestheticScores[i];

        final nimaScore =
            aestheticScore ??
            ((_nima?.isAvailable == true && cpu.nimaInput != null)
                ? _nima!.scorePreprocessed(cpu.nimaInput!)
                : null);

        qualities[item.path] = _PhotoQuality(
          blurScore: cpu.blurScore,
          hash: cpu.hash,
          avgLuma: cpu.avgLuma,
          compositionScore: cpu.compositionScore,
          nimaScore: nimaScore,
        );

        // 캐시에 저장
        if (item.takenAt != null) {
          _scoreCache.put(
            item.path,
            item.takenAt!,
            CachedScore(
              blurScore: cpu.blurScore,
              hash: cpu.hash,
              avgLuma: cpu.avgLuma,
              compositionScore: cpu.compositionScore,
              nimaScore: nimaScore,
            ),
          );
        }

        done++;
        onProgress?.call(done / total, '사진 분석 중 $done/$total: ${item.name}');
      }
    }

    final allCpuDone = Completer<void>();
    var remaining = processTotal == 0 ? 1 : processTotal;
    if (processTotal == 0) {
      allCpuDone.complete();
      remaining = 0;
    }

    for (final item in photosToProcess) {
      await acquireSem();
      compute(_cpuPreprocess2, item.path).then((cpu) {
        releaseSem();
        if (cpu == null) {
          remaining--;
          if (remaining == 0) allCpuDone.complete();
          return;
        }
        pendingBatch.add((item: item, cpu: cpu));
        if (pendingBatch.length >= batchSize) {
          final flush = List.of(pendingBatch);
          pendingBatch.clear();
          gpuQueue = gpuQueue.then((_) => flushBatch(flush));
        }
        remaining--;
        if (remaining == 0) {
          final flush = List.of(pendingBatch);
          pendingBatch.clear();
          gpuQueue = gpuQueue.then((_) => flushBatch(flush));
          allCpuDone.complete();
        }
      });
    }

    await allCpuDone.future;
    await gpuQueue;
    unawaited(_scoreCache.save());

    // Normalize aesthetic scores
    final aestheticScores = qualities.values
        .map((q) => q.nimaScore)
        .whereType<double>()
        .toList();
    double aestheticMin = 0, aestheticRange = 1;
    if (aestheticScores.length >= 2) {
      aestheticMin = aestheticScores.reduce(math.min);
      final aestheticMax = aestheticScores.reduce(math.max);
      aestheticRange = aestheticMax - aestheticMin;
      if (aestheticRange < 0.01) aestheticRange = 1;
    }

    // Pass 2: filter
    final signatures = <int, MediaItem>{};
    final filtered = <MediaItem>[];

    for (final item in items) {
      if (item.type != MediaType.photo) {
        filtered.add(item);
        continue;
      }

      final quality = qualities[item.path];
      if (quality == null) {
        filtered.add(item);
        continue;
      }

      final normalizedQuality = quality.nimaScore != null
          ? quality.withNimaScore(
              (quality.nimaScore! - aestheticMin) / aestheticRange,
            )
          : quality;
      final qualityScore = _computeQualityScore(normalizedQuality);

      if (quality.blurScore < _blurThreshold) {
        filtered.add(
          item.copyWith(
            selected: false,
            filterReason: '흔들림 감지',
            qualityScore: qualityScore,
          ),
        );
        continue;
      }

      final duplicateEntry = _findDuplicateEntry(signatures, quality.hash);
      if (duplicateEntry != null) {
        final existingItem = duplicateEntry.value;
        final existingScore = existingItem.qualityScore ?? 0.0;
        if (qualityScore > existingScore) {
          final existingIdx = filtered.indexWhere(
            (e) => e.path == existingItem.path,
          );
          if (existingIdx >= 0) {
            filtered[existingIdx] = existingItem.copyWith(
              selected: false,
              filterReason: '중복: ${item.name}',
            );
          }
          signatures[duplicateEntry.key] = item.copyWith(
            qualityScore: qualityScore,
          );
          filtered.add(item.copyWith(qualityScore: qualityScore));
        } else {
          filtered.add(
            item.copyWith(
              selected: false,
              filterReason: '중복: ${existingItem.name}',
              qualityScore: qualityScore,
            ),
          );
        }
        continue;
      }

      signatures[quality.hash] = item.copyWith(qualityScore: qualityScore);
      filtered.add(item.copyWith(qualityScore: qualityScore));
    }

    // Pass 3: burst grouping — 연속 촬영(1.5초 이내 + 시각 유사) 중 최고 품질만 선택
    final eligiblePhotos = filtered
        .where(
          (e) =>
              e.type == MediaType.photo &&
              e.filterReason == null &&
              e.takenAt != null,
        )
        .toList();

    int j = 0;
    while (j < eligiblePhotos.length) {
      int k = j + 1;
      while (k < eligiblePhotos.length) {
        final gap = eligiblePhotos[k].takenAt!
            .difference(eligiblePhotos[k - 1].takenAt!)
            .abs();
        if (gap > _burstGap) break;
        // 시간 조건 통과 → 시각 유사도 추가 검증
        final hashA = qualities[eligiblePhotos[k - 1].path]?.hash;
        final hashB = qualities[eligiblePhotos[k].path]?.hash;
        if (hashA != null &&
            hashB != null &&
            _hammingDistance(hashA, hashB) > _burstSimilarityThreshold) {
          break;
        }
        k++;
      }
      if (k - j > 1) {
        final group = eligiblePhotos.sublist(j, k);
        group.sort(
          (a, b) => (b.qualityScore ?? 0).compareTo(a.qualityScore ?? 0),
        );
        final best = group.first;
        for (final item in group.skip(1)) {
          final idx = filtered.indexWhere((e) => e.path == item.path);
          if (idx >= 0) {
            filtered[idx] = item.copyWith(
              selected: false,
              filterReason: '연속 촬영: ${best.name}',
            );
          }
        }
      }
      j = k;
    }

    return filtered;
  }

  double _computeQualityScore(_PhotoQuality quality) {
    final sharpness = math.min(quality.blurScore / 200.0, 1.0);
    final exposure = _exposureScore(quality.avgLuma);
    final composition = quality.compositionScore;

    if (quality.nimaScore != null) {
      return quality.nimaScore! * 0.50 +
          sharpness * 0.30 +
          exposure * 0.15 +
          composition * 0.05;
    }
    return sharpness * 0.50 + exposure * 0.25 + composition * 0.25;
  }

  double _exposureScore(double avgLuma) {
    if (avgLuma < 30) return avgLuma / 30.0;
    if (avgLuma > 220) return (255 - avgLuma) / 35.0;
    return 1.0;
  }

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
            final gx =
                (_luma(image.getPixel(x + 1, y)) -
                        _luma(image.getPixel(x - 1, y)))
                    .abs();
            final gy =
                (_luma(image.getPixel(x, y + 1)) -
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

    final cornerEdge =
        edgeDensity[0] + edgeDensity[2] + edgeDensity[6] + edgeDensity[8];
    final score = cornerEdge / total;

    if (score < 0.3) return score / 0.3 * 0.5;
    if (score > 0.85) return 0.7;
    return 0.5 + (score - 0.3) / 0.55 * 0.5;
  }

  MapEntry<int, MediaItem>? _findDuplicateEntry(
    Map<int, MediaItem> signatures,
    int hash,
  ) {
    for (final entry in signatures.entries) {
      if (_hammingDistance(entry.key, hash) <= 6) return entry;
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

  double _luma(img.Pixel pixel) {
    return 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
  }

  Future<DateTime?> _readExifDate(String path) async {
    try {
      final bytes = await File(path).readAsBytes();
      final exif = img.decodeJpgExif(bytes);
      if (exif == null) return null;
      final dto =
          [
                exif.getTag(0x9003), // DateTimeOriginal
                exif.getTag(0x9004), // DateTimeDigitized
                exif.getTag(0x0132), // DateTime
                exif.exifIfd['DateTimeOriginal'],
                exif.exifIfd['DateTimeDigitized'],
                exif.imageIfd['DateTime'],
              ]
              .where((value) => value != null)
              .map((e) => e.toString())
              .firstWhere((value) => value.trim().isNotEmpty, orElse: () => '');
      return _parseExifDate(dto);
    } catch (_) {
      return null;
    }
  }

  DateTime? _parseExifDate(String value) {
    final cleaned = value.trim().replaceAll('\u0000', '');
    if (cleaned.isEmpty) return null;
    // EXIF 형식: "2026:05:17 11:11:34"
    final match = RegExp(
      r'^(\d{4}):(\d{2}):(\d{2})\s+(\d{2}):(\d{2}):(\d{2})',
    ).firstMatch(cleaned);
    if (match != null) {
      return DateTime.tryParse(
        '${match.group(1)}-${match.group(2)}-${match.group(3)} '
        '${match.group(4)}:${match.group(5)}:${match.group(6)}',
      );
    }

    final parts = cleaned.split(' ');
    if (parts.length != 2) return null;
    final datePart = parts[0].replaceAll(':', '-');
    return DateTime.tryParse('$datePart ${parts[1]}');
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

  Future<DateTime?> _readVideoCreationTime(String path) async {
    try {
      final result = await Process.run('ffprobe', [
        '-v',
        'quiet',
        '-print_format',
        'json',
        '-show_entries',
        'format_tags=creation_time:stream_tags=creation_time',
        path,
      ]);
      if (result.exitCode != 0) return null;

      final json = jsonDecode(result.stdout as String) as Map<String, dynamic>;
      final candidates = <String>[
        if ((json['format'] as Map<String, dynamic>?)?['tags']
            case final Map<String, dynamic> tags)
          if (tags['creation_time'] case final String value) value,
        for (final stream in (json['streams'] as List<dynamic>? ?? const []))
          if (stream case final Map<String, dynamic> streamMap)
            if (streamMap['tags'] case final Map<String, dynamic> tags)
              if (tags['creation_time'] case final String value) value,
      ];

      for (final value in candidates) {
        final parsed = DateTime.tryParse(value);
        if (parsed != null) return parsed.toLocal();
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

// CLIP/NIMA 전처리까지 isolate에서 완료 — 메인스레드 디코딩 없음
class _CpuMetrics2 {
  final Float32List clipInput; // [3, 224, 224] NCHW, CLIP normalized
  final Float32List? nimaInput; // [1, 224, 224, 3] NHWC, MobileNet normalized
  final double blurScore;
  final int hash;
  final double avgLuma;
  final double compositionScore;

  _CpuMetrics2({
    required this.clipInput,
    this.nimaInput,
    required this.blurScore,
    required this.hash,
    required this.avgLuma,
    required this.compositionScore,
  });
}

_CpuMetrics2? _cpuPreprocess2(String path) {
  try {
    final bytes = File(path).readAsBytesSync();
    final decoded = img.decodeImage(bytes);
    if (decoded == null) return null;

    final small = img.copyResize(decoded, width: 64);

    // blur (Laplacian variance)
    double blurScore = 80.0;
    if (small.width >= 3 && small.height >= 3) {
      final values = <double>[];
      for (var y = 1; y < small.height - 1; y++) {
        for (var x = 1; x < small.width - 1; x++) {
          double luma(img.Pixel p) => 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
          final center = luma(small.getPixel(x, y)) * 4;
          final edges =
              luma(small.getPixel(x - 1, y)) +
              luma(small.getPixel(x + 1, y)) +
              luma(small.getPixel(x, y - 1)) +
              luma(small.getPixel(x, y + 1));
          values.add((center - edges).abs());
        }
      }
      final mean = values.reduce((a, b) => a + b) / values.length;
      blurScore =
          values
              .map((v) => math.pow(v - mean, 2).toDouble())
              .reduce((a, b) => a + b) /
          values.length;
    }

    // average hash (8x8)
    final thumb = img.copyResize(small, width: 8, height: 8);
    double luma(img.Pixel p) => 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
    final vals = [
      for (var y = 0; y < 8; y++)
        for (var x = 0; x < 8; x++) luma(thumb.getPixel(x, y)).round(),
    ];
    final avg = vals.reduce((a, b) => a + b) / vals.length;
    var hash = 0;
    for (var i = 0; i < vals.length; i++) {
      if (vals[i] >= avg) hash |= 1 << i;
    }

    // avg luma
    var lumaSum = 0.0;
    final pixCount = small.width * small.height;
    for (var y = 0; y < small.height; y++) {
      for (var x = 0; x < small.width; x++) {
        lumaSum += luma(small.getPixel(x, y));
      }
    }
    final avgLuma = lumaSum / pixCount;

    // composition (rule of thirds)
    final w = small.width;
    final h = small.height;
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
            final gx =
                (luma(small.getPixel(x + 1, y)) -
                        luma(small.getPixel(x - 1, y)))
                    .abs();
            final gy =
                (luma(small.getPixel(x, y + 1)) -
                        luma(small.getPixel(x, y - 1)))
                    .abs();
            edgeSum += math.sqrt(gx * gx + gy * gy);
            count++;
          }
        }
        edgeDensity[cy * 3 + cx] = count > 0 ? edgeSum / count : 0;
      }
    }
    final edgeTotal = edgeDensity.reduce((a, b) => a + b);
    double compositionScore = 0.5;
    if (edgeTotal > 0) {
      final cornerEdge =
          edgeDensity[0] + edgeDensity[2] + edgeDensity[6] + edgeDensity[8];
      final score = cornerEdge / edgeTotal;
      compositionScore = score < 0.3
          ? score / 0.3 * 0.5
          : score > 0.85
          ? 0.7
          : 0.5 + (score - 0.3) / 0.55 * 0.5;
    }

    // CLIP 224x224 전처리 (NCHW, CLIP normalization) — isolate 내부에서 완료
    const clipSize = 224;
    const clipMean = [0.48145466, 0.4578275, 0.40821073];
    const clipStd = [0.26862954, 0.26130258, 0.27577711];
    final clip224 = img.copyResize(
      decoded,
      width: clipSize,
      height: clipSize,
      interpolation: img.Interpolation.linear,
    );
    final clipInput = Float32List(3 * clipSize * clipSize);
    final chSize = clipSize * clipSize;
    for (var y = 0; y < clipSize; y++) {
      for (var x = 0; x < clipSize; x++) {
        final px = clip224.getPixel(x, y);
        final idx = y * clipSize + x;
        clipInput[idx] = (px.r / 255.0 - clipMean[0]) / clipStd[0];
        clipInput[chSize + idx] = (px.g / 255.0 - clipMean[1]) / clipStd[1];
        clipInput[2 * chSize + idx] = (px.b / 255.0 - clipMean[2]) / clipStd[2];
      }
    }

    return _CpuMetrics2(
      clipInput: clipInput,
      blurScore: blurScore,
      hash: hash,
      avgLuma: avgLuma,
      compositionScore: compositionScore,
    );
  } catch (_) {
    return null;
  }
}

class _PhotoQuality {
  final double blurScore;
  final int hash;
  final double avgLuma;
  final double compositionScore;
  final double? nimaScore;

  const _PhotoQuality({
    required this.blurScore,
    required this.hash,
    required this.avgLuma,
    required this.compositionScore,
    this.nimaScore,
  });

  _PhotoQuality withNimaScore(double score) => _PhotoQuality(
    blurScore: blurScore,
    hash: hash,
    avgLuma: avgLuma,
    compositionScore: compositionScore,
    nimaScore: score,
  );
}
