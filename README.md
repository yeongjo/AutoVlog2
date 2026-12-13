# AutoVlog

사진 폴더와 영상 폴더를 읽어 촬영 순서대로 컷을 만들고, 영상은 소리·움직임·장면 설명으로 좋은 4초 구간을 골라 주는 데스크톱 브이로그 편집기입니다. 고른 구간을 손으로 고친 뒤 FFmpeg로 MP4를 렌더링합니다. Tauri(화면은 React+TypeScript, 처리는 Rust)이며 `app/`에 있습니다.

## 하는 일

- 사진 + 영상 폴더 읽기(EXIF/MP4 시각 맞춤), 사진은 중복 그룹 대표 선별(PhotoPick) 또는 `export` 폴더 사용
- 영상별 추천 구간 8개(음량·움직임·장면 전환, 선택한 것을 학습), 장면 설명 점수(Gemma, 선택 사항)
- 타임라인 편집: 구간 교체·조절, 이동·삭제, 되돌리기, 편집 세션 자동 저장과 이어하기
- 자막(SenseVoiceSmall + Silero VAD), 발화 구간 보호, BGM(발화 중 덕킹, −14 LUFS), 박자 맞춤(beat_this) / 직접 박자 넣기
- 손떨림 보정(vidstab, 컷 단위), 시작 화면(폴더 열기·최근 프로젝트), AI 편집안 적용(렌더 없이, 되돌리기 가능)
- 편집안 내보내기/불러오기(Codex·Claude용 bundle/edit.json), 구글포토·유튜브 업로드, 원본 지우기

## 실행

```powershell
cd app
bun install
bun run tauri dev      # ffmpeg/ffprobe가 PATH에 있어야 함
cd src-tauri; cargo test
```

외부 도구(beat_this venv, llama.cpp, Gemma 모델)는 `%LOCALAPPDATA%\AutoVlog`에 둡니다. 설치 명령은 [docs/PROGRESS.md](docs/PROGRESS.md)의 "외부 도구 위치"를 보세요. 없으면 해당 기능만 꺼집니다.

## 구조

```text
app/src/         화면 (React + TypeScript)
app/src-tauri/   처리 (Rust): 분석, 렌더, 박자, 자막, 세션, 편집안
app/tools/       사이드카: beat_this, SenseVoice, 업로드/지우기(node), 편집안 SKILL
docs/            진행 상황, 확인 기록, 스크린샷
```

이전 Flutter 앱은 Tauri로 옮긴 뒤 삭제했습니다(옛 코드는 git 기록에 있습니다). 안드로이드 앱과 모델 설치 화면은 옮기지 않았습니다.
