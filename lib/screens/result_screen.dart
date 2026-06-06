import 'dart:io';
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';
import '../models/clip_analysis.dart';
import '../models/timeline_project.dart';
import '../services/app_state.dart';
import '../services/frame_extractor.dart';
import '../services/youtube_upload_service.dart';
import 'clip_editor_panel.dart';
import 'timeline_editor_screen.dart';

class ResultScreen extends StatefulWidget {
  const ResultScreen({super.key});

  @override
  State<ResultScreen> createState() => _ResultScreenState();
}

class _ResultScreenState extends State<ResultScreen> {
  bool _uploading = false;
  double _uploadProgress = 0;
  String? _youtubeUrl;

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final plan = state.editPlan;
    final outputPath = state.outputPath;

    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF1A1A2E),
        title: Text(
          plan?.story.title ?? '완성!',
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          if (outputPath != null)
            IconButton(
              icon: const Icon(Icons.open_in_new, color: Colors.white),
              tooltip: '파일 열기',
              onPressed: () => _openFile(outputPath),
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Output path + video player
                if (outputPath != null) ...[
                  _OutputVideoPlayer(path: outputPath),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A2A1A),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.check_circle, color: Colors.green),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                '저장 완료',
                                style: TextStyle(color: Colors.green),
                              ),
                              Text(
                                outputPath,
                                style: TextStyle(
                                  color: Colors.grey[400],
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],

                // Clip editor
                if (plan != null) ...[
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.view_timeline, size: 18),
                      label: const Text('타임라인 편집'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.deepPurple,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                      ),
                      onPressed: () {
                        final initialProject =
                            state.timelineProject ??
                            TimelineProject.fromEditPlan(
                              plan,
                              bgmPath: state.bgmPath,
                              bgmStartOffset: state.bgmStartOffset,
                              bgmEndOffset: state.bgmEndOffset,
                            );
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => TimelineEditorScreen(
                              initialProject: initialProject,
                              outputPath: outputPath,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                const ClipEditorPanel(),
                const SizedBox(height: 32),

                // Story chapters
                if (plan != null) ...[
                  const Text(
                    '스토리 구성',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 12),
                  ...plan.story.chapters.map(
                    (ch) =>
                        _ChapterCard(chapter: ch, clips: plan.selectedClips),
                  ),
                  const SizedBox(height: 24),

                  // Stats
                  _StatsRow(
                    totalClips: plan.selectedClips.length,
                    totalPhotos: plan.selectedClips
                        .where((c) => c.item.type == MediaType.photo)
                        .length,
                    totalVideos: plan.selectedClips
                        .where((c) => c.item.type == MediaType.video)
                        .length,
                    duration: plan.targetDuration,
                  ),
                ],

                const SizedBox(height: 32),

                // YouTube upload status
                if (_youtubeUrl != null) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1A1A2E),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.check_circle,
                          color: Color(0xFFFF0000),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            'YouTube 업로드 완료\n$_youtubeUrl',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                if (_uploading) ...[
                  LinearProgressIndicator(
                    value: _uploadProgress > 0 ? _uploadProgress : null,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _uploadProgress > 0
                        ? '업로드 중... ${(_uploadProgress * 100).toInt()}%'
                        : '업로드 준비 중...',
                    style: const TextStyle(color: Colors.white54, fontSize: 12),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 16),
                ],

                // Actions
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          side: const BorderSide(color: Colors.white24),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                        ),
                        onPressed: () {
                          state.reset();
                          Navigator.of(context).popUntil((r) => r.isFirst);
                        },
                        child: const Text('새로 만들기'),
                      ),
                    ),
                    if (outputPath != null) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.deepPurple,
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: () => _openFile(outputPath),
                          child: const Text('영상 열기'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          icon: const Icon(Icons.upload, size: 18),
                          label: const Text('YouTube'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFF0000),
                            padding: const EdgeInsets.symmetric(vertical: 14),
                          ),
                          onPressed: _uploading
                              ? null
                              : () => _uploadToYouTube(
                                  context,
                                  outputPath,
                                  plan?.story.title ?? 'AutoVlog',
                                ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openFile(String path) async {
    if (Platform.isWindows) {
      await Process.run('explorer', ['/select,', path]);
    } else if (Platform.isMacOS) {
      await Process.run('open', ['-R', path]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', [File(path).parent.path]);
    }
  }

  Future<void> _uploadToYouTube(
    BuildContext context,
    String path,
    String title,
  ) async {
    final messenger = ScaffoldMessenger.of(context);
    if (!YouTubeUploadService.isConfigured) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text('YouTube OAuth 설정 누락. docs/youtube_upload_setup.md 참고'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    setState(() {
      _uploading = true;
      _uploadProgress = 0;
    });

    try {
      final thumbnailPath = await FrameExtractor().extractThumbnail(
        path,
        atSecond: 5.0,
      );
      final thumbnailFile = thumbnailPath != null ? File(thumbnailPath) : null;

      final videoId = await YouTubeUploadService.upload(
        videoFile: File(path),
        title: title,
        description: 'AutoVlog으로 자동 편집된 영상',
        thumbnailFile: thumbnailFile,
        onProgress: (p) => setState(() => _uploadProgress = p),
      );
      if (!mounted) return;
      setState(() => _youtubeUrl = 'https://youtu.be/$videoId');
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('업로드 실패: $e'), backgroundColor: Colors.red),
      );
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }
}

class _ChapterCard extends StatelessWidget {
  final StoryChapter chapter;
  final List<ClipAnalysis> clips;
  const _ChapterCard({required this.chapter, required this.clips});

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF1E1E1E),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.deepPurple,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              chapter.label,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              chapter.description,
              style: const TextStyle(color: Colors.white70, fontSize: 13),
            ),
          ),
          Text(
            '${chapter.clipPaths.isNotEmpty ? chapter.clipPaths.length : chapter.clipIndices.length}컷',
            style: TextStyle(color: Colors.grey[600], fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _StatsRow extends StatelessWidget {
  final int totalClips, totalPhotos, totalVideos;
  final Duration duration;
  const _StatsRow({
    required this.totalClips,
    required this.totalPhotos,
    required this.totalVideos,
    required this.duration,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _Stat('총 클립', '$totalClips개'),
        _Stat('사진', '$totalPhotos장'),
        _Stat('영상', '$totalVideos개'),
        _Stat('길이', _fmt(duration)),
      ],
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return m > 0 ? '$m분 $s초' : '$s초';
  }
}

class _Stat extends StatelessWidget {
  final String label, value;
  const _Stat(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(12),
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          color: const Color(0xFF1E1E1E),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          children: [
            Text(
              value,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
                fontSize: 16,
              ),
            ),
            Text(
              label,
              style: TextStyle(color: Colors.grey[500], fontSize: 11),
            ),
          ],
        ),
      ),
    );
  }
}

class _OutputVideoPlayer extends StatefulWidget {
  final String path;
  const _OutputVideoPlayer({required this.path});

  @override
  State<_OutputVideoPlayer> createState() => _OutputVideoPlayerState();
}

class _OutputVideoPlayerState extends State<_OutputVideoPlayer> {
  late final Player _player;
  late final VideoController _ctrl;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _player = Player();
    _ctrl = VideoController(_player);
    _player.open(Media(widget.path), play: false).then((_) {
      if (mounted) setState(() => _initialized = true);
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(12),
      ),
      clipBehavior: Clip.hardEdge,
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: _initialized
            ? Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  Video(controller: _ctrl),
                  _PlayerControls(player: _player),
                ],
              )
            : const Center(
                child: CircularProgressIndicator(color: Colors.deepPurple),
              ),
      ),
    );
  }
}

class _PlayerControls extends StatelessWidget {
  final Player player;
  const _PlayerControls({required this.player});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Colors.black54],
        ),
      ),
      padding: const EdgeInsets.fromLTRB(12, 24, 12, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          StreamBuilder<Duration>(
            stream: player.stream.position,
            builder: (_, posSnap) {
              return StreamBuilder<Duration?>(
                stream: player.stream.duration,
                builder: (_, durSnap) {
                  final pos = posSnap.data ?? Duration.zero;
                  final dur = durSnap.data ?? Duration.zero;
                  final progress = dur.inMilliseconds > 0
                      ? pos.inMilliseconds / dur.inMilliseconds
                      : 0.0;
                  return Column(
                    children: [
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: SliderComponentShape.noOverlay,
                        ),
                        child: Slider(
                          value: progress.clamp(0.0, 1.0),
                          activeColor: Colors.deepPurple,
                          inactiveColor: Colors.white24,
                          onChanged: (v) {
                            if (dur.inMilliseconds > 0) {
                              player.seek(
                                Duration(
                                  milliseconds: (v * dur.inMilliseconds)
                                      .round(),
                                ),
                              );
                            }
                          },
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              _fmt(pos),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                              ),
                            ),
                            Text(
                              _fmt(dur),
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  );
                },
              );
            },
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                icon: const Icon(Icons.replay_10, color: Colors.white70),
                onPressed: () {
                  final pos = player.state.position;
                  player.seek(pos - const Duration(seconds: 10));
                },
              ),
              StreamBuilder<bool>(
                stream: player.stream.playing,
                builder: (_, snap) {
                  final playing = snap.data ?? false;
                  return IconButton(
                    iconSize: 40,
                    icon: Icon(
                      playing
                          ? Icons.pause_circle_filled
                          : Icons.play_circle_filled,
                      color: Colors.deepPurple,
                    ),
                    onPressed: () => playing ? player.pause() : player.play(),
                  );
                },
              ),
              IconButton(
                icon: const Icon(Icons.forward_10, color: Colors.white70),
                onPressed: () {
                  final pos = player.state.position;
                  player.seek(pos + const Duration(seconds: 10));
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}
