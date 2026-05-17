import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import '../services/app_state.dart';
import '../services/ai_analyzer.dart';

class ModelSetupScreen extends StatefulWidget {
  const ModelSetupScreen({super.key});

  @override
  State<ModelSetupScreen> createState() => _ModelSetupScreenState();
}

enum _FileState { missing, downloading, done }

class _ModelSetupScreenState extends State<ModelSetupScreen> {
  _FileState _modelState = _FileState.missing;
  _FileState _mmprojState = _FileState.missing;
  double _modelProgress = 0;
  double _mmprojProgress = 0;
  String? _errorMsg;
  bool _loadingModel = false;
  bool _autoLoadAttempted = false;

  late ModelManager _mgr;

  @override
  void initState() {
    super.initState();
    _mgr = context.read<AppState>().modelManager;
    _checkExisting();
  }

  Future<void> _checkExisting() async {
    final modelExists = await File(await _mgr.modelPath()).exists();
    final mmprojExists = await File(await _mgr.mmprojPath()).exists();
    if (!mounted) return;

    setState(() {
      if (modelExists) _modelState = _FileState.done;
      if (mmprojExists) _mmprojState = _FileState.done;
    });

    if (modelExists && mmprojExists && !_autoLoadAttempted) {
      _autoLoadAttempted = true;
      await _loadModel();
    }
  }

  Future<void> _downloadFile(
    String url,
    String destPath,
    void Function(double) onProgress,
    void Function(_FileState) onState,
  ) async {
    onState(_FileState.downloading);
    final tmpPath = '$destPath.tmp';
    try {
      final request = http.Request('GET', Uri.parse(url));
      final response = await request.send();
      if (response.statusCode != 200) {
        throw Exception('HTTP ${response.statusCode}');
      }

      final total = response.contentLength ?? 0;
      int received = 0;
      final sink = File(tmpPath).openWrite();

      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress(received / total);
      }
      await sink.close();
      await File(tmpPath).rename(destPath);
      onState(_FileState.done);
    } catch (e) {
      await File(tmpPath).delete().catchError((_) => File(tmpPath));
      onState(_FileState.missing);
      rethrow;
    }
  }

  Future<void> _downloadAll() async {
    setState(() => _errorMsg = null);
    try {
      if (_modelState != _FileState.done) {
        await _downloadFile(
          _mgr.modelHfUrl,
          await _mgr.modelPath(),
          (p) => setState(() => _modelProgress = p),
          (s) => setState(() => _modelState = s),
        );
      }
      if (_mmprojState != _FileState.done) {
        await _downloadFile(
          _mgr.mmprojHfUrl,
          await _mgr.mmprojPath(),
          (p) => setState(() => _mmprojProgress = p),
          (s) => setState(() => _mmprojState = s),
        );
      }
    } catch (e) {
      if (mounted) setState(() => _errorMsg = '다운로드 실패: $e');
    }
  }

  Future<void> _loadModel() async {
    setState(() => _loadingModel = true);
    try {
      await context.read<AppState>().loadModel();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('모델 로드 실패: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _loadingModel = false);
    }
  }

  bool get _allDone =>
      _modelState == _FileState.done && _mmprojState == _FileState.done;
  bool get _anyDownloading =>
      _modelState == _FileState.downloading ||
      _mmprojState == _FileState.downloading;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'AutoVlog',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 36,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'AI 모델 설정',
                  style: TextStyle(color: Colors.grey[400], fontSize: 16),
                ),
                const SizedBox(height: 40),
                _FileRow(
                  title: 'gemma-4-E2B-it-Q4_K_M.gguf',
                  desc: '언어+비전 모델 (~1.5 GB)',
                  state: _modelState,
                  progress: _modelProgress,
                ),
                const SizedBox(height: 12),
                _FileRow(
                  title: 'mmproj-BF16.gguf',
                  desc: '비전 인코더 (~987 MB)',
                  state: _mmprojState,
                  progress: _mmprojProgress,
                ),
                if (_errorMsg != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _errorMsg!,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
                const SizedBox(height: 32),
                if (_loadingModel) ...[
                  LinearProgressIndicator(
                    value: context.watch<AppState>().progress,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    context.watch<AppState>().statusMessage,
                    style: const TextStyle(color: Colors.white70),
                  ),
                ] else if (_allDone)
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepPurple,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      onPressed: _loadModel,
                      icon: const Icon(Icons.play_arrow),
                      label: const Text(
                        '모델 로드',
                        style: TextStyle(fontSize: 16),
                      ),
                    ),
                  )
                else
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _anyDownloading
                            ? Colors.grey[800]
                            : Colors.deepPurple,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                      ),
                      onPressed: _anyDownloading ? null : _downloadAll,
                      icon: _anyDownloading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white54,
                              ),
                            )
                          : const Icon(Icons.download),
                      label: Text(
                        _anyDownloading ? '다운로드 중...' : '모델 다운로드',
                        style: const TextStyle(fontSize: 16),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _FileRow extends StatelessWidget {
  final String title;
  final String desc;
  final _FileState state;
  final double progress;

  const _FileRow({
    required this.title,
    required this.desc,
    required this.state,
    required this.progress,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                state == _FileState.done
                    ? Icons.check_circle
                    : Icons.file_present,
                color: state == _FileState.done
                    ? Colors.green
                    : Colors.deepPurple,
                size: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                    Text(
                      desc,
                      style: TextStyle(color: Colors.grey[500], fontSize: 11),
                    ),
                  ],
                ),
              ),
              if (state == _FileState.downloading)
                Text(
                  '${(progress * 100).toStringAsFixed(0)}%',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
            ],
          ),
          if (state == _FileState.downloading) ...[
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: progress,
                backgroundColor: Colors.grey[800],
                valueColor: const AlwaysStoppedAnimation<Color>(
                  Colors.deepPurple,
                ),
                minHeight: 6,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
