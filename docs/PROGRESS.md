# AutoVlog 진행 상황

## 지금 상태
Flutter → Tauri(React+TS 화면, Rust 처리) 이전 끝. 새 앱은 `app/`에 있고 Flutter 코드는 삭제했다(옛 코드는 git 기록, 커밋 "Flutter 앱 삭제" 이전). 안드로이드 앱·모델 설치 화면은 오너 결정으로 옮기지 않음.

실행: `cd app && npm install && npm run tauri dev` (ffmpeg/ffprobe가 PATH에 있어야 함). 검사: `cd app/src-tauri && cargo test`.

## 완료
- 사진 폴더 + 영상 폴더 → 촬영 시각순 읽기. EXIF(로컬)와 MP4 creation_time(UTC→로컬) 시간대 맞춤 (`media.rs`, 자정 넘기는 변환 검사 있음).
- 영상마다 4초 추천 구간 최대 8개(음량 0.6 + 움직임 0.4, 겹치지 않음). 원본 Dart 분석(astats RMS, signalstats+scdet 장면전환 제외 움직임)을 옮김 (`analysis.rs`).
- 분석은 640px 저해상도 프록시(AAC) 위에서 하고, 같은 프록시를 미리보기로 쓴다. 결과는 앱 데이터 `cache/`에 저장.
- 타임라인(촬영 순서 컷 목록) + 컷 편집: 추천 구간 칩 클릭으로 교체, 시작·끝 슬라이더로 조절/직접 지정, 사진 길이 조절.
- FFmpeg 렌더(`render.rs`): 컷별 1920x1080/30fps 조각 → 재인코딩 없이 이어붙임. 사진은 정지 컷(무음), 영상은 원음. 원본 main의 오디오 수정(`asetpts=PTS-STARTPTS`를 `aresample` 앞에) 적용, 늦게 시작하는 컷의 소리가 살아 있는지 보는 검사 `late_cut_keeps_original_audio`.
- 렌더 직후 길이·전체 디코드·무음 구간(사진 밖 무음 개수 포함)을 화면에 표시.

## 확인 (2026-12-03, 260725: 사진 31장 + 영상 3개[3GB/1.7GB/88MB, 4K])
- 불러오기 34컷, 영상 3개 분석·프록시 완료. 교체(추천 #3), 끝 조절(−1.5초), 직접 지정(3.0–9.0초) 모두 동작. 총 1:14.5.
- 렌더 결과: 74.52초(계획 74.5초), H.264 1920x1080 + AAC, 전체 디코드 오류 0, 무음은 0–60.0초·66.0–68.0초 두 곳이며 모두 사진 컷. 영상 구간은 소리 있음.
- 편집이 MP4에 반영됨(SSIM, 출력 프레임 vs 원본 프레임): 교체한 컷 0.63(새 구간) vs 0.16(예전 구간), 직접 지정한 컷 0.98(3.0초) vs 0.31(예전 구간). 소리: 늦게 시작하는 교체 컷(원본 66초~) 평균 -22.0 dB, 최대 -3.4 dB.
- 사진 31장은 EXIF Orientation 태그가 없어(픽셀이 이미 회전됨) 회전 문제 없음.
- 스크린샷 `docs/screens/`, 렌더 파일 `C:\Users\syj24\Pictures\autovlog-tauri-260725.mp4`.

## 2차 작업 (2026-12-03)
- 원음 검사: `late_cut_keeps_original_audio`를 오디오 시작이 늦은 소스 + 선두 무음 검사로 강화. 단 `-ss`를 `-i` 앞에 쓰는 한 필터 순서를 바꿔도 실제 렌더는 통과하므로(타임스탬프가 이미 0) 순서는 `audio_filter_resets_pts_before_resample`가 문자열로 고정한다(순서를 뒤집으면 실패 확인함).
- 렌더 구조 변경: 컷마다 영상 조각(무음)과 정확한 길이의 PCM을 따로 만들어 각각 이어붙이고, 길이는 1/30초 단위로 맞춘다. 이전 방식(조각에 AAC 포함)은 컷 56개에서 소리가 영상보다 1.4초 길어졌다(컷당 ~23ms). 테스트 `many_cuts_keep_audio_and_video_in_sync`.
- 알려진 ffmpeg 현상: 소스의 오디오 시작이 영상보다 0.1초 이상 늦고 컷이 그보다 앞에서 시작하면 `apad`가 멈춘다는 관찰이 있었다(3차에서 지금 ffmpeg로 오디오 지연 0.1~5초 × 컷 시작 0~15초를 돌려 봤으나 재현 안 됨 → 원인 미확정, 시간 제한으로 방어).
- 편집: 되돌리기/다시하기(Ctrl+Z / Ctrl+Shift+Z, 슬라이더 드래그는 한 단계), 컷 앞·뒤 이동, 삭제.
- 추천: 장면 전환(scdet)을 후보에 반영(경계를 가로지르면 ×0.8), "다음 추천 구간" 대체 선택, 선호 점수(±0.15 한도, 로지스틱 학습, 앱 데이터 `prefs.json`). 원본의 CLIP 임베딩 858차원 선호는 이식하지 않음(로컬 신호 4개만 사용). 분석 캐시에 버전을 넣어 점수 방식이 바뀌면 프록시는 두고 분석만 다시 한다.
- 자막/발화: 원본 `faster_whisper_cli.py`(+HF 캐시 `Systran/faster-whisper-base`)를 외부 명령으로 호출(whisper.cpp는 이 PC에 없음). 발화 구간으로 첫 자동 선택의 시작·끝이 문장 중간에서 잘리지 않게 보호(최대 1.5초 이동), 컷별 자막 번인(`subtitles` 필터, 맑은 고딕).
- BGM: 사용자가 고른 음악 파일, 발화 구간에서만 −75% 덕킹(0.25초 램프), 최종 믹스 2패스 loudnorm(−14 LUFS, TP ≤ −1.5), LUFS·true peak를 렌더 보고에 표시.
- Gemma: `llama-cli --image` 외부 명령(아래 "외부 도구 위치") + 원본이 쓰던 `gemma-4-E2B-it-Q4_K_M.gguf`/`mmproj-BF16.gguf`를 앱 데이터 `autovlog_models`에서 찾음. 모델·실행 파일이 없으면 꺼짐(점수 0, 순서 영향 없음). 3차 작업에서 설치·실제 호출 확인함.
- 사진 선별: PhotoPick(`C:\Users\syj24\projects\photopick\src-tauri`)을 path 의존성으로 사용(코드 복사 없음, PhotoPick 저장소 수정 없음; 그쪽 작업 트리의 미커밋 변경 상태로 빌드됨). `<루트>/export/<날짜>` 또는 `<사진폴더>/export`에 사진이 있으면 그것만 사용, 없으면 dHash 중복 그룹(해밍 ≤18)별 미적 점수 최고 한 장. PhotoPick 모델(`%APPDATA%\com.autovlog.photopick\models`)이 없으면 점수 없이 전부 표시. 사진 1장당 약 1.7초(260725의 JPG 72장 → 약 2분).
- 편집안: `bundle.json`/`edit.json`/`SKILL.md`(원본 형식) 내보내기·불러오기와 검증(알 수 없는 소스, 길이 초과, 사진 시작≠0, 다른 프로젝트 거부). 실제 Codex/Claude 호출은 하지 않음(원본 경로·이미지·대사 전달은 오너 확인 필요).
- 박자: beat_this(MIT)를 `tools/beat_this_cli.py` 사이드카로 호출(venv `%LOCALAPPDATA%\AutoVlog\beatenv` 또는 `AUTOVLOG_BEAT_PYTHON`), 컷 끝을 박(다운비트 우선)에 맞추고 영상 속 강한 소리(onset)가 박에 오도록 시작 조정(대사 중간은 건드리지 않음). 박이 불규칙한 곡은 맞춤 끄고 표시. "직접 박자 넣기": 음악 재생 + 스페이스 탭 → 탭 구간으로 BPM, 탭 평균으로 첫 박 계산, 첫 탭을 마디 첫 박으로 간주, 되돌리기(Backspace)/다시 넣기 가능. 오디오 출력 지연 보정은 없음.
- 자동 편집 버튼: 불러오기 → 분석·발화 보호 → (BGM 박자가 있으면) 박자 맞춤 → 렌더. 개발 모드(`npm run tauri dev`)에서는 `window.__av`로 화면 없이 구동 가능(검증용).

- 업로드·원본 지우기(날짜 화면 버튼 3개): 원본 main 7d23d26의 `sync.mjs`를 `app/tools/upload-sync/`로 가져와 줄임(매일 자동 실행·30일 규칙 삭제, 명령은 `photos|videos|cleanup <날짜>`, 앱이 node로 호출, 토큰·기록은 기존 `~/.autovlog-sync`). 구글포토는 `Pictures\export\<날짜>`의 JPG만, 유튜브는 `Pictures\cam\<날짜>`의 MP4만(yenjo 채널 일부공개). ARW·cam 사진은 올리지 않으며 `check.mjs`(`classify`)가 깨지면 실패한다. 할당량(403)에 걸리면 남은 영상 개수를 보여 줌. 원본 지우기는 확인 창 후, 업로드가 확인된 영상(유튜브 처리 완료)과 export 사진만 휴지통으로, 나머지는 남기고 목록으로 알림.
  - 실제 시험(복사본만): export 사진 1장 + cam 5초 영상 1개를 `C:\tmp\uptest`에 만들어 업로드→지우기 1·2회. 사진 올림→휴지통, 영상 올림(unlisted)→처리 전엔 남김→처리 후 휴지통, ARW·cam 사진은 올려지지 않고 남음. 시험으로 생긴 구글포토 사진(test_photo.jpg)과 유튜브 영상 `g0nhJaX_rko`(test_clip, 일부공개)는 오너가 직접 지워야 한다. `uploads.json`은 시험 전 백업으로 되돌림.

## 확인 (2026-12-03 2차, 260725 자동 편집)
- 입력: cam/260725의 JPG 72장 + 영상 3개, BGM `velvet_dreams_90s.wav`(beat_this 90.9 BPM, 다운비트 46). 사진은 중복 그룹 대표만 53장, 총 56컷.
- 렌더 결과(`out\autovlog-20261203-013954.mp4`): 길이 123.13초(계획과 같음), 영상·소리 길이 일치, 전체 디코드 오류 0, 무음 0곳(BGM), 통합 −13.9 LUFS, true peak −1.1 dBTP.
- 박자: 컷 끝 56개 모두 박 위치와 0ms 차이(곡이 짧아 격자를 반복해 계산), 그중 51개가 다운비트. 출력 영상에서 ffmpeg scdet이 찾은 장면 전환 29개는 모두 계획된 컷 경계와 일치(나머지는 비슷한 사진끼리라 장면 전환으로 안 잡힘).
- 자막이 실제 프레임에 구워짐 확인(`docs/screens/subtitle_frame.png`). 직접 박자 넣기: 8번 탭(660ms 간격) → 89.8 BPM, 첫 박 0.60초(`docs/screens/tap_panel.png`).
- 화면: `docs/screens/auto_beat_report.png`(타임라인·업로드/지우기 버튼·LUFS 표시).
- 아직 못 해본 것: 실제 귀로 듣는 박자 느낌, 탭 입력의 오디오 출력 지연 보정, Gemma 실제 호출.

## 3차 작업 (2026-12-03): 남은 위험 정리
### 외부 도구 위치 (고정: `%LOCALAPPDATA%\AutoVlog`)
- `beatenv\` beat_this용 venv, `llama\` llama.cpp 공식 Windows 빌드(b12927 CPU), `models\` Gemma GGUF + mmproj. 앱 코드는 `ff::tools_dir()` 하나로 이 위치를 찾고, 환경 변수(`AUTOVLOG_BEAT_PYTHON`, `AUTOVLOG_LLAMA_CLI`)가 있으면 그쪽이 우선. 지워져도 아래 명령으로 다시 만든다.
- beat_this(PowerShell 한 줄): `python -m venv $env:LOCALAPPDATA\AutoVlogeatenv; & $env:LOCALAPPDATA\AutoVlogeatenv\Scripts\pip install beat-this soundfile` (첫 실행 때 체크포인트 `final0`을 내려받음. 확인: velvet_dreams_90s.wav 박 출력 정상).
- Gemma(원본 Flutter 앱과 같은 `unsloth/gemma-4-E2B-it-GGUF`의 `gemma-4-E2B-it-Q4_K_M.gguf` 3.1GB + `mmproj-BF16.gguf` 1.0GB, 무료·로그인 없음)는 `models\`에, 실행 파일은 `gh release download b12927 -R ggml-org/llama.cpp -p llama-b12927-bin-win-cpu-x64.zip` 후 `llama\`에 풀면 된다.
- **`llama-mtmd-cli.exe`는 b12927에서 시작 직후 0xC0000409로 죽는다**(텍스트만 줘도, CPU·Vulkan 둘 다). 같은 zip의 `llama-cli.exe`가 `--image`/`--mmproj`를 지원해 그걸 쓰도록 `gemma.rs`를 바꿈(`-st -rea off`, 출력의 배너·에코된 프롬프트를 걷어내고 답만 파싱).
- Gemma 확인: 260725 캐시 분석 후보 8개(영상 하나)를 실제 호출 → 0.6~0.8점으로 갈림(검사 `cargo test gemma_real -- --ignored --nocapture`, 52초). 앱의 순서식 `점수 + 0.3×장면점수`에서 기본 점수 0.33인 351–355초 구간(0.8)이 347·365초 구간(0.7)보다 앞으로 올라옴. 후보당 호출 5~6초(모델을 매번 새로 읽음). `Pictures\export°725`는 이 PC에 없음(날짜 폴더 안 사진 쪽 export만 쓰임).
### 손떨림 보정·편집 세션 (Flutter에서 옮김)
- 손떨림: 푸터의 "손떨림" 체크 → 영상 컷마다 vidstab 2패스(컷 구간만, 렌더 때 1080p 프레임 위에서; 부드럽게 50프레임·최적 확대, 원본 Flutter 기본값). 원본의 "흔들림 점수 ≥ 0.35인 클립만" 조건은 옮기지 않았다: 원본 점수는 vidstab 텍스트 trf(`LM` 줄)를 읽는데 이 PC의 ffmpeg는 바이너리 trf를 써서 그 경로는 항상 실패하고, 대체 경로(scdet)도 로그 형식이 달라 0이 나왔다(직접 확인). 그래서 체크하면 모든 영상 컷에 적용(렌더가 느려짐). Gyroflow 경로는 옮기지 않음(vidstab만). 결과: 렌더 보고에 "보정 N컷".
  - 검사 `render::tests::stabilize_reduces_shake`: 정적 장면을 흔들며 찍은 합성 영상, 보정하면 프레임 간 차이(YAVG)가 60% 미만으로 줄어야 통과.
  - 실제 날짜: 260725 영상 3개(자동 편집, 손떨림 켬) → 3컷 모두 보정, 렌더 15.27초, 디코드 오류 0, −14.6 LUFS. 이 과정에서 소리 없는 컷만 있는 렌더가 loudnorm(−inf)으로 실패하던 문제를 찾아 고침(무음이면 정규화 생략, 라우드니스 −99로 제한).
- 편집 세션: Flutter에는 저장 코드가 실제로 없었음(문서에만 이름이 있었다). 새 앱: 컷이 있으면 1초 뒤 자동 저장(앱 데이터 `session.json`: 사진/영상 폴더, BGM, 자막·손떨림 체크, 분석·발화·박자 정보 포함 컷 목록, 임시 파일에 쓴 뒤 이름 바꾸기), 헤더의 "저장된 편집 이어서 하기" 버튼으로 복원(원본이 사라진 컷은 뺌, BGM은 박자 다시 분석). 검사 `session::tests`.
  - 실제 날짜: 260725 자동 편집 뒤 페이지를 새로고침(컷 0개) → 복원하니 컷 3개의 구간·후보 8/8/2개·발화 165/94/1개가 저장 전과 완전히 같았다(WebView2 원격 디버깅으로 `window.__av` 구동).

### 오디오 apad 정지
- 현재 ffmpeg로는 재현 안 됨(위 참고). 원인 미확정이라 오디오 조각 ffmpeg에 60초 제한을 걸고(`ff::ffmpeg_timeout`), 시간이 넘으면 그 컷만 무음으로 대체. 검사 `ff::tests::stalled_ffmpeg_is_killed`(끝나지 않는 ffmpeg가 제한 시간에 죽는지).

## 한계 / 알아둘 것
- 사진 컷은 2초 고정 기본값(슬라이더로 변경). 세로 사진은 검은 여백으로 맞춤.
- 추천 칩은 마우스를 올리면 미리보기(컷은 그대로), 클릭하면 교체. 시작·끝 슬라이더는 한쪽이 다른 쪽을 넘으면 길이를 유지한 채 같이 움직인다.
- 시간순 정렬이라 서로 다른 날짜 폴더를 같이 넣으면 날짜 순으로 이어진다.
- 렌더 출력은 앱 데이터 `out/`에 저장(고정 위치, 저장 위치 선택 없음).
- 프록시 생성은 큰 4K 파일(3GB)에서 수 분 걸린다.

## 다음 할 일
탭 입력 오디오 출력 지연 보정, 귀로 듣는 박자 확인.
