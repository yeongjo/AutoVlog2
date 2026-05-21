import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum StabilizationMethod { gyroflow, vidstab, gyroflowCli }

// ── C FFI signatures ──────────────────────────────────────────────────────────

typedef _StabilizeFramesNative = Int32 Function(
  Pointer<Utf8> framesDir,
  Pointer<Utf8> outputDir,
  Int32 width,
  Int32 height,
  Double fps,
  Double smoothing,
  Pointer<NativeFunction<Int32 Function(Double)>> progressFn,
);
typedef _StabilizeFramesDart = int Function(
  Pointer<Utf8> framesDir,
  Pointer<Utf8> outputDir,
  int width,
  int height,
  double fps,
  double smoothing,
  Pointer<NativeFunction<Int32 Function(Double)>> progressFn,
);

// ── Library loader ────────────────────────────────────────────────────────────

DynamicLibrary _loadLib() {
  if (Platform.isAndroid) {
    return DynamicLibrary.open('libgyroflow_stabilizer.so');
  } else if (Platform.isWindows) {
    return DynamicLibrary.open('gyroflow_stabilizer.dll');
  } else if (Platform.isMacOS || Platform.isIOS) {
    return DynamicLibrary.open('libgyroflow_stabilizer.dylib');
  } else if (Platform.isLinux) {
    return DynamicLibrary.open('libgyroflow_stabilizer.so');
  }
  throw UnsupportedError('Unsupported platform for gyroflow_stabilizer');
}

// ── StabilizerService ─────────────────────────────────────────────────────────

class StabilizerService {
  static DynamicLibrary? _lib;
  static _StabilizeFramesDart? _stabilizeFramesFn;

  static bool get isAvailable {
    try {
      _ensureLoaded();
      return true;
    } catch (_) {
      return false;
    }
  }

  static void _ensureLoaded() {
    if (_lib != null) return;
    _lib = _loadLib();
    _stabilizeFramesFn = _lib!
        .lookupFunction<_StabilizeFramesNative, _StabilizeFramesDart>(
          'stabilize_frames',
        );
  }

  /// Stabilizes [inputVideoPath] and writes the stabilized video to a temp path.
  ///
  /// [smoothing] — 0.0 (aggressive/minimal crop) to 1.0 (very smooth/heavy crop).
  /// [method] — gyroflow (Rust FFI) or vidstab (ffmpeg filter).
  /// [onProgress] — receives 0.0–1.0.
  ///
  /// Returns the path to the stabilized video, or throws on error.
  Future<String> stabilize(
    String inputVideoPath, {
    double smoothing = 0.5,
    StabilizationMethod method = StabilizationMethod.gyroflow,
    bool cropBorders = true,
    double gfMaxZoom = 130.0,
    double gfZoomWindow = 4.0,
    double gfLensCorrection = 1.0,
    double gfRollingShutter = 0.0,
    void Function(double)? onProgress,
  }) async {
    if (method == StabilizationMethod.vidstab) {
      return _stabilizeVidstab(inputVideoPath, smoothing: smoothing, cropBorders: cropBorders, onProgress: onProgress);
    }
    if (method == StabilizationMethod.gyroflowCli) {
      return _stabilizeGyroflowCli(inputVideoPath,
        smoothing: smoothing, cropBorders: cropBorders,
        maxZoom: gfMaxZoom, zoomWindow: gfZoomWindow,
        lensCorrection: gfLensCorrection, rollingShutter: gfRollingShutter,
        onProgress: onProgress);
    }
    _ensureLoaded();

    final tmpBase = await getTemporaryDirectory();
    final jobId = DateTime.now().millisecondsSinceEpoch;
    final framesDir = Directory(p.join(tmpBase.path, 'gyro_in_$jobId'));
    final stabilizedDir = Directory(p.join(tmpBase.path, 'gyro_out_$jobId'));
    await framesDir.create(recursive: true);
    await stabilizedDir.create(recursive: true);

    try {
      // Step 1: Extract video info
      final info = await _probeVideo(inputVideoPath);

      // Step 2: Extract frames as PNG sequence via FFmpeg
      onProgress?.call(0.02);
      await _ffmpeg([
        '-i', inputVideoPath,
        '-vf', 'format=rgba',
        '-start_number', '0',
        p.join(framesDir.path, '%06d.png'),
      ]);

      // Step 3: Gyroflow stabilization (Rust FFI)
      onProgress?.call(0.1);
      final framesDirPtr = framesDir.path.toNativeUtf8();
      final stabilizedDirPtr = stabilizedDir.path.toNativeUtf8();

      // Wire native progress (0.0–1.0 from Rust) into onProgress range [0.1, 0.9]
      // isolateLocal is safe here: Rust calls synchronously on the same thread
      // as the FFI call, which is the Dart isolate thread.
      final progressCallback = onProgress != null
          ? NativeCallable<Int32 Function(Double)>.isolateLocal(
              (double p) {
                onProgress(0.1 + p * 0.8);
                return 1; // 1 = continue
              },
              exceptionalReturn: 0,
            )
          : null;

      final ret = _stabilizeFramesFn!(
        framesDirPtr,
        stabilizedDirPtr,
        info.width,
        info.height,
        info.fps,
        smoothing,
        progressCallback?.nativeFunction ??
            Pointer.fromFunction<Int32 Function(Double)>(_nativeProgressNoop, 1),
      );

      progressCallback?.close();
      malloc.free(framesDirPtr);
      malloc.free(stabilizedDirPtr);

      if (ret != 0) throw Exception('gyroflow_stabilizer returned $ret');

      // Step 4: Re-encode stabilized frames → video (preserve original audio)
      onProgress?.call(0.9);
      final outputPath = p.join(
        tmpBase.path,
        'stabilized_${p.basenameWithoutExtension(inputVideoPath)}_$jobId.mp4',
      );
      await _ffmpeg([
        '-framerate', info.fps.toStringAsFixed(6),
        '-i', p.join(stabilizedDir.path, '%06d.png'),
        '-i', inputVideoPath,
        '-map', '0:v',
        '-map', '1:a?',
        '-c:v', 'libx264',
        '-c:a', 'aac',
        '-pix_fmt', 'yuv420p',
        '-y', outputPath,
      ]);

      onProgress?.call(1.0);
      return outputPath;
    } finally {
      // Cleanup temp frame dirs
      await framesDir.delete(recursive: true).catchError((_) => framesDir);
      await stabilizedDir.delete(recursive: true).catchError((_) => stabilizedDir);
    }
  }

  // Gyroflow progress happens synchronously in Rust; for async progress updates
  // the user can poll the progress callback or we use a simpler no-op here.
  static int _nativeProgressNoop(double progress) => 1; // 1 = continue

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
    final tmpInput = p.join(tmpBase.path, 'gf_in_$jobId${p.extension(inputVideoPath)}');
    final outputPath = p.join(tmpBase.path, 'gf_in_${jobId}_stab${p.extension(inputVideoPath)}');

    await File(inputVideoPath).copy(tmpInput);
    onProgress?.call(0.05);

    try {
      final fov = (1.0 + (1.0 - smoothing) * 0.5).toStringAsFixed(2);
      final adaptiveZoom = cropBorders ? zoomWindow.toStringAsFixed(1) : '0.0';
      final preset = '{'
        '"version": 2, '
        '"stabilization": {'
          '"fov": $fov, '
          '"adaptive_zoom_window": $adaptiveZoom, '
          '"max_zoom": ${maxZoom.toStringAsFixed(1)}, '
          '"lens_correction_amount": ${lensCorrection.toStringAsFixed(2)}, '
          '"frame_readout_time": ${rollingShutter.toStringAsFixed(2)}'
        '}'
      '}';
      final process = await Process.start(exe, [
        tmpInput,
        '-t', '_stab',
        '-f',
        '--stdout-progress',
        '--preset', preset,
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
        final err = await process.stderr.transform(const SystemEncoding().decoder).join();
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

  Future<String?> _findGyroflowExe() async {
    // 1. PATH에 있으면 바로 사용
    final which = await Process.run(
      Platform.isWindows ? 'where' : 'which',
      ['gyroflow'],
    );
    if (which.exitCode == 0) {
      return (which.stdout as String).trim().split('\n').first.trim();
    }

    // 2. Windows: Get-AppxPackage로 MS Store 설치 경로 조회
    if (Platform.isWindows) {
      final ps = await Process.run('powershell', [
        '-NoProfile', '-Command',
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

  Future<_VideoInfo> _probeVideo(String path) async {
    final result = await Process.run('ffprobe', [
      '-v', 'quiet',
      '-select_streams', 'v:0',
      '-show_entries', 'stream=width,height,r_frame_rate',
      '-of', 'csv=p=0',
      path,
    ]);
    if (result.exitCode != 0) throw Exception('ffprobe failed: ${result.stderr}');

    final parts = (result.stdout as String).trim().split(',');
    final width = int.parse(parts[0]);
    final height = int.parse(parts[1]);
    final fpsParts = parts[2].split('/');
    final fps = double.parse(fpsParts[0]) / double.parse(fpsParts[1]);
    return _VideoInfo(width, height, fps);
  }

  Future<void> _ffmpeg(List<String> args, {String? workingDirectory}) async {
    final result = await Process.run('ffmpeg', args, workingDirectory: workingDirectory);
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

    // smoothing 0.0–1.0 → shakiness 1–10, smoothing 1–100
    final shakiness = (smoothing * 9 + 1).round().clamp(1, 10);
    final smoothFrames = (smoothing * 99 + 1).round().clamp(1, 100);

    onProgress?.call(0.05);

    // Pass 1: motion analysis — use filename only to avoid Windows drive-letter colon in filter string
    await _ffmpeg([
      '-i', inputVideoPath,
      '-vf', 'vidstabdetect=shakiness=$shakiness:accuracy=15:result=$trfName',
      '-f', 'null', '-',
    ], workingDirectory: tmpBase.path);

    onProgress?.call(0.6);

    // Pass 2: stabilization
    await _ffmpeg([
      '-i', inputVideoPath,
      '-vf', cropBorders
          ? 'vidstabtransform=input=$trfName:smoothing=$smoothFrames:optzoom=2,unsharp=5:5:0.8:3:3:0.4'
          : 'vidstabtransform=input=$trfName:smoothing=$smoothFrames:zoom=0:optzoom=0,unsharp=5:5:0.8:3:3:0.4',
      '-map', '0:v',
      '-map', '0:a?',
      '-c:v', 'libx264',
      '-c:a', 'aac',
      '-pix_fmt', 'yuv420p',
      '-y', outputPath,
    ], workingDirectory: tmpBase.path);

    onProgress?.call(1.0);

    try { await File(trfPath).delete(); } catch (_) {}
    return outputPath;
  }
}

class _VideoInfo {
  final int width;
  final int height;
  final double fps;
  const _VideoInfo(this.width, this.height, this.fps);
}
