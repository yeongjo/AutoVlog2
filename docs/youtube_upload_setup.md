# YouTube 업로드 설정 가이드

## 1. Google Cloud Console

1. https://console.cloud.google.com 접속
2. 프로젝트 생성 또는 선택
3. **APIs & Services → Library** → "YouTube Data API v3" 검색 → 활성화

## 2. OAuth 2.0 클라이언트 ID 생성

**APIs & Services → Credentials → Create Credentials → OAuth client ID**

- Application type: **Android**
- Package name: `com.example.autovlog` (실제 패키지명 확인: `android/app/build.gradle`의 `applicationId`)
- SHA-1 fingerprint: 아래 명령으로 획득

```bash
# debug keystore (개발용)
keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android -keypass android

# release keystore (배포용)
keytool -list -v -keystore <your-keystore-path> -alias <alias>
```

SHA-1 줄만 복사해서 입력.

## 3. google-services.json 설치

Credentials 페이지 → 앱 다운로드 아이콘 → `google-services.json` 다운로드  
→ `android/app/google-services.json` 에 배치

## 4. 코드에 client_id 입력

`lib/services/youtube_upload_service.dart` 파일 열고:

```dart
// TODO: 아래 값을 실제 값으로 교체
static const _clientId = 'YOUR_CLIENT_ID.apps.googleusercontent.com';
```

Google Cloud Console → Credentials → 생성한 클라이언트 → Client ID 복사

## 5. OAuth Consent Screen 설정

**APIs & Services → OAuth consent screen**

- User Type: External (개인 앱) 또는 Internal
- Scopes 추가: `https://www.googleapis.com/auth/youtube.upload`
- Test users: 본인 Gmail 추가 (앱 검증 전까지 필수)

## 보안 참고

- `client_secret`은 Android OAuth에 없음 (PKCE 방식)
- `youtube.upload` scope만 허용 → 업로드만 가능, 삭제/수정 불가
- 앱 배포 시 Google 앱 검증(verification) 권장
