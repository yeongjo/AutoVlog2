import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'cache_manager.dart';

enum StabilizationMethod { gyroflowCli, vidstab }

class StabilizationResult {
  final String path;
  final bool cacheHit;
  final String cacheFileName;

  const StabilizationResult({
    required this.path,
    required this.cacheHit,
    required this.cacheFileName,
  });
}

class StabilizerService {
  static const _cacheVersion = 'stabilizer-v1';
  final _cache = CacheManager();

  /// Stabilizes [inputVideoPath] and writes the stabilized video to a temp path.
  ///
  /// [smoothing] — 0.0 (aggressive/minimal crop) to 1.0 (very smooth/heavy crop).
  /// [onProgress] — receives 0.0–1.0.
  Future<String> stabilize(
    String inputVideoPath, {
    double smoothing = 0.5,
    StabilizationMethod method = StabilizationMethod.gyroflowCli,
    bool cropBorders = true,
    double gfMaxZoom = 130.0,
    double gfZoomWindow = 4.0,
    double gfLensCorrection = 1.0,
    double gfRollingShutter = 0.0,
    void Function(double)? onProgress,
  }) async {
    final result = await stabilizeDetailed(
      inputVideoPath,
      smoothing: smoothing,
      method: method,
      cropBorders: cropBorders,
      gfMaxZoom: gfMaxZoom,
      gfZoomWindow: gfZoomWindow,
      gfLensCorrection: gfLensCorrection,
      gfRollingShutter: gfRollingShutter,
      onProgress: onProgress,
    );
    return result.path;
  }

  Future<StabilizationResult> stabilizeDetailed(
    String inputVideoPath, {
    double smoothing = 0.5,
    StabilizationMethod method = StabilizationMethod.gyroflowCli,
    bool cropBorders = true,
    double gfMaxZoom = 130.0,
    double gfZoomWindow = 4.0,
    double gfLensCorrection = 1.0,
    double gfRollingShutter = 0.0,
    void Function(double)? onProgress,
  }) async {
    final cacheKey = _cacheKey(
      inputVideoPath,
      smoothing: smoothing,
      method: method,
      cropBorders: cropBorders,
      gfMaxZoom: gfMaxZoom,
      gfZoomWindow: gfZoomWindow,
      gfLensCorrection: gfLensCorrection,
      gfRollingShutter: gfRollingShutter,
    );
    final cacheFileName = '${CacheManager.hashKey(cacheKey)}.mp4';
    final cached = await _cache.readFile('stabilized', cacheKey, '.mp4');
    if (cached != null) {
      onProgress?.call(1.0);
      return StabilizationResult(
        path: cached.path,
        cacheHit: true,
        cacheFileName: cacheFileName,
      );
    }

    late final String outputPath;
    if (method == StabilizationMethod.vidstab) {
      outputPath = await _stabilizeVidstab(
        inputVideoPath,
        smoothing: smoothing,
        cropBorders: cropBorders,
        onProgress: onProgress,
      );
    } else {
      outputPath = await _stabilizeGyroflowCli(
        inputVideoPath,
        smoothing: smoothing,
        cropBorders: cropBorders,
        maxZoom: gfMaxZoom,
        zoomWindow: gfZoomWindow,
        lensCorrection: gfLensCorrection,
        rollingShutter: gfRollingShutter,
        onProgress: onProgress,
      );
    }

    final cacheFile = await _cache.fileFor('stabilized', cacheKey, '.mp4');
    await File(outputPath).copy(cacheFile.path);
    await File(outputPath).delete().catchError((_) => File(outputPath));
    await _cache.enforceLimit();
    return StabilizationResult(
      path: cacheFile.path,
      cacheHit: false,
      cacheFileName: cacheFileName,
    );
  }

  String _cacheKey(
    String inputVideoPath, {
    required double smoothing,
    required StabilizationMethod method,
    required bool cropBorders,
    required double gfMaxZoom,
    required double gfZoomWindow,
    required double gfLensCorrection,
    required double gfRollingShutter,
  }) {
    return [
      _cacheVersion,
      CacheManager.fileIdentity(inputVideoPath),
      method.name,
      smoothing.toStringAsFixed(3),
      cropBorders,
      gfMaxZoom.toStringAsFixed(1),
      gfZoomWindow.toStringAsFixed(1),
      gfLensCorrection.toStringAsFixed(2),
      gfRollingShutter.toStringAsFixed(2),
    ].join('|');
  }

  Future<String> _stabilizeGyroflowCli(
    String inputVideoPath, {
    double smoothing = 0.5,
    bool cropBorders = true,
    double maxZoom = 130.0,
    double zoomWindow = 4.0,
    double lensCorrection = 1.0,
    double rollingShutter = 0.0,
    void Function(double)? onProgress,
  }) async {
    final exe = await _findGyroflowExe();
    if (exe == null) throw Exception('Gyroflow executable not found');

    final tmpBase = await getTemporaryDirectory();
    final jobId = DateTime.now().millisecondsSinceEpoch;
    final tmpInput = p.join(
      tmpBase.path,
      'gf_in_$jobId${p.extension(inputVideoPath)}',
    );
    final outputPath = p.join(
      tmpBase.path,
      'gf_in_${jobId}_stab${p.extension(inputVideoPath)}',
    );

    await File(inputVideoPath).copy(tmpInput);
    onProgress?.call(0.05);

    try {
      final zoomingAlgo = cropBorders ? 1 : 0; // 1=Dynamic zoom, 0=No zoom
      final adaptiveZoom = cropBorders ? zoomWindow.toStringAsFixed(1) : '0.0';
      final preset =
          '{'
          '"version": 2, '
          '"stabilization": {'
          '"fov": 1.0, '
          '"zooming_algorithm": $zoomingAlgo, '
          '"adaptive_zoom_window": $adaptiveZoom, '
          '"max_zoom": ${(maxZoom / 100.0).toStringAsFixed(3)}, '
          '"smoothing_params": [{"name": "time_constant", "value": ${smoothing.toStringAsFixed(3)}}], '
          '"lens_correction_amount": ${lensCorrection.toStringAsFixed(2)}, '
          '"frame_readout_time": ${rollingShutter.toStringAsFixed(2)}'
          '}'
          '}';
      final process = await Process.start(exe, [
        tmpInput,
        '-t',
        '_stab',
        '-f',
        '--stdout-progress',
        '--preset',
        preset,
      ]);

      final progressRe = RegExp(r'Rendering progress: (\d+)/(\d+) frames');
      process.stdout.transform(const SystemEncoding().decoder).listen((chunk) {
        for (final line in chunk.split('\n')) {
          final m = progressRe.firstMatch(line);
          if (m != null) {
            final cur = int.parse(m.group(1)!);
            final total = int.parse(m.group(2)!);
            onProgress?.call(0.05 + (cur / total) * 0.95);
          }
        }
      });

      final exitCode = await process.exitCode;
      if (exitCode != 0) {
        final err = await process.stderr
            .transform(const SystemEncoding().decoder)
            .join();
        throw Exception('Gyroflow CLI failed ($exitCode): $err');
      }

      if (!await File(outputPath).exists()) {
        throw Exception('Gyroflow output not found: $outputPath');
      }

      onProgress?.call(1.0);
      return outputPath;
    } finally {
      await File(tmpInput).delete().catchError((_) => File(tmpInput));
    }
  }

  /// Returns frame_readout_time (ms) auto-detected from video metadata by Gyroflow, or null.
  Future<double?> readRollingShutter(String videoPath) async {
    final exe = await _findGyroflowExe();
    if (exe == null) return null;
    try {
      final tmpBase = await getTemporaryDirectory();
      final jobId = DateTime.now().millisecondsSinceEpoch;
      final tmpInput = p.join(
        tmpBase.path,
        'gf_probe_$jobId${p.extension(videoPath)}',
      );
      await File(videoPath).copy(tmpInput);
      final gfPath = '${p.withoutExtension(tmpInput)}.gyroflow';
      try {
        await Process.run(exe, [tmpInput, '--export-project', '1']);
        final file = File(gfPath);
        if (await file.exists()) {
          final json =
              jsonDecode(await file.readAsString()) as Map<String, dynamic>;
          await file.delete().catchError((_) => file);
          final val =
              (json['stabilization']
                  as Map<String, dynamic>?)?['frame_readout_time'];
          if (val != null) return (val as num).toDouble();
        }
      } finally {
        await File(tmpInput).delete().catchError((_) => File(tmpInput));
      }
    } catch (_) {}
    return null;
  }

  Future<String?> _findGyroflowExe() async {
    final which = await Process.run(Platform.isWindows ? 'where' : 'which', [
      'gyroflow',
    ]);
    if (which.exitCode == 0) {
      return (which.stdout as String).trim().split('\n').first.trim();
    }

    if (Platform.isWindows) {
      final ps = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        "(Get-AppxPackage -Name '*Gyroflow*').InstallLocation",
      ]);
      if (ps.exitCode == 0) {
        final installDir = (ps.stdout as String).trim();
        if (installDir.isNotEmpty) {
          final exe = File(p.join(installDir, 'gyroflow.exe'));
          if (await exe.exists()) return exe.path;
        }
      }
    }
    return null;
  }

  Future<void> _ffmpeg(List<String> args, {String? workingDirectory}) async {
    final result = await Process.run(
      'ffmpeg',
      args,
      workingDirectory: workingDirectory,
    );
    if (result.exitCode != 0) {
      throw Exception('FFmpeg error: ${result.stderr}');
    }
  }

  Future<String> _stabilizeVidstab(
    String inputVideoPath, {
    double smoothing = 0.5,
    bool cropBorders = true,
    void Function(double)? onProgress,
  }) async {
    final tmpBase = await getTemporaryDirectory();
    final jobId = DateTime.now().millisecondsSinceEpoch;
    final trfName = 'vidstab_$jobId.trf';
    final trfPath = p.join(tmpBase.path, trfName);
    final outputPath = p.join(
      tmpBase.path,
      'stabilized_${p.basenameWithoutExtension(inputVideoPath)}_$jobId.mp4',
    );

    final shakiness = (smoothing * 9 + 1).round().clamp(1, 10);
    final smoothFrames = (smoothing * 99 + 1).round().clamp(1, 100);

    onProgress?.call(0.05);

    await _ffmpeg([
      '-i',
      inputVideoPath,
      '-vf',
      'vidstabdetect=shakiness=$shakiness:accuracy=15:result=$trfName',
      '-f',
      'null',
      '-',
    ], workingDirectory: tmpBase.path);

    onProgress?.call(0.6);

    await _ffmpeg([
      '-i',
      inputVideoPath,
      '-vf',
      cropBorders
          ? 'vidstabtransform=input=$trfName:smoothing=$smoothFrames:optzoom=2,unsharp=5:5:0.8:3:3:0.4'
          : 'vidstabtransform=input=$trfName:smoothing=$smoothFrames:zoom=0:optzoom=0,unsharp=5:5:0.8:3:3:0.4',
      '-map',
      '0:v',
      '-map',
      '0:a?',
      '-c:v',
      'libx264',
      '-c:a',
      'aac',
      '-pix_fmt',
      'yuv420p',
      '-y',
      outputPath,
    ], workingDirectory: tmpBase.path);

    onProgress?.call(1.0);

    try {
      await File(trfPath).delete();
    } catch (_) {}
    return outputPath;
  }
}
