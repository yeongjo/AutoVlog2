# YouTube 업로드 설정 가이드

## 1. Google Cloud Console

1. https://console.cloud.google.com 접속
2. 프로젝트 생성 또는 선택
3. **APIs & Services → Library** → "YouTube Data API v3" 검색 → 활성화

## 2. OAuth 2.0 클라이언트 ID 생성

**APIs & Services → Credentials → Create Credentials → OAuth client ID**

- Application type: **Desktop app**
- Name: `AutoVlog Windows` 등 알아보기 쉬운 이름
- 생성 후 **Client ID**와 **Client secret** 복사

## 3. client_id / client_secret 설정

Client ID와 Client secret은 코드에 직접 저장하지 않고 `.env`에 둔다.

프로젝트 루트에 `.env` 파일 생성:

```env
YOUTUBE_CLIENT_ID=YOUR_CLIENT_ID.apps.googleusercontent.com
YOUTUBE_CLIENT_SECRET=YOUR_CLIENT_SECRET
```

`.env`는 `.gitignore`에 포함되어 있으므로 커밋하지 않는다.

실행 옵션으로도 전달할 수 있다. `--dart-define` 값이 있으면 `.env`보다 우선한다.

PowerShell:

```powershell
flutter run -d windows `
  --dart-define=YOUTUBE_CLIENT_ID="YOUR_CLIENT_ID.apps.googleusercontent.com" `
  --dart-define=YOUTUBE_CLIENT_SECRET="YOUR_CLIENT_SECRET"
```

Google Cloud Console → Credentials → 생성한 Desktop app 클라이언트에서 복사.

## 4. OAuth Consent Screen 설정

**APIs & Services → OAuth consent screen**

- User Type: External (개인 앱) 또는 Internal
- Scopes 추가: `https://www.googleapis.com/auth/youtube.upload`
- Test users: 본인 Gmail 추가 (앱 검증 전까지 필수)

## 5. 실행 및 로그인

```bash
flutter pub get
```

앱에서 YouTube 업로드를 누르면 브라우저가 열리고 Google 로그인/권한 승인 화면이 표시된다.
승인 후 앱으로 돌아오면 업로드가 진행된다.

## 보안 참고

- PC용 Desktop app OAuth는 `client_secret`을 사용함
- 실제 배포 앱에서는 secret을 코드에 하드코딩하지 않는 구성이 더 안전함
- `youtube.upload` scope만 허용 → 업로드만 가능, 삭제/수정 불가
- 앱 배포 시 Google 앱 검증(verification) 권장
