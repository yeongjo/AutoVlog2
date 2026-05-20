# AutoVlog

AutoVlog는 사진과 영상 폴더를 분석해 짧은 브이로그/요약 영상을 자동으로 만드는 Flutter 앱입니다. 로컬 AI 모델로 장면을 분석하고, 오디오/모션/자막/손떨림 보정 옵션을 반영해 MP4 영상을 렌더링합니다.

## 주요 기능

- 사진/영상 폴더 스캔 및 자동 선택
- 로컬 GGUF 멀티모달 모델 기반 클립 분석
- 영상 샘플 프레임 추출 및 하이라이트 구간 선택
- 오디오 하이라이트, BGM BPM, 모션 점수 분석
- BGM 추가, 원본 오디오 유지 여부 설정
- Whisper 또는 faster-whisper CLI 기반 자동 자막
- Gyroflow 기반 손떨림 보정 옵션
- 16:9 가로 / 9:16 세로 렌더링
- 렌더 후 결과 확인 및 재편집 흐름
- YouTube 업로드 연동 설정 문서 제공

## 기술 스택

- Flutter / Dart
- Provider
- llama.cpp GGUF via `llama_cpp_dart`
- FFmpeg
- media_kit
- Whisper 또는 faster-whisper CLI
- Rust FFI 기반 `gyroflow_stabilizer`
- Google APIs for YouTube upload

## 프로젝트 구조

```text
lib/
  models/      클립 분석, 미디어, 편집 계획 모델
  screens/     모델 설정, 홈, 진행, 결과, 편집 화면
  services/    AI 분석, 미디어 스캔, 렌더링, 자막, 업로드, 상태 관리
assets/
  prompts/     AI 분석/스토리 생성 프롬프트
docs/
  youtube_upload_setup.md  YouTube 업로드 설정 가이드
  editor_timeline_plan.md  타임라인 편집기 UI 기획
rust/
  gyroflow_stabilizer/     손떨림 보정 네이티브 모듈
```

## 사전 준비

### Flutter

Flutter SDK와 대상 플랫폼 빌드 환경이 필요합니다.

```bash
flutter doctor
flutter pub get
```

### 로컬 AI 모델

앱 첫 실행 시 모델 설정 화면에서 아래 파일을 다운로드하고 로드합니다.

- `gemma-4-E2B-it-Q4_K_M.gguf`
- `mmproj-BF16.gguf`

모델은 앱 지원 디렉터리의 `autovlog_models` 폴더에 저장됩니다.

### FFmpeg

데스크톱에서는 `ffmpeg`가 PATH에 있거나 실행 파일 옆에 있어야 합니다. Android/iOS에서는 `ffmpeg_kit_flutter_new`를 사용합니다.

```bash
ffmpeg -version
```

### 선택 기능

자동 자막을 사용하려면 `whisper` 또는 `faster-whisper` CLI가 설치되어 있어야 합니다.

YouTube 업로드를 사용하려면 Google Cloud Console에서 YouTube Data API와 OAuth 클라이언트를 설정해야 합니다. 자세한 내용은 `docs/youtube_upload_setup.md`를 참고하세요.

## 실행

```bash
flutter run
```

Windows 데스크톱 예시:

```bash
flutter run -d windows
```

Android 예시:

```bash
flutter run -d android
```

## 기본 사용 흐름

1. 앱을 실행하고 AI 모델을 다운로드/로드합니다.
2. 사진과 영상이 있는 폴더를 선택합니다.
3. 자동 선택된 미디어 목록을 확인하고 필요하면 포함 여부를 조정합니다.
4. BGM, 자막, 손떨림 보정, 목표 길이, 화면 비율을 설정합니다.
5. `자동 편집 시작`을 눌러 분석과 렌더링을 실행합니다.
6. 결과 화면에서 MP4 파일을 확인하거나 편집 계획을 조정해 다시 렌더링합니다.

## 추가 문서

- [YouTube 업로드 설정](docs/youtube_upload_setup.md)
- [타임라인 편집기 UI 기획](docs/editor_timeline_plan.md)

## 개발 메모

현재 루트 README는 프로젝트 소개와 실행 안내를 담당합니다. 세부 기능 기획이나 긴 UI 아이디어는 `docs/` 아래 문서로 분리해 관리합니다.

 # 패키지 설치                                                                                                                
  pip install torch torchvision clip pillow
                                                                                                                               
  # clip은 openai 것                                           
  pip install git+https://github.com/openai/CLIP.git

  # 실행
  python tools/laion_test.py --folder "C:/사진폴더"

  # 상위 10장만 보기
  python tools/laion_test.py --folder "C:/사진폴더" --top 10

  # 6점 이상만
  python tools/laion_test.py --folder "C:/사진폴더" --min-score 6.0