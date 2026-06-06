import 'dart:io';
import 'package:googleapis_auth/auth_io.dart';
import 'package:googleapis/youtube/v3.dart';

class YouTubeUploadService {
  // Google Cloud Console에서 발급한 Desktop app OAuth 값을 --dart-define 또는 .env로 전달한다.
  // docs/youtube_upload_setup.md 참고
  static const _clientIdFromDefine = String.fromEnvironment(
    'YOUTUBE_CLIENT_ID',
  );
  static const _clientSecretFromDefine = String.fromEnvironment(
    'YOUTUBE_CLIENT_SECRET',
  );

  static AutoRefreshingAuthClient? _authClient;
  static Map<String, String>? _env;

  static Future<AutoRefreshingAuthClient> signIn() async {
    try {
      _authClient ??= await clientViaUserConsent(
        ClientId(_clientId, _clientSecret),
        [YouTubeApi.youtubeUploadScope],
        _openBrowser,
      );

      return _authClient!;
    } catch (e) {
      throw Exception('Google 로그인 실패: $e');
    }
  }

  static Future<void> signOut() async {
    _authClient?.close();
    _authClient = null;
  }

  static void _openBrowser(String url) {
    if (Platform.isWindows) {
      Process.start('rundll32', ['url.dll,FileProtocolHandler', url]);
    } else if (Platform.isMacOS) {
      Process.start('open', [url]);
    } else {
      Process.start('xdg-open', [url]);
    }
  }

  static String get _clientId => _clientIdFromDefine.isNotEmpty
      ? _clientIdFromDefine
      : (_loadEnv()['YOUTUBE_CLIENT_ID'] ?? '');

  static String get _clientSecret => _clientSecretFromDefine.isNotEmpty
      ? _clientSecretFromDefine
      : (_loadEnv()['YOUTUBE_CLIENT_SECRET'] ?? '');

  static Map<String, String> _loadEnv() {
    final cached = _env;
    if (cached != null) return cached;

    final file = File('.env');
    if (!file.existsSync()) {
      _env = {};
      return _env!;
    }

    final values = <String, String>{};
    for (final rawLine in file.readAsLinesSync()) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;

      final separator = line.indexOf('=');
      if (separator <= 0) continue;

      final key = line.substring(0, separator).trim();
      var value = line.substring(separator + 1).trim();
      if ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'"))) {
        value = value.substring(1, value.length - 1);
      }
      values[key] = value;
    }

    _env = values;
    return values;
  }

  static bool get isConfigured =>
      _clientId.isNotEmpty && _clientSecret.isNotEmpty;

  /// [videoFile] 업로드할 mp4 파일
  /// [title] 영상 제목
  /// [description] 영상 설명
  /// [thumbnailFile] 썸네일 이미지 (jpg/png)
  /// [onProgress] 0.0~1.0 진행률 콜백
  /// returns YouTube video ID
  static Future<String> upload({
    required File videoFile,
    required String title,
    String description = '',
    File? thumbnailFile,
    void Function(double progress)? onProgress,
  }) async {
    final authClient = _authClient ?? await signIn();
    final youtube = YouTubeApi(authClient);

    final video = Video()
      ..snippet =
          (VideoSnippet()
            ..title = title
            ..description = description
            ..categoryId = '22') // People & Blogs
      ..status = (VideoStatus()..privacyStatus = 'private');

    final fileLength = await videoFile.length();
    final media = Media(videoFile.openRead(), fileLength);

    final response = await youtube.videos.insert(video, [
      'snippet',
      'status',
    ], uploadMedia: media);

    final videoId = response.id ?? '';

    if (videoId.isNotEmpty &&
        thumbnailFile != null &&
        await thumbnailFile.exists()) {
      try {
        final thumbLength = await thumbnailFile.length();
        final thumbMedia = Media(
          thumbnailFile.openRead(),
          thumbLength,
          contentType: 'image/jpeg',
        );
        await youtube.thumbnails.set(videoId, uploadMedia: thumbMedia);
      } catch (_) {
        // 썸네일 업로드 실패는 무시 (영상 업로드는 성공)
      }
    }

    return videoId;
  }
}
