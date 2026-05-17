# AI Editing Improvement Plan

AutoVlog의 AI 영상 인식, 편집 결정, 렌더링 품질을 단계적으로 개선하기 위한 작업 계획이다.

## Current Baseline

이미 반영된 개선사항:

- 영상 샘플 프레임을 여러 장 분석하고 `scene`, `keywords`, 점수를 병합한다.
- `ClipAnalysis`에 `sampleScenes`, `shakeScore`를 추가했다.
- 스토리 생성 프롬프트에 영상 샘플 흐름, 모션, 흔들림 정보를 포함한다.
- 모션 분석을 `motionScore`와 `shakeScore`로 분리했다.
- 오디오 하이라이트는 순간 피크가 아니라 짧은 구간 평균 에너지 기준으로 잡는다.
- 편집 결정에 스토리 필요도, 사람 등장, 흔들림 감점, 유사 장면 연속 완화, 엔딩 후보 재배치를 반영한다.
- 렌더링은 검은 패딩 대신 crop 기반 화면 채우기와 명시적 H.264 품질 옵션을 사용한다.

검증 상태:

- `flutter analyze` 통과
- `flutter test` 통과

## Implementation Order

### 1. Story Clip Reference Stability

목표:

- `StoryChapter.clip_indices`가 편집 순서 변경 후 잘못된 클립을 가리킬 수 있는 구조를 제거한다.
- 스토리 챕터와 편집 클립 매핑을 index 기반에서 안정적인 clip id/path 기반으로 전환한다.

수정 후보:

- `lib/models/clip_analysis.dart`
- `lib/services/ai_analyzer.dart`
- `lib/services/edit_decision.dart`
- `lib/screens/clip_editor_panel.dart`
- `assets/prompts/generate_story.txt`

작업:

- `StoryChapter`에 `clipPaths` 또는 내부용 stable id 매핑을 추가한다.
- AI 응답은 기존 `clip_indices`를 유지하되, 파싱 직후 현재 usable list 기준으로 path/id로 변환한다.
- `EditPlanEditor.chapterLabel(...)`은 최종 index가 아니라 clip path/id로 label을 찾는다.
- 편집 순서 변경, 삭제 후에도 챕터 label이 엉뚱한 클립에 붙지 않도록 한다.

완료 기준:

- 클립 재정렬 후에도 챕터 라벨이 원래 의도한 클립에 유지된다.
- `flutter analyze`, `flutter test` 통과.

### 2. Analysis Cache

목표:

- 같은 파일을 반복 분석할 때 AI 프레임 분석, 오디오 분석, 모션 분석을 재사용한다.
- 이후 개선 실험 속도를 높인다.

수정 후보:

- `lib/services/app_state.dart`
- 새 파일: `lib/services/analysis_cache.dart`
- `lib/models/clip_analysis.dart`

작업:

- cache key: file path + modified time + file size + sample offset + analyzer version.
- cache value:
  - frame-level `ClipAnalysis`
  - merged video analysis
  - `audioHighlightStart`
  - `motionScore`
  - `shakeScore`
  - subtitle segments는 선택적으로 별도 cache.
- 앱 support directory 아래 JSON 파일로 저장한다.
- analyzer version 상수로 캐시 무효화를 제어한다.

완료 기준:

- 같은 폴더를 두 번째 실행할 때 AI 분석 호출 수가 줄어든다.
- 파일이 수정되면 캐시를 쓰지 않는다.
- 캐시 오류가 있어도 파이프라인 전체가 실패하지 않는다.

### 3. Editing Debug UI

목표:

- 사용자가 왜 해당 클립이 선택됐는지 확인할 수 있게 한다.
- 이후 알고리즘 개선 효과를 사람이 판단하기 쉽게 만든다.

수정 후보:

- `lib/screens/clip_editor_panel.dart`
- `lib/models/clip_analysis.dart`
- `lib/services/edit_decision.dart`

작업:

- 편집 카드에 다음 값을 작게 표시한다.
  - AI score
  - motion
  - shake
  - sample count
  - highlight start
- `EditClip` 또는 별도 metadata에 선택 이유를 저장한다.
- 예: `고득점`, `사람 등장`, `스토리 핵심`, `흔들림 감점`, `오디오 하이라이트`.

완료 기준:

- 편집 화면에서 각 클립의 주요 분석 신호를 확인할 수 있다.
- UI가 좁은 화면에서 깨지지 않는다.

### 4. Subtitle-Based Highlighting

목표:

- Whisper 자막을 단순 오버레이가 아니라 편집 신호로 활용한다.
- 중요한 발화가 포함된 구간을 하이라이트 후보로 반영한다.

수정 후보:

- `lib/services/whisper_transcriber.dart`
- `lib/services/app_state.dart`
- `lib/services/edit_decision.dart`
- `lib/models/clip_analysis.dart`

작업:

- `ClipAnalysis`에 speech 기반 highlight 후보를 추가한다.
- 자막 segment 길이, 발화 밀도, 감탄/웃음/키워드 등을 기준으로 점수화한다.
- speech highlight가 있으면 `_highlightStartFor(...)`에서 visual/audio/speech를 함께 blend한다.
- 무음 또는 자막 없는 구간은 trim 후보에서 감점한다.

완료 기준:

- 대화 영상에서 실제 발화가 있는 구간이 더 자주 선택된다.
- 자막이 꺼져 있거나 Whisper가 없으면 기존 동작을 유지한다.

### 5. Beat Grid Editing

목표:

- BPM 기반으로 클립 길이만 맞추는 수준에서, 컷 시작 시점까지 beat grid에 맞춘다.
- BGM 에너지와 영상 모션을 더 잘 맞춘다.

수정 후보:

- `lib/services/bpm_analyzer.dart`
- `lib/services/edit_decision.dart`
- `lib/services/audio_analyzer.dart`
- `lib/models/clip_analysis.dart`

작업:

- `BpmAnalyzer` 결과를 BPM 하나가 아니라 beat offset/confidence까지 확장한다.
- `_snapToBeat(...)` 후보를 1/2/4 beat에서 2/4/8 beat 또는 bar 단위로 확장한다.
- 클립 누적 시작 시간이 beat grid에 맞도록 duration을 조정한다.
- 모션 높은 클립은 BGM 에너지 높은 구간에 배치한다.

완료 기준:

- BGM이 있을 때 컷 전환이 박자와 더 잘 맞는다.
- BPM 분석 실패 시 기존 편집 로직으로 fallback한다.

### 6. Stronger Shake Analysis

목표:

- 현재 `scdet` 기반 흔들림 휴리스틱을 실제 카메라 흔들림에 더 가까운 분석으로 개선한다.

수정 후보:

- `lib/services/motion_analyzer.dart`
- `rust/gyroflow_stabilizer/src/lib.rs`
- 새 FFI 함수 또는 별도 analyzer service

작업 옵션:

- Option A: FFmpeg `vidstabdetect` 사용 가능 여부 확인 후 transform log에서 흔들림 지표 계산.
- Option B: Rust/Gyroflow 쪽 optical flow 결과에서 motion variance, rotation variance, feature tracking confidence 노출.
- Option C: OpenCV 기반 프레임 특징점 추적 별도 도입.

권장:

- 먼저 Option A로 빠르게 적용 가능성을 검증한다.
- 성능/정확도 한계가 있으면 Option B로 확장한다.

완료 기준:

- 빠른 pan/장면 전환과 손떨림을 더 잘 구분한다.
- 흔들림 높은 클립은 짧게 쓰거나 안정화 대상으로 표시된다.

### 7. Render Options And Hardware Encoder

목표:

- crop만 고정하지 않고 영상별/사용자별 출력 방식을 선택할 수 있게 한다.
- 가능한 환경에서는 하드웨어 인코더로 렌더 속도를 높인다.

수정 후보:

- `lib/services/renderer.dart`
- `lib/services/app_state.dart`
- 관련 설정 UI

작업:

- fit mode 추가:
  - crop
  - pad
  - blur background
  - smart crop
- FFmpeg encoder probe 추가:
  - Windows: `h264_nvenc`, `h264_qsv`, `h264_amf`
  - macOS: `h264_videotoolbox`
  - fallback: `libx264`
- 인코더별 옵션 분기.

완료 기준:

- 사용자가 출력 fit mode를 선택할 수 있다.
- 지원 환경에서는 하드웨어 인코더를 사용하고, 실패하면 `libx264`로 fallback한다.

## General Rules

- 각 단계는 별도 커밋 단위로 작업한다.
- 단계마다 `flutter analyze`와 `flutter test`를 통과시킨다.
- 파이프라인 실패보다 fallback을 우선한다.
- 모델 JSON 응답은 항상 깨질 수 있으므로 parser는 방어적으로 유지한다.
- 사용자 수동 편집 결과를 자동 알고리즘이 덮어쓰지 않도록 한다.

