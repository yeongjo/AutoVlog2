import 'dart:io';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:extension_google_sign_in_as_googleapis_auth/extension_google_sign_in_as_googleapis_auth.dart';
import 'package:googleapis/youtube/v3.dart';

class YouTubeUploadService {
  // TODO: Google Cloud Console에서 발급한 클라이언트 ID로 교체
  // docs/youtube_upload_setup.md 참고
  static const _clientId = 'YOUR_CLIENT_ID.apps.googleusercontent.com';

  static final _googleSignIn = GoogleSignIn(
    clientId: _clientId,
    scopes: [
      'https://www.googleapis.com/auth/youtube',
    ],
  );

  static Future<GoogleSignInAccount?> signIn() async {
    try {
      return await _googleSignIn.signIn();
    } catch (e) {
      throw Exception('Google 로그인 실패: $e');
    }
  }

  static Future<void> signOut() => _googleSignIn.signOut();

  static bool get isConfigured => _clientId != 'YOUR_CLIENT_ID.apps.googleusercontent.com';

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
    final account = _googleSignIn.currentUser ?? await signIn();
    if (account == null) throw Exception('로그인 취소됨');

    final httpClient = await _googleSignIn.authenticatedClient();
    if (httpClient == null) throw Exception('인증 클라이언트 생성 실패');

    final youtube = YouTubeApi(httpClient);

    final video = Video()
      ..snippet = (VideoSnippet()
        ..title = title
        ..description = description
        ..categoryId = '22') // People & Blogs
      ..status = (VideoStatus()..privacyStatus = 'private');

    final fileLength = await videoFile.length();
    final media = Media(videoFile.openRead(), fileLength);

    final response = await youtube.videos.insert(
      video,
      ['snippet', 'status'],
      uploadMedia: media,
    );

    final videoId = response.id ?? '';

    if (videoId.isNotEmpty && thumbnailFile != null && await thumbnailFile.exists()) {
      try {
        final thumbLength = await thumbnailFile.length();
        final thumbMedia = Media(thumbnailFile.openRead(), thumbLength, contentType: 'image/jpeg');
        await youtube.thumbnails.set(videoId, uploadMedia: thumbMedia);
      } catch (_) {
        // 썸네일 업로드 실패는 무시 (영상 업로드는 성공)
      }
    }

    return videoId;
  }
}
