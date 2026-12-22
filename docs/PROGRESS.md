# AutoVlog 진행 상황

## 지금 상태
Flutter → Tauri(React+TS 화면, Rust 처리) 이전 끝. 새 앱은 `app/`에 있고 Flutter 코드는 삭제했다(옛 코드는 git 기록, 커밋 "Flutter 앱 삭제" 이전). 안드로이드 앱·모델 설치 화면은 오너 결정으로 옮기지 않음.

실행: `cd app && npm install && npm run tauri dev` (ffmpeg/ffprobe가 PATH에 있어야 함). 검사: `cd app/src-tauri && cargo test`, `cd app && npm test`(미리보기 시간 계산).

## 완료
- 폴더 하나(7차부터, 아래) → 촬영 시각순 읽기. EXIF(로컬)와 MP4 creation_time(UTC→로컬) 시간대 맞춤 (`media.rs`, 자정 넘기는 변환 검사 있음).
- 영상마다 추천 구간 최대 8개(21차부터 2.5초 창, 그 전엔 4초)(음량 0.6 + 움직임 0.4, 겹치지 않음). 원본 Dart 분석(astats RMS, signalstats+scdet 장면전환 제외 움직임)을 옮김 (`analysis.rs`).
- 분석은 640px 저해상도 프록시(AAC) 위에서 하고, 같은 프록시를 미리보기로 쓴다. 결과는 앱 데이터 `cache/`에 저장.
- 타임라인(촬영 순서 컷 목록) + 컷 편집: 추천 구간 칩 클릭으로 교체, 시작·끝 슬라이더로 조절/직접 지정, 사진 길이 조절.
- FFmpeg 렌더(`render.rs`): 컷별 1920x1080(28차부터 4K 소스면 3840x2160, 29차부터 항상 3840x2160)/30fps 조각 → 재인코딩 없이 이어붙임. 사진은 정지 컷(무음), 영상은 원음. 원본 main의 오디오 수정(`asetpts=PTS-STARTPTS`를 `aresample` 앞에) 적용, 늦게 시작하는 컷의 소리가 살아 있는지 보는 검사 `late_cut_keeps_original_audio`.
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
- 자막/발화: (9차에서 SenseVoiceSmall로 교체, 아래) 원본 `faster_whisper_cli.py`(+HF 캐시 `Systran/faster-whisper-base`)를 외부 명령으로 호출(whisper.cpp는 이 PC에 없음). 발화 구간으로 첫 자동 선택의 시작·끝이 문장 중간에서 잘리지 않게 보호(최대 1.5초 이동), 컷별 자막 번인(`subtitles` 필터, 맑은 고딕).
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
- 사진 컷 기본 1.3초, 영상 컷 기본 2.5초(21차, 슬라이더로 변경). 세로 사진은 흐린 배경으로 채움(10차).
- 추천 칩은 마우스를 올리면 미리보기(컷은 그대로), 클릭하면 교체. 시작·끝 슬라이더는 한쪽이 다른 쪽을 넘으면 길이를 유지한 채 같이 움직인다.
- 시간순 정렬이라 서로 다른 날짜 폴더를 같이 넣으면 날짜 순으로 이어진다.
- 렌더 출력은 앱 데이터 `out/`에 저장(고정 위치, 저장 위치 선택 없음).
- 프록시 생성은 큰 4K 파일(3GB)에서 수 분 걸린다.

## 4차 작업 (2026-12-03): 취향·미적 점수·손떨림·컷 분할

- 영상 후보의 가운데 프레임에서 백업의 LAION 미적 점수와 CLIP ViT-L/14 임베딩을 계산한다. 768차원 임베딩과 90개 분석 특징을 합친 858차원 입력을 사용한다. 미적 점수는 추천과 선택한 구간의 화면에 반영한다.
- 좋아요·싫어요는 파일과 시작·끝 시각으로 저장하며 같은 구간의 새 응답이 이전 것을 대체한다. 폴더 단위 보류 평가로 균형 정확도와 로그 손실을 비교한다. 두 지표 모두 악화되지 않고 하나는 개선돼야 승인할 수 있다. 자동 추천은 응답을 만들지 않는다. 활성 모델은 승인 후 바뀌며 이전 모델 복원·초기화가 가능하다. CLIP 입력이 없을 때는 기존 4신호 점수를 사용한다. Flutter SharedPreferences 응답은 자동으로 가져오지 않는다.
- 손떨림을 켜면 평균 흔들림 점수 0.35 이상인 영상 컷만 보정한다. 이번 구현은 `vidstabdetect=fileformat=ascii`로 로컬 모션을 읽어서 이 PC의 바이너리 TRF 문제를 해결한다. 자이로를 찾으면 Gyroflow 실행 파일로 해당 구간을 보정한다. 자이로가 없거나 Gyroflow를 실행할 수 없으면 vidstab으로 처리한다. 소리는 원본 컷에서 가져온다. 이전 앱에서 저장해 둔 컷의 흔들림 정보가 비어 있으면 날짜 폴더를 다시 불러와 분석한다.
- 미리보기 재생 위치에서 영상 컷을 나눌 수 있다. 실행 취소와 다시 실행 이력에 포함되며 Ctrl+Y도 지원한다. Flutter의 빈 공간을 남기는 삭제, 다중 편집 트랙, BGM 기준점·자막·Gyroflow 세부 설정 화면은 이 작업에 포함되지 않았다.

### 외부 도구 복구

- `%LOCALAPPDATA%\AutoVlog\clip\`에 `clip_visual.onnx`, `aesthetic_mlp.onnx`, `onnxruntime.dll`과 같은 배포본의 `onnxruntime_providers_shared.dll` 및 `DirectML.dll`을 둔다. CLIP과 런타임은 이 PC의 `%APPDATA%\com.autovlog.photopick\models\`의 기존 세트를 사용했고 미적 모델은 Flutter 백업 `ignored/`의 ONNX를 연결했다. 전용 경로에 세 파일이 없으면 PhotoPick 경로도 찾는다. 둘 다 없으면 영상 임베딩과 미적 점수를 끄고 기존 알고리즘을 사용한다.
- Gyroflow는 기존 winget 설치본을 찾는다. 다시 설치할 때는 `winget install --id Gyroflow.Gyroflow -e`를 쓰거나 공식 Windows 압축을 `%LOCALAPPDATA%\AutoVlog\gyroflow\`에 풀어 `Gyroflow.exe`를 둔다. `GYROFLOW_PATH`로 직접 지정할 수도 있다. Flutter 전용 보정 DLL 대신 Gyroflow CLI를 사용한다. 이 도구와 모델 파일은 Git에 포함하지 않는다.
- 도구를 켠 뒤 기존 분석에 점수가 없으면 앱을 다시 시작하고 해당 소스의 캐시 `<키>.json`을 별도 위치에 보관한 뒤 폴더를 다시 불러온다. `<키>.mp4` 프록시는 재사용한다.

### 실제 영상 검증

- `cargo test` 43개 통과, 선택 검사 4개. 그중 실제 영상 검사 3개 별도 통과. `npm run build` 통과.
- `cargo test real_ -- --ignored --nocapture --test-threads=1`. 260725의 영상 3개 모두 자이로가 있었고 추천 후보 18개가 모두 임계값 이상이었다. 보류 평가와 임계값 아래 컷 비교를 위해 260726 영상 2개를 추가했다.
- 실제 후보 30개에 테스트 규칙으로 좋아요 15개·싫어요 15개를 기록했다. 응답 직후 순서는 유지됐고 승인 뒤 추천 순서가 바뀌었다. 복원하면 원래 순서로 돌아왔으며 반대 응답으로 검증이 악화된 모델은 승인되지 않았다. 이는 실제 미디어로 한 기능 검증이며 오너의 취향을 측정한 결과는 아니다.
- 점수 0.161인 컷과 1.000인 컷을 이어서 렌더했다. 높은 컷 1개만 Gyroflow로 보정됐고 6초 출력의 전체 디코드가 통과했다. 무자이로 vidstab 경로는 합성 영상으로 검증했다.
- Tauri 화면에서 260725 영상 3개의 분석과 미리보기를 확인했고, 컷 분할·실행 취소·다시 실행을 검증했다. 화면은 `docs/screens/taste-editor.png`, `docs/screens/taste-model.png`에 남겼다.

## 5차 작업 (2026-12-05): main 정리·탭 지연 보정
- main에는 이 브랜치가 이미 합쳐져 있었고(0139df0) 원본 폴더에 미커밋 변경은 없었다. 손떨림의 "흔들린 컷만 보정"(기준 `shake::THRESHOLD`=0.35, ascii trf로 측정)도 4차 작업으로 main에 있어 다시 만들지 않았다. 실제 확인(`cargo test real_only_shaky -- --ignored`): 260725 영상 3개 후보 구간 흔들림 0.72~1.0, 260726 영상 중 점수 0.161 컷은 보정 안 되고 1.000 컷만 Gyroflow로 보정(보정 1컷, 디코드 오류 0).
- 직접 박자 넣기 지연 보정: `beat::TAP_LATENCY`=0.12초(상수 하나)를 모든 탭에서 뺀다(박자 간격은 그대로, 첫 박만 앞당김). 검사 `late_taps_are_pulled_back_onto_the_beat`: 0.15초 늦고 흔들린 탭 → 박 오차 보정 전 153ms, 후 32ms. 사람마다 다르면 상수만 바꾸면 된다(귀로 확인은 아직).
- 흔들림 기준 0.35는 260725 추천 구간 18개가 전부 넘고 전체 30개 중 27개가 넘어, 이 영상들에선 거의 걸러 내지 못한다(260725 안의 낮은 점수 구간은 따로 렌더해 보지 않음). 값은 `shake::THRESHOLD` 하나로 조절.
- apad 정지: 이번 작업에서는 재시도하지 않음(3차 결론 그대로, 60초 제한 방어 유지). 후보: `apad` 대신 `apad=whole_dur` 같은 길이 제한 패딩.

## 6차 작업 (2026-12-05): BGM 시작점

- BGM 시작점 창에서 슬라이더로 0.1초씩 옮겨 미리 듣고 "여기부터"로 적용한다. 편집 세션에 곡과 시작점을 함께 저장하며, 이전 세션은 0초에서 재생한다. 화면은 `docs/screens/bgm-start.png`.
- 렌더는 시작점부터 믹스하고, 곡 끝에 닿으면 원곡 처음부터 이어서 반복한다. 덕킹과 2패스 loudnorm은 기존 설정을 사용한다.
- 자동 분석과 직접 넣은 박자는 원곡 시각으로 보관한다. 컷에 맞출 때 시작점을 빼므로 시작점 변경 후에도 같은 박자 데이터를 쓴다. 직접 박자 넣기의 미리 듣기는 선택한 시작점부터 재생한다.
- `npm run build` 통과. `cargo test` 47개 통과, 선택 검사 4개. 합성 음원으로 시작점과 반복을, 박자 검사로 이동한 박·다운비트와 컷 끝을 확인했다. 30fps 변환은 누적 컷 끝을 반올림해 컷이 많아도 오차가 쌓이지 않게 했다.
- 실제 260725 자동 편집 56컷을 `velvet_dreams_90s.wav`의 30.1초부터 렌더했다(`autovlog-20261205-212419.mp4`, 127.267초, 전체 디코드 통과, −14.0 LUFS). 출력 첫 1초와 원곡 30.1초 구간의 파형 상관계수는 0.9991, 반복 뒤 원곡 시작부와는 0.99999였다. 56개 컷 끝은 이동한 박자에서 최대 13.3ms 차이였다. 앱 재시작 후 30.1초가 복원되는 것을 확인하고, 시험 전 `session.json`을 해시가 같은 원본으로 되돌렸다.

## 7차 작업 (2026-12-12): 폴더 하나·섬네일/파형·구독 AI·전체 보기

- **폴더 하나**: 사진/영상 입력 두 칸을 "폴더" 한 칸으로 합쳤다. `media::scan(folder)`가 하위 폴더까지 JPG/JPEG/PNG와 MP4/MOV를 모두 읽는다(Sony `DCIM/…`, `PRIVATE/M4ROOT/CLIP` 포함). `export`와 `THMBNL`(Sony 영상 섬네일 JPG) 폴더는 사진으로 읽지 않는다. 날짜 export 폴더(`<루트>/export/<날짜>` 또는 `<폴더>/export`)가 있으면 사진은 그것만, 없으면 중복 그룹 대표만(기존 규칙). 이전 세션(`photos`/`videos`)은 복원할 때 영상 폴더→사진 폴더 순으로 `folder`로 옮긴다. 검사 `media::tests::one_folder_brings_in_photos_and_videos`.
  - 복원한 세션은 썸네일·프록시가 안 보이던 문제(asset 범위가 저장되지 않음)를 고쳤다: 복원 때 `allow_folder`로 폴더·export·캐시를 다시 허용.
  - 업로드·원본 지우기는 그대로(날짜 = 폴더 이름, 버튼으로만, 구글포토는 export JPG만, 유튜브는 cam MP4만 yenjo 일부공개). `check.mjs` 통과.
  - 실제: `Pictures\cam\260725` 한 폴더 → 56컷(사진 53 + 영상 3), 이전 두 폴더 결과와 같음.
- **섬네일·파형**: 영상 컷 막대 위쪽에 섬네일 14장(프록시 키프레임만 디코드), 아래쪽에 소리 파형(dynaudnorm 후 showwavespic). 추천 구간은 파형 줄에 파란 띠, 선택 구간은 검은 테두리, 재생 위치는 빨간 선. 캐시 `cache/<키>.strip.jpg`, `<키>.wave.png`(영상마다 한 번, 처음 볼 때 생성). 검사 `analysis::tests::strip_makes_thumbnails_and_waveform_once`.
- **전체 보기·새 컷**: 막대를 누르면 그 위치로 가서 전체 영상을 자유 재생(반복 버튼 꺼짐). 반복 버튼을 다시 누르면 구간 반복. "+" 버튼은 재생 위치부터 4초 새 컷을 현재 컷 뒤에 추가(되돌리기 가능). 실제: 막대 30% 클릭 → 2:05 재생(구간 3:45 밖), + → 2:10–2:14 새 컷.
- **구독 AI 편집안**: 헤더의 선택(로컬 AI / Claude / Codex / Antigravity, 이 PC에 설치된 CLI만 보임) + "자동 편집". 구독 AI를 고르면 불러오기(분석은 로컬) 뒤 앱 데이터 `ai/<시각>/`에 기존 교환 형식(bundle.json·edit.json·SKILL.md·참고 이미지, 영상 참고 이미지는 섬네일 줄)을 쓰고 CLI를 그 폴더에서 비대화식으로 실행(`claude -p --permission-mode acceptEdits`, `codex exec -s workspace-write -C`, `agy -p --mode accept-edits --add-dir`), 15분 제한. 고쳐진 edit.json을 검증해 타임라인에 바로 반영(되돌리기 가능, 렌더는 안 함). 미설치·실패·시간 초과·edit.json 안 바뀜·잘못된 구간은 오류 줄에 이유를 보인다. API 키·과금 호출 코드는 없다. 검사 `ai::tests`(가짜 CLI로 성공·무변경·범위 오류·실패·시간 초과, 엔진별 인자, PATH 감지). 실제 구독 AI 호출은 하지 않았다(설치 감지는 3개 모두 확인).
  - 한계: `.exe`만 찾는다(`.cmd` 전용 설치는 안 보임). 요청·길이·모델 입력은 10차에서 추가.
- 화면: `docs/screens/one-folder-track.png`, `free-browse.png`, `add-cut.png`. `cargo test` 51개 통과(선택 4), `npm run build` 통과.

## 8차 작업 (2026-12-13): 구독 AI 사진 바둑판

- 편집안 교환 폴더에서 사진 참고 이미지를 한 장씩 복사하는 대신 12장씩(4열×3행, 칸 384×288, 칸 사이 6px 회색 줄, 1554×876 이하) `photos_sheet_N.jpg`로 묶는다(`exchange::contact_sheet`, ffmpeg `xstack`+`drawtext`, 각 칸 왼쪽 위에 노란 번호 1~12, 행 순서). 시트 폭이 비전 모델이 줄이지 않는 긴 변(~1568px) 안이라 사진 12장이 이미지 1장 값으로 간다.
- `bundle.json`의 사진 항목: `referenceImage: "photos_sheet_N.jpg"`, `sheetCell: k`(1부터). 영상은 그대로 14프레임 띠 `reference_<i>.jpg`(`sheetCell: null`). 시트에 사진이 1장뿐이거나 ffmpeg가 실패하면(글꼴 `C:/Windows/Fonts/arialbd.ttf` 없음 등) 그 사진들은 예전처럼 `reference_<i>.jpg`로 복사된다.
- `SKILL.md`와 `ai.rs` 프롬프트에 바둑판 읽는 법(칸 번호 ↔ `sheetCell`)을 넣었다. import 검증은 바뀌지 않음(`sourceId`는 여전히 `source.path`).
- 검사 `exchange::tests::photos_share_numbered_sheets_and_import_still_validates`(사진 14장+영상 1개 → 시트 2장·매핑·크기·영상 유지·import, 사진 1장이면 개별 복사). `cargo test` 52개 통과(선택 5), `npm run build` 통과.
- 실제: `cargo test real_photo_sheets -- --ignored`로 260725 사진 72장 → 시트 6장(15초). 직접 열어 번호·사진이 선명한지 확인(`docs/screens/photos-sheet.jpg`). 실제 구독 AI 호출은 이번에도 하지 않음.

## 9차 작업 (2026-12-13): 자막 엔진 SenseVoiceSmall

- faster-whisper base 대신 SenseVoiceSmall(int8) + Silero VAD를 `app/tools/sensevoice_cli.py`(sherpa-onnx)로 돌린다. VAD 구간마다 한 번 인식하므로 구간의 시작·끝이 그대로 자막 타임스탬프(최소 무음 0.4초, 최대 8초로 끊음). `faster_whisper_cli.py`는 삭제.
- 파이썬은 `beat.rs`와 같은 `ff::venv_python`: `AUTOVLOG_SPEECH_PYTHON` → `%LOCALAPPDATA%\AutoVlog\beatenv\Scripts\python.exe` → `python`.
- 태그(`<|ko|>`, `<|NEUTRAL|>`, `<|Speech|>`, `<|woitn|>` 등)는 Rust `speech::clean`에서 지우고, 글자·숫자가 없는 구간(VAD 잡음 ".")은 버린다(sherpa-onnx 2.0.4는 이미 태그를 빼고 주지만 방어). 캐시는 `<키>.sensevoice.speech.json`이라 예전 `<키>.speech.json`은 읽지 않는다(지우지도 않음).
- 설치(총 약 230MB, `~/.cache/huggingface`의 faster-whisper-base는 건드리지 않음):
  - `& $env:LOCALAPPDATA\AutoVlog\beatenv\Scripts\pip install sherpa-onnx` (2.0.4)
  - `%LOCALAPPDATA%\AutoVlog\sensevoice\`에 `model.int8.onnx`(239MB)·`tokens.txt`(sherpa-onnx 릴리스 `asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2`에서 꺼냄) + `silero_vad.onnx`(0.6MB, 같은 릴리스). 없으면 자막만 꺼짐(오류 줄에 이유).
- 검사 `speech::tests::sensevoice_tags_are_stripped`(태그 제거, 잡음 구간 버림, 보호 동작). `cargo test` 53개 통과(선택 6), `npm run build` 통과.
- 실제(`cargo test real_sensevoice -- --ignored --nocapture`): 260725 `C2304.MP4`(3분 45초 대화) → 41구간, 오디오 추출 포함 13.2초(CPU). 첫 대사 19.75–21.36초 "곡 기록할 때.", "아 알아봤어요 우리 바다는 몸이 잘떼기라도 하지 계곡은 잘떼지도 않아 맞지?", "진짜 거미줄이죠." 등. 같은 구간을 faster-whisper base는 "계곡"을 "제국"으로 적었다(8초). 남은 오류: 겹친 글자("비슷한한가"), 빠른 말에서 띄어쓰기가 조각나는 구간("알 아 보고"), 고유명사.

## 10차 작업 (2026-12-13): 구독 AI 지시·자막 교정·세로 사진·모델/취소

- **요청·목표 길이**: 구독 AI를 고르면 헤더 아래 보조 줄에 요청 한 줄(예: 잔잔하게, 바다 장면 위주), 길이(자동/30초/1분/2분/3분/5분), 모델이 나온다. 자동 = 현재 컷 합계. `bundle.json`에 `request`·`targetDurationMs`, `ai.rs` 프롬프트에 길이와 요청(있을 때만)이 들어간다(`exchange::Brief`). 화면 `docs/screens/ai-settings.png`.
- **모델**: 기본 = "기본 모델"(`--model` 없음, CLI 설정 그대로). 목록은 이 PC에서 확인한 값으로 고정(`ai::MODELS`): Claude `sonnet/opus/fable`(별칭), Codex `gpt-6.2-sol/gpt-6.2-astra/gpt-6.1-sol/gpt-6-luna`(`~/.codex/models_cache.json`의 보이는 모델), Antigravity `gemini-4-neon-high/gemini-4-carbon-high/claude-opus-5-5-high/claude-sonnet-5-5-medium`(`agy models`). 목록에 없는 모델은 거부. Codex는 `exec --model m`, 나머지는 맨 앞 `--model m`. CLI가 바뀌면 목록을 다시 확인할 것.
- **실행 중·취소**: 보조 줄이 경과 시간 + 현재 단계로 바뀌고 취소 버튼이 생긴다. 단계는 CLI의 마지막 출력 줄(Claude는 `--verbose --output-format stream-json`이라 "Read bundle.json", "Write edit.json"처럼 도구·파일 이름). `ff::run_watch`가 0.5초마다 출력을 넘기고, 취소·시간 초과 때 `taskkill /T /F`로 자식 프로세스까지 끝낸다(시간 초과도 같은 경로라 Gyroflow 등도 하위 프로세스까지 정리). 오류 줄에 "취소했습니다". 화면 `ai-running.png`, `ai-cancelled.png`(가짜 `claude.exe`를 PATH 앞에 두고 실제 앱에서 실행→취소, 가짜 프로세스 0개 남음 확인).
- **자막 교정**: `SKILL.md`·프롬프트에 SenseVoice 자막(`analysis.subtitles`)의 오타·겹친 글자·띄어쓰기를 문맥대로 고쳐 말이 있는 영상 컷마다 `subtitleText`에 넣으라고 지시. 빈틈 수정: 예전엔 `subtitleText`를 컷의 `speech`에 덮어써서 BGM 덕킹이 컷 전체로 퍼졌다. 이제 컷의 `caption`으로 따로 두고(세션에도 저장), 렌더(`render::Cut.caption`)에서 있으면 원시 구간 대신 컷 전체 한 줄로 번인, `""`면 자막 없음, 자막 체크를 끄면 둘 다 안 나간다. 편집기 영상 아래에 교정 자막을 보여 준다. 실제 구독 AI 호출은 이번에도 하지 않음(교정 품질 미확인).
- **세로 사진**: 사진 컷은 같은 사진을 꽉 채워 흐리게(480×270에서 gblur, 밝기 −0.12) 깐 위에 원본을 얹고, 1.0↔1.05 줌을 컷마다 번갈아(짝수 컷 줌인, 홀수 줌아웃) 건다. 사진을 한 번만 합성해 4K로 키운 뒤 `zoompan`(d=프레임 수)으로 줄여 떨림이 없다(28차: 실제로는 떨려서 `perspective`로 바꿈). 사진을 반복 입력하지 않아 더 빠르다.
  - 실제: `cargo test real_portrait -- --ignored --nocapture` — `cam/260706/DSC03063.JPG`(6000×4000, EXIF 회전 6 → 세로) 3초 컷 2개, 3.7초에 렌더, 6.00초, 디코드 오류 0. 왼쪽 300px 띠의 최소 밝기 YAVG 66(검은 여백 아님). 가운데 영역의 프레임 간 차이 1.37~2.97(멈춘 프레임 없음, 튐 없음). 첫/마지막 프레임 `docs/screens/portrait-photo-zoom.jpg`.
- 검사: `ai::tests`(요청·길이·모델 인자, 다른 CLI 모델 거부, 단계 표시, 취소 시 손자 프로세스까지 멈춤), `exchange::tests`(bundle의 request·target), `render::tests::portrait_photo_fills_frame_and_zooms_smoothly`, `corrected_caption_wins_over_raw_subtitles`. `cargo test` 58개 통과(선택 7), `npm run build` 통과.

## 11차 작업 (2026-12-13): 그리드 섬네일 구간 표시·추천 간격

- **왼쪽 그리드 구간 표시**: 영상 컷 섬네일 아래쪽에 전체 영상 길이 대비 구간 바(어두운 바 위, 현재 컷은 파란색, 같은 영상의 다른 컷은 은은한 흰색). 메타 줄은 영상 컷이면 촬영 시각 대신 `0:21–0:25`(초 단위), 사진 컷은 그대로 촬영 시각. 툴팁에 촬영 시각 · 구간 / 영상 길이. 줄바꿈 없음(`white-space: nowrap`). 사진 카드에는 바 없음. 화면 `docs/screens/grid-clip-range.png`(260517 세션 + C2206에서 컷 3개: 0:21, 0:50, 1:12).
- **추천 간격**: 추천 구간끼리 시작이 `4초 + GAP(3초)` 이상 떨어져야 한다(딱 붙은 두 구간은 점수 높은 쪽만). 첫 후보는 항상 남으므로 짧은 영상도 최소 1개. `analysis::VERSION` 5로 올림 → 프록시는 재사용, 분석만 다시. 검사 `analysis::tests::touching_spans_keep_only_the_better_one`.
- `cargo test` 59개 통과(선택 7), `npm run build` 통과. 알려진 불안정: `ai::tests::fake_cli_edit_lands_and_failures_say_why`가 `cancel_stops_the_cli_and_its_children`와 같은 전역 `CANCEL`을 써서 병렬 실행 때 가끔 "취소했습니다"로 실패(다시 돌리면 통과, 이번 변경과 무관).

## 12차 작업 (2026-12-13): BGM 끝점 기준·폴더별 편집 기록

- **BGM 끝점 기준**: BGM 창 위쪽에서 시작점/끝점을 고른다. 끝점이면 슬라이더 위치가 영상 마지막 순간에 들리는 음악 시각이고, 아래에 실제로 쓰일 구간(`1:04.1 – 2:52.0 · 영상 끝 맞춤`, 곡이 반복되면 `· 반복`)이 보인다. 미리 듣기는 끝점 5초 전부터 끝점까지 재생하고 멈춘다. "여기서 끝내기"/"여기부터 시작"으로 적용, 푸터 버튼은 `BGM 끝 2:52.0`. 화면 `docs/screens/bgm-end.png`.
  - 계산은 `mix::Pin` 하나: `Start(s)` 그대로, `End(e)`는 `(e − 영상길이) mod 곡길이`(영상이 끝점보다 길면 곡을 돌아 정확히 e에서 끝남). 렌더는 30fps로 맞춘 실제 전체 길이로 시작 시각을 다시 계산하므로 컷을 더하고 빼거나 길이를 바꿔도 항상 끝점에서 끝난다. 화면의 구간 표시와 직접 박자 넣기 미리 듣기는 같은 식(TS `musicStart`)을 쓴다.
  - 박자 맞춤(끝점 기준): 전체 길이를 유지해 시작 시각이 변하지 않게 하고, 마지막 컷이 남는 길이를 받아 끝점에서 끝난다(나머지 컷 끝은 박에). 마지막 컷이 짧거나 원본이 모자라 길이를 못 받으면 박자 격자가 조금 어긋난다(끝점은 여전히 정확).
  - 세션: `bgmEnd`(없으면 시작점 기준, 이전 세션 그대로 동작).
- **폴더별 편집 기록**: 자동 저장 때 `session.json`과 함께 앱 데이터 `sessions/<폴더 경로를 영숫자·_로 바꾼 이름>.json`에도 쓴다(대소문자·`\`/`/`·끝 슬래시 무시, 파일 안의 폴더로 다시 확인). 불러오기를 누르면 그 폴더 기록이 있으면 분석 없이 바로 복원(사라진 원본 제외, `allow_folder` 다시 허용)하고 푸터에 "이전 편집 기록을 불러왔어요 [처음부터 다시]". 예전 `session.json`만 있어도 그 폴더면 이어서 연다. "자동 편집"은 항상 처음부터 다시 분석한다. 헤더의 "저장된 편집 이어서 하기"는 그대로 최신 세션.
- 검사: `mix::tests::end_pin_follows_the_video_length_and_wraps_around_the_song`, `end_pinned_bgm_finishes_exactly_on_the_end_point`(합성 곡 330→880Hz 경계를 끝점으로, 출력 마지막·반복 위치를 `atrim`으로 측정; 끝점을 50ms 어긋나게 바꾸면 실패 확인. `-ss` 입력 탐색은 수십 ms 틀려서 쓰지 않음), `beat::tests::end_pin_keeps_the_length_so_inner_cuts_sit_on_the_grid_it_implies`, `session::tests::each_folder_comes_back_with_its_own_edit`(A 저장→B 저장→A 다시 열기, 컷·끝점 복원, 예전 단일 세션 호환). `cargo test` 63개 통과(선택 7), `npm run build` 통과.
- 실제 앱: 260517 세션(35컷 1:47.9) + `Becoming I Judah Earl…mp3`(3:04) 끝점 2:52.0을 창 한 번 띄워 캡처. 시험 전 `session.json`은 해시가 같은 백업으로 되돌리고 시험으로 생긴 `sessions/`는 지웠다. 귀로 들어 본 끝맺음 확인과 실제 렌더 파일 확인은 안 함.

## 13차 작업 (2026-12-13): 렌더 전 전체 미리보기

- **전체 미리보기**: 푸터 렌더 버튼 옆 `▷ 전체 미리보기`(누르면 1번 컷부터 재생, 한 번 더 누르거나 진행 막대 옆 `편집`으로 돌아감). 2열 그리드 + 오른쪽 스테이지는 그대로, 스테이지 자리에 플레이어(`FullPreview`, `main.tsx`)가 들어간다.
  - 영상 컷: 프록시의 `[start, end)`를 재생. `<video>` 두 개를 번갈아 써서(영상 컷 순번 % 2) 다음 영상 컷은 미리 불러와 시작점에 멈춰 둔다. 재생 중인 영상이 시계 역할이라 버퍼링 중엔 시간이 멈춘다. 사진 컷은 벽시계, 렌더처럼 흐린 배경(cover + blur) 위 원본 + 1.0↔1.05 줌(짝수 컷 줌인, 홀수 줌아웃). 다음 사진은 숨긴 `<img>`로 미리 불러옴.
  - 자막(체크 켜짐): 교정 자막 `caption`이 있으면 그것(`""`면 없음), 없으면 그 시각의 SenseVoice 줄을 화면 아래에.
  - BGM: `musicStart`(시작점/끝점)로 정한 시각 + 경과 시간, 곡 끝에서 반복. 0.25초 넘게 어긋나면 다시 맞추고, 볼륨은 렌더와 같은 식(0.5, 발화 구간 −75%·0.25초 램프, 마지막 1.5초 페이드).
  - 진행 막대: 전체 길이 기준, 컷 경계 눈금, 현재 컷은 막대 아래 파란 줄, `0:56 / 1:47`, 클릭·드래그로 아무 시점이나 이동. 재생/일시정지(끝에서 누르면 처음부터).
  - 왼쪽 그리드: 재생 중인 컷이 선택(파란 테두리)되고 화면 밖이면 스크롤. 그리드 컷을 누르면 그 컷 시작으로 이동. 편집으로 돌아가면 마지막으로 보던 컷이 열려 있다.
  - 한계: 컷 길이를 렌더처럼 1/30초로 맞추지 않아 컷이 많으면 렌더와 몇 프레임 다를 수 있다. 손떨림 보정·loudnorm은 미리보기에 없다.
- 계산은 `app/src/preview.ts`(시각→컷·오프셋, BGM 시각, 발화 구간·덕킹 볼륨, 자막 선택; `musicStart`도 여기로 옮김). 검사 `app/tests/preview.test.mjs`(`npm test`, Node 24 타입 제거로 TS를 그대로 읽음): 경계 시각은 다음 컷, 끝을 넘으면 마지막 컷 끝, 끝점 BGM이 정확히 끝점에서 끝남, 램프 중간 볼륨, 교정 자막 우선.
- 실제 앱(창 한 번, WebView2 CDP로 조작): 260517 세션(35컷 1:47.9, BGM 시작 0:00). 사진 컷 재생 → 그리드 19번(영상) → 20번 영상으로 넘어감(다른 슬롯이 재생, 자막 "아닌니까.", BGM 51.6초 / 볼륨 0.125 = 발화 중 덕킹) → 21번 눌러 이동(자막 표시, BGM 56.0초 = 타임라인과 일치) → 막대 끝 클릭 시 35번 컷 1:45. 화면 `docs/screens/full-preview.png`(캡처 뒤 현재 컷 표시를 막대 아래 파란 줄로 바꿈, 다시 띄워 보지는 않음). 시험 전 `session.json`은 해시 같은 백업으로 되돌리고 `sessions/`는 지웠다. 귀로 들어 본 컷 전환 끊김 확인은 안 함.
- `cargo test` 63개 통과(선택 7), `npm test` 4개 통과, `npm run build` 통과.

## 14차 작업 (2026-12-13): 그리드 Delete 키·우클릭 메뉴

- **Delete/Backspace**: 선택된 컷을 확인 없이 바로 지운다. 입력칸(input·textarea·select·contenteditable)에 포커스가 있거나 직접 박자 넣기 창(거기선 Backspace = 마지막 탭 지우기)·BGM 시작 창·취향 학습 창이 열려 있으면 무시(창 두 개는 2026-12-13 후속으로 추가). 지운 뒤 다음 컷(마지막이었으면 이전 컷)을 선택(`preview.ts` `selAfterRemove`, 검사 `npm test`). 헤더 휴지통 버튼도 같은 함수.
- **되돌리기**: 기존 되돌리기 이력을 그대로 쓴다. 지우면 푸터에 4초간 `삭제됨 [되돌리기]`(누르면 Ctrl+Z와 같고 지운 컷이 다시 선택됨). 다른 편집이나 되돌리기를 하면 사라진다.
- **우클릭 메뉴**: 컷 카드를 우클릭하면 그 컷을 선택하고 앱 메뉴(앞으로 · 뒤로 · 삭제 Del)가 뜬다. 바깥 누르기·Esc·휠·창 벗어남으로 닫힘, 창 끝에서는 안쪽으로 당겨 잘리지 않음. 탐색기에서 열기·복제는 기존 코드에 없어 넣지 않았다(필요하면 Rust 명령 하나 + 메뉴 한 줄).
- 세션 자동 저장은 컷 목록이 바뀌면 그대로 저장된다(단, 마지막 한 컷까지 지워 0컷이 되면 기존처럼 저장하지 않아 직전 상태가 남는다). 전체 미리보기 중 마지막 컷을 지우면 편집 화면으로 돌아간다.
- 실제 앱(창 한 번, WebView2 CDP): 260517 세션 35컷. 4번 선택 → Delete → 34컷, 예전 5번이 4번 자리로 선택됨, 알림 표시 → 되돌리기 → 35컷, 4번 다시 선택. 입력칸에서 Backspace는 컷 그대로. 6번 우클릭 → 메뉴(`docs/screens/grid-context-menu.png`), Esc·바깥 클릭으로 닫힘, 창 오른쪽 아래 구석에서 열어도 창 안. 시험 전 `session.json`·`sessions/`는 백업으로 되돌림(해시 같음).
- `cargo test` 63개 통과(선택 7), `npm test` 5개 통과, `npm run build` 통과.

## 15차 작업 (2026-12-13): 그리드 드래그로 순서 바꾸기·영상 표시

- **드래그 순서 바꾸기**: 왼쪽 그리드 카드를 6px 넘게 끌면 드래그(그보다 짧으면 클릭 = 선택). 카드 복사본이 포인터를 따라오고 원래 자리는 흐려지며, 놓일 자리에 파란 세로 선. 포인터와 가장 가까운 카드의 왼쪽 절반이면 그 앞, 오른쪽 절반이면 그 뒤. 그리드 위·아래 48px 안으로 끌면 자동 스크롤(가장자리에 가까울수록 빠름). 놓으면 되돌리기 한 단계로 기록(Ctrl+Z), 옮긴 카드가 선택된다. Esc·창 벗어남은 취소. HTML5 drag가 아닌 포인터 이벤트라 창의 폴더 끌어 넣기와 겹치지 않고, 카드 이미지는 `draggable=false`. 세션 자동 저장은 컷 목록이 바뀌면 그대로, 전체 미리보기 중에는 선택된 컷으로 이동.
- **영상 표시**: 영상 카드만 왼쪽 위에 파란 배지(재생 삼각형 + `4.5초`, `--acc` 배경·흰 글자, 섬네일 위 그림자). 사진 카드에는 없음. 영상 카드 메타 줄의 길이(`4.5s`)는 배지와 겹쳐 뺐다(사진은 그대로).
- 계산은 `preview.ts` `dropAt`(가장 가까운 카드·앞/뒤)·`reorder`(틈 번호 → 새 순서), 검사 `npm test`(자기 자리 앞뒤 틈은 그대로, 맨 끝, 2열 격자 좌우 절반).
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR`의 디버그 exe + WebView2 CDP; 오너의 dev 앱은 켜 둔 채): 260517 세션 35컷(영상 19개 = 배지 19개). 3px 흔들린 클릭은 선택만, 1번을 5번 오른쪽으로 끌어 놓기 → 5번째 자리·선택, Ctrl+Z로 원래 순서, 아래 끝에 대고 있으면 스크롤, Esc 취소 시 순서 그대로. 화면 `docs/screens/grid-drag.png`(복사본이 놓일 선 일부를 가림). 시험 전 `session.json`·`sessions/`·`taste.json` 백업으로 되돌림(해시 같음).
- `cargo test` 63개 통과(선택 7), `npm test` 6개 통과, `npm run build` 통과.

## 16차 작업 (2026-12-13): 드래그 복사본이 놓일 선을 가리던 문제

- 끄는 카드 복사본을 60% 크기·반투명(0.6)으로 줄이고 포인터 오른쪽 아래(+14px)에 띄운다. 놓일 자리 선은 6px로 굵게, `z-index: 30`으로 복사본(20) 위에 그린다(`style.css`, `main.tsx`에서 포인터 기준 오프셋 dx/dy 제거).
- 실제 앱(별도 `CARGO_TARGET_DIR` 디버그 exe + 별도 WebView2 데이터 폴더 + CDP, 오너 앱은 켜 둔 채): 260517 세션 35컷, 1번을 5번 오른쪽 절반으로 끄는 중 캡처 `docs/screens/grid-drag.png` — 5·6번 사이 선이 끝까지 보이고 복사본은 그 오른쪽 아래. Esc로 취소해 35컷 그대로. `session.json`·`sessions/`·`taste.json` 해시 시험 전과 같음.
- `npm test` 6개 통과, `npm run build` 통과.

## 17차 작업 (2026-12-13): 렌더 진행 표시·완성본 유튜브 올리기

- **렌더 진행 줄**(푸터 위): `컷 12/35 만드는 중` → `잇는 중` → `소리 맞추는 중` → `검사 중`, 진행 막대, 경과 시간·`약 1:02 남음`(컷 단계에서만: 지금까지 컷당 시간 × 남은 컷 + 뒷단계 몫으로 컷 시간 10% 가정), `취소`. Rust `render-progress` 이벤트가 `(단계, 완료, 전체)`로 바뀜. 계산은 `preview.ts` `renderStatus`(검사 `npm test`), 단계 순서는 `render::tests::portrait_photo_fills_frame_and_zooms_smoothly`가 확인.
- **렌더 취소**: `render_cancel` → `render::CANCEL`. 컷 사이·단계 사이에 확인하고, 가장 느린 컷 영상 인코딩은 `ff::run_watch`로 돌려 바로 죽인다. 잇기·믹스·검사는 한 번 시작하면 끝까지(수 초). 취소하면 진행 줄만 닫히고 출력 파일은 생기지 않는다(앱 데이터 `work/`에 조각이 남지만 다음 렌더가 지움).
- **끝난 뒤 결과 줄**: `✓ autovlog-….mp4 [영상 열기] [폴더 열기] … [완성본 유튜브 올리기]`. `open_out`은 앱 `out/` 안의 MP4와 `https://youtu.be/<id>`만 연다(그 밖은 "렌더한 파일이 아닙니다").
- **완성본 유튜브 올리기**: `sync.mjs final <날짜> <파일>` — 원본 백업과 같은 토큰·계정·일부공개(unlisted), 제목 `<날짜 폴더> 브이로그`. 해시가 같은 기록에 영상 id가 있으면 다시 올리지 않고 그 영상을 알려 준다(`· 이미 올림`). 올리는 중엔 결과 줄에 `유튜브에 올리는 중`, 끝나면 `youtu.be/<id> · 일부공개` 버튼(누르면 브라우저). 진행률은 18차에서 추가.
  - 헤더의 기존 `유튜브 업로드`는 `원본 유튜브 백업`으로 이름만 바꿈.
  - `UPSYNC_DRY=1`이면 구글에 보내지 않고 가짜 id로 흐름만 돈다(`UPSYNC_HOME`을 임시 폴더로 같이 쓸 것).
- **원본 지우기 보호**: `classify`가 `autovlog-*.mp4`를 원본으로 치지 않고(cam에 옮겨 놔도 백업·지우기 안 함), `trashPlan`은 완성본 기록(`final: true`, 이름을 바꿔도 해시로 찾음)과 같은 파일을 남긴다. 검사 `check.mjs`(이제 `npm test`에서도 돈다, `tests/upload.test.mjs`).
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` 디버그 exe + 별도 WebView2 데이터 폴더 + CDP + `UPSYNC_DRY=1`·임시 `UPSYNC_HOME`, 오너 앱은 켜 둔 채): 260517 세션 35컷(손떨림 켬) 렌더 → 25초에 `컷 12/35 · 약 1:02 남음`(`docs/screens/render-progress.png`), 완료 1:47.9·디코드 통과·자이로 보정 12컷(`docs/screens/render-done.png`). 올리기(가짜) → `youtu.be/dry… · 일부공개`, 같은 파일 다시 → `already: true`, 제목 `260517 브이로그`. `open_out`/`sync final`에 `C:/Windows/…` 경로를 주면 거부. 다시 렌더 후 8초에 취소 → 진행 줄 닫힘, 오류 없음, ffmpeg 남지 않음, out 파일 안 생김. 시험 렌더 파일과 `work/`는 지웠고 `session.json`·`sessions/`·`taste.json`은 백업으로 되돌림(해시 같음). 실제 유튜브 업로드는 안 함(오너가 버튼으로).
- `cargo test` 63개 통과(선택 7), `npm test` 8개 통과, `npm run build` 통과.

## 18차 작업 (2026-12-13): 유튜브 업로드 진행률·취소

- **진행 줄**: `완성본 유튜브 올리기`와 `원본 유튜브 백업`이 렌더 진행 줄과 같은 자리·모양으로 `영상 2/3 · 유튜브 올리는 중 57%`, 막대, `200/350MB · 약 0:10 남음`, `취소`를 보인다(`영상 n/m`은 그날 올릴 영상이 둘 이상일 때만). 남은 시간은 지금 파일의 첫 바이트부터 잰 속도. 해시 계산 중(첫 줄 전)엔 0%.
- **sync.mjs**: 이어받기 업로드를 8MB 조각으로(전 16MB) 보내고 서버가 받을 때마다 `{"progress":[보낸 바이트, 크기, n, m]}` 줄을 찍는다. 마지막 줄이 결과 JSON(그대로). 원본 백업은 해시를 한 번만 계산해 올릴 개수를 먼저 센다. `UPSYNC_DRY=1` + `UPSYNC_YT_UPLOAD=<주소>`면 영상은 그 주소(가짜 서버 `app/tests/fake-youtube.mjs`, 단독 실행 `node tests/fake-youtube.mjs [조각당 ms]`)로 실제 조각 업로드를 한다.
- **Rust**: `run_sync`가 node 출력을 줄 단위로 읽어 진행 줄은 `upload-progress` 이벤트로, 나머지 마지막 줄은 결과로. `sync_cancel`은 node 프로세스 트리를 죽인다(`ff::kill_pid`); 이미 끝난 영상은 기록에 남고 끊긴 영상은 다음에 처음부터. 취소하면 진행 줄만 닫히고 오류는 안 보인다.
- 계산은 `preview.ts` `uploadStatus`. 검사: `npm test`의 `upload-progress.test.mjs`(가짜 서버로 `final` 16MB+ 파일 → 진행 0 → 8MB → 16MB → 끝, 같은 날 `videos`는 남은 영상 1/1만), `preview.test.mjs`(34%·120/350MB·남은 시간), `cargo test`의 `sync_progress_lines_stream_and_the_last_line_is_the_result`.
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` + 별도 WebView2 데이터 폴더 + CDP, 오너 앱은 켜 둔 채): 임시 cam 폴더 `260517`에 350MB 영상 3개, 가짜 서버(조각당 0.5초). 원본 유튜브 백업 → 4초 6%·24/350MB·약 0:22 → 16초 57% (`docs/screens/upload-progress.png`) → 30초 `영상 2/3` → 취소 → 진행 줄 닫힘, 오류 없음, sync.mjs 프로세스 없음, 기록엔 첫 영상만. 완성본 올리기 진행은 같은 경로라 화면으로는 안 봄(테스트로 확인). `session.json`·`sessions/`·`taste.json` 해시 시험 전과 같음. 실제 유튜브 업로드는 안 함.
- `cargo test` 64개 통과(선택 7), `npm test` 10개 통과, `npm run build` 통과.

## 19차 작업 (2026-12-13): 시작 화면·편집 흐름 3단계

- **시작 화면**: 앱을 켜면 `폴더 열기` 큰 버튼(창에 폴더를 끌어 넣어도 열림, 파일을 넣으면 그 파일의 폴더)과 최근 프로젝트 카드(첫 컷 섬네일, 날짜 폴더 이름, 컷 수·길이, 마지막 저장 시각, 최근 저장 순). 카드를 누르면 그 편집이 바로 열린다. 원본 폴더가 없으면 카드가 흐리고 누르면 "원본 폴더가 없습니다". 우클릭 `목록에서 빼기`는 그 폴더의 `sessions/` 파일(과 같은 폴더면 `session.json`)만 지운다. 편집 화면 왼쪽 위 집 아이콘으로 돌아감(작업 중엔 꺼짐). 목록은 Rust `session::recent`(`sessions/*.json` + 예전 `session.json`, 같은 폴더는 한 번), 섬네일 파일은 `recent_projects`가 asset 범위에 허용. 화면 `docs/screens/start-screen.png`.
- **편집 화면 위쪽 3단계**(`docs/screens/edit-flow.png`): ① 폴더 이름 ▾(다른 폴더 열기 · 처음부터 다시 분석) ② AI(로컬 AI/Claude/Codex/Antigravity) · 모델 · 목표 길이 · 요청 · `적용` ③ `렌더` · `내보내기/정리` ▾(구글포토 올리기 · 원본 유튜브 백업 · 원본 지우기). 오른쪽은 되돌리기·다시하기·`⋯`(취향 학습 · 편집안 내보내기 · 편집안 불러오기).
  - **적용**: 지금 컷들의 분석을 그대로 써서 편집안만 바꾼다(재분석·렌더 없음). 구독 AI면 요청·길이로 편집안, 로컬 AI면 소스마다 촬영 순서로 1위 추천 구간(발화 보호), 사진은 2초. BGM 박이 규칙적이면 바로 박자 맞춤까지 한 번에 하고 되돌리기 한 단계. 푸터에 8초간 `편집안 적용됨 [되돌리기]`. 요청칸에서 Enter도 적용.
  - 없앤 것: `자동 편집`(분석→AI→박자→렌더), 폴더 경로 입력칸·`불러오기` 버튼(시작 화면이 대신), 헤더의 `저장된 편집 이어서 하기`(최근 카드가 대신), 앞으로·뒤로·삭제 아이콘(우클릭 메뉴·드래그·Delete 키에 있음), 하단 `이전 편집 기록을 불러왔어요 [처음부터 다시]`, 별도 AI 설정 줄(실행 중 진행 줄만 남음). 진행 상태 글자(`분석 3/10` 등)는 푸터 왼쪽으로.
- 검사: `session::tests::recent_lists_newest_first_and_marks_gone_folders`(정렬, `session.json` 중복 제거, 컷 수·길이, 섬네일, 사라진 폴더 표시, 빼기는 기록만 지움).
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` 디버그 exe + 별도 WebView2 데이터 폴더 + CDP, 오너 앱은 켜 둔 채): 시작 화면에 260517 카드 1장(35컷 · 1:47) → 누르면 편집 화면, `내보내기/정리`·`⋯` 메뉴, 로컬 적용 → 알림 → 되돌리기, 집 아이콘으로 복귀, 카드 우클릭 메뉴 확인(빼기는 누르지 않음). 사라진 폴더 카드는 오너 세션에 없어 화면으로는 못 봤다(검사로만). `session.json`·`sessions/`·`taste.json`은 백업으로 되돌림(해시 같음). 구독 AI 적용 실제 호출은 안 함.
- `cargo test` 65개 통과(선택 7), `npm test` 10개 통과, `npm run build` 통과(main의 18차 업로드 진행률과 병합 뒤).

## 20차 작업 (2026-12-13): 시작 화면 정렬, 원본 유튜브 백업 제거
- **시작 화면 정렬**: `폴더 열기` 상자, 오류 줄, 최근 프로젝트 그리드가 같은 가운데 칸(최대 880px)을 쓴다. 그리드 위에 작은 제목 `최근 프로젝트`, 프로젝트가 없으면 제목도 없음. 실제 앱에서 상자와 그리드 모두 x=240, 폭 880 확인(`docs/screens/start-screen.png` 다시 찍음).
- **원본 유튜브 백업 제거**(오너: 유튜브엔 렌더 완성본만): `내보내기/정리` 메뉴는 `구글포토 올리기 · 원본 지우기`만 남음. `sync.mjs`의 `videos` 명령·cam 폴더 스캔·영상 처리완료 확인·할당량 보고를 지우고, 진행 줄은 `[보낸 바이트, 파일 크기]`만(`영상 n/m` 없음). 완성본 올리기(`final`)는 그대로.
  - `원본 지우기`는 이제 구글포토에 올라간 `export/<날짜>`의 JPG만 휴지통으로 옮긴다. 영상(cam)과 ARW는 보지도 않는다(확인 창 문구도 그렇게 바꿈). 예전에 유튜브에 올린 원본 영상도 더는 지우지 않는다. 검사 `check.mjs`(JPG만, 영상·ARW는 null), 임시 폴더에서 기록 있는 JPG만 휴지통·mp4/ARW/cam 사진은 남음 확인.
  - 알아둘 것: `UPSYNC_DRY=1`이어도 `photos`는 실제 구글포토 API를 부른다(예전부터, 401로 실패). 손대지 않음.

## 21차 작업 (2026-12-13): 구독 AI 구간 고르기·컷 길이 템포
- **기본 길이**: 사진 1.3초, 영상 2.5초(불러오기 첫 컷, 로컬 적용, `재생 위치에서 새 컷`, AI 프롬프트 모두).
- **장면 시트**: 구독 AI 교환 폴더에서 영상마다 14칸 필름스트립 대신 `scenes_N.jpg` 한 장(`exchange::scene_sheet`). 1초에 한 칸(키프레임, 최대 ±0.2초), 칸 192×108, 8열, 최대 48칸(1564px 폭). 48초보다 긴 영상은 간격을 늘림(`scene_step` = ⌈길이/48⌉초, 92초 영상 → 2초). 칸의 노란 숫자 = 그 칸의 초. `bundle.json`에 `sceneStepSec`, 자막·추천 구간은 초 단위(`startSec`/`endSec`, 0.1초 반올림). 프런트는 영상의 reference로 프록시 경로를 넘기고 시트는 백엔드가 만든다(섬네일 줄 호출 제거).
- **AI 구간 선별**: 프롬프트·`SKILL.md`에 재미 기준(사람 반응·웃음, 끝까지 말한 대사, 움직임 절정, 한 장면에서 시작해 끝나는 동작)과 길이 규칙(기본 2~3초, 대사 한 문장 이상·웃음/반응·동작 전체·풍경이 천천히 드러남만 4~8초), 클립별 `reason` 한 줄. 받은 편집안은 `exchange::import_ai`: 영상 구간이 영상 밖·음수·2~8초 밖이면 그 영상의 로컬 1위 후보로 바꾸고(`reason: "로컬 후보"`, AI 자막은 버림), 모든 영상 구간을 `speech::protect`로 보정. 사진·알 수 없는 소스는 예전처럼 거부, 수동 `불러오기`(`import`)는 그대로 엄격. 편집기 자막 아래에 이유를 작게 보여 준다(세션에 저장).
- **로컬 경로**: 후보 창 4초 → 2.5초(`analysis::WINDOW`, `VERSION` 6, 프록시는 재사용). `speech::protect`가 문장 중간에서 끝나는 구간을 문장 끝까지 늘린다(컷 전체 8초 이하일 때, `speech::MAX_LEN`; 넘으면 예전처럼 문장 앞으로).
- **토큰 기록**: 교환 폴더를 만들 때마다 `ai/exchange.log`에 `bundle.json 바이트, 이미지 수, 소스 수` 한 줄.
- 검사: `exchange::tests::scene_sheet_cells_map_to_seconds`(칸↔초 계산, 짝수 초 검정·홀수 초 흰색 영상으로 실제 시트의 칸 k가 k초인지), `ai_spans_outside_rules_fall_back_to_the_local_pick`, 사진 시트 검사에 영상 시트·로그 추가, `ai::tests` 범위 밖 → 로컬 후보, `speech::tests` 문장 끝까지 늘리기·8초 제한. `cargo test` 67개 통과(선택 8), `npm test`, `npm run build` 통과.
- 실제(`cargo test real_ai_exchange -- --ignored --nocapture`, 260517 사진 16 + 영상 19): `bundle.json` 27,717바이트, 이미지 21장(사진 시트 2 + 영상 시트 19). 시트를 열어 숫자와 장면을 확인(`docs/screens/scenes-sheet.jpg`). `AUTOVLOG_REAL_AI=claude`로 Claude sonnet 1회: 99초, 22컷(사진 3 + 영상 19), 로컬 후보로 바뀐 구간 0개. 예:
  - C2214 9.1–14.5초(5.4초) "활짝 웃는 리액션과 끝까지 이어지는 말"
  - C2215 2.0–9.5초(7.5초) "카메라에 얼굴을 들이밀고 놀란 입 모양을 짓는 리액션"
  - C2207 3.5–5.5초(2.0초) "음료를 마시다 눈을 찡긋하는 표정"
  - C2210 1.5–4.0초(2.5초) "걸어와 돌담에 걸터앉기까지 이어지는 동작"
  - C2223 3.0–8.0초(5.0초) "축제 광장이 드러나는 장면과 한 마디"
- 실제 앱 창은 띄우지 않았다(화면 변화는 이유 한 줄뿐). 오너 세션 파일은 건드리지 않음. 분석 캐시는 오너 앱 `cache/`를 그대로 써서 260517 영상의 분석 json이 VERSION 6으로 다시 쓰였다(프록시 재사용; 옛 앱이 열면 다시 5로 계산함).

## 22차 작업 (2026-12-13): 전체 미리보기에서 바로 편집, 취향 버튼 즉시 반응
- **Q/W 트림**: 전체 미리보기 중 Q = 지금 재생 위치를 그 컷의 시작으로, W = 끝으로(키 위치 `KeyQ/KeyW`라 한글 자판도 됨). 사진은 시작 0 그대로 길이만 바뀜. 0.5초(`MIN_CUT`)보다 짧아지면 무시. 편집기에는 Q/W가 없었다(새로 만듦, 편집기엔 안 넣음).
- **진행 막대 경계 끌기**: 경계 6px 안에서 커서가 `ew-resize`, 경계가 파랗게. 컷 사이 경계는 두 컷을 같이 움직인다(왼쪽 컷 끝·오른쪽 컷 시작, 전체 길이 그대로). 맨 앞·맨 끝 경계는 그 컷 하나만. 영상은 원본 0~길이 밖으로 못 나가고, 사진은 끝이 줄어든다. 끌기 한 번 = 되돌리기 한 단계. 경계가 아닌 곳은 예전처럼 이동.
- **미리보기 중 편집**: Delete·우클릭 메뉴(그리드와 미리보기 화면 위)·그리드 끌어 순서 바꾸기·Ctrl+Z가 미리보기를 나가지 않고 동작. 편집 뒤엔 보고 있던 컷의 같은 원본 초에 머문다(`preview.ts` `follow`): 지운 컷이면 그 자리로 온 컷의 시작, 트림한 컷이면 컷 안으로 당김. 미리보기 중 그리드 끌기는 재생 중인 컷을 계속 선택(다른 컷으로 안 튐).
- **취향 버튼**: 누르면 바로 켜지고 옆에 점 3개(반영 중)가 돈다. 처리는 뒤에서 한 번에 하나씩(`taste.json` 동시 쓰기 방지), 같은 구간을 연타하면 마지막 값만 보냄. 실패하면 백엔드가 마지막으로 받은 값으로 되돌리고 4초 오류.
- **삭제**: 편집기 칩 줄의 `다음 추천 구간`(새로고침 아이콘) 버튼과 Rust `replacement` 커맨드·`selector::replacement`(오너 결정, 숫자 칩이 같은 일). 테스트는 `rank` 비교로 바꿈.
- 검사: `npm test`의 `trimAt`(Q/W, 사진 길이만, 최소 길이), `dragEdge`(두 컷 같이, 원본 끝·0 제한, 사진, 맨 앞·끝), `follow`(순서 바꿈·Q·W·삭제·마지막 삭제). `cargo test` 67개(선택 8), `npm test` 13개, `npm run build` 통과.
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` + `tauri/custom-protocol` 내장 프론트 + 별도 WebView2 데이터 폴더 + CDP): 260517 33컷. 11·12번 영상 사이 경계 끌기 → 11번 0:58–1:01 → 0:58–0:59(최소 0.5초), 12번 0:03 → 0:01 시작(`docs/screens/preview-trim.png`). Q → 시작 12.64 → 13.01초, 영상 끊김 없이 이어 재생. 사진 컷에서 W → 1.3 → 1.02초. 재생 중 사진 컷 Delete → 다음 컷이 바로 재생, Ctrl+Z → 복원, 재생 중인 컷 그대로. 그리드에서 1번을 6번 뒤로 끌기 → 재생 컷·시간 그대로, Ctrl+Z 복원. 좋아요 → 60ms 뒤 버튼 켜짐·점 표시(`docs/screens/taste-pending.png`), 처리 3.9초 뒤 점 사라짐. 싫어요·좋아요·싫어요 연타 → 싫어요로 끝. `session.json`·`sessions/`·`taste.json` 백업으로 되돌림(해시 같음).
- 알아둘 것: 순서를 바꾸거나 지우면 영상 두 슬롯의 배정이 바뀌어 다음 영상 컷이 잠깐 다시 로드될 수 있다.

## 23차 작업 (2026-12-13): 스페이스바 재생/일시정지, 사진 줌 1/3 속도
- **스페이스바**: 편집기의 영상(`video.stage`)이나 전체 미리보기의 재생 버튼을 토글. Delete 처리와 같은 조건(입력칸·박자 탭·BGM 시작·취향 패널·시작 화면이면 무시, Ctrl/Alt 조합 무시)을 같이 쓴다. 키 반복은 무시, keydown 기본 동작 막음, 포커스된 버튼은 Space keyup에서도 막아 눌리지 않게 함. 사진 컷만 있는 편집기 화면은 재생기가 없어 아무 일도 안 함.
- **사진 줌**: 켄번스 폭 0.05 → 0.05/3(같은 컷 길이에 1/3 속도). 렌더 `render::PHOTO_ZOOM`과 미리보기(`main.tsx`의 `0.05 / 3`)를 함께 바꿈(언어가 달라 상수 공유는 못 함, 주석으로 연결).
- 검사: `cargo test` 67개(선택 8, `portrait_photo_fills_frame_and_zooms_smoothly`가 작은 줌에서도 통과), `npm test` 13개, `npm run build` 통과.
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` + `tauri/custom-protocol` + 별도 WebView2 데이터 폴더 + CDP 실제 키 입력, 오너 앱은 켜 둔 채): 260517 영상 컷에서 Space → 재생, 다시 → 정지, 반복 키 → 변화 없음, `전체 미리보기` 버튼에 포커스 둔 채 Space → 영상만 토글되고 버튼은 안 눌림. 전체 미리보기에서 Space → 일시정지/재생 번갈아. 이 세션엔 글자 입력칸이 화면에 없어 입력칸 무시는 화면으로 못 봄(Delete와 같은 조건). 사진 줌은 화면으로 안 봄(렌더 테스트만). `session.json`·`sessions/`·`taste.json` 백업으로 되돌림(해시 같음).

## 24차 작업 (2026-12-13): 전체 미리보기 타임라인을 편집기처럼, AI·길이 선택 기억
- **컷 칸 그림**: 진행 막대(높이 60px, 편집기 track과 같게)의 각 컷 칸에 위 40px 섬네일 줄, 아래 20px 음향 파형. 컷 편집기가 쓰는 영상별 `strip`(섬네일 14칸 + 파형) 이미지를 그대로 쓰고, 칸마다 `background-size/position`으로 그 컷의 start~end만 보이게 한다(`preview.ts` `artSlice`). 칸 하나 = 요소 하나(배경 2겹), 이미지는 영상마다 한 번 순서대로 요청(캐시됨). 사진 컷은 사진을 가로로 반복, 파형 칸은 비움. 새 Rust 없음.
  - 한계: 섬네일은 영상 전체에 14칸뿐이라 짧은 컷·크게 확대하면 한 장면이 늘어나 보인다. 더 촘촘히 보려면 `analysis::THUMBS`를 늘리거나 확대 배율에 맞춰 다시 만들 것.
- **확대/축소**: Ctrl+휠(마우스 위치 고정, `zoomAt`), 막대 오른쪽 `−`/`+`(재생 위치 고정, ×2). 최대 1초당 80px(`PX_PER_SEC`). 확대 중엔 가로 스크롤(그냥 휠도 가로로), 재생 위치가 화면 밖으로 나가면 20% 지점으로 따라감(`keepInView`). 클릭 이동·경계 끌기·Q/W·기존 편집은 확대된 안쪽 막대의 화면 좌표로 계산하므로 그대로 동작.
- **AI·길이 선택 기억**: 상단 ②의 AI(엔진)·모델·목표 길이를 `localStorage`(`aiPick`, 앱 전체)에 저장해 다시 켜도 유지. 저장된 엔진·모델이 이 PC에서 더 없거나 길이가 목록에 없으면 기본값(로컬 AI·기본 모델·길이 자동).
- 검사: `npm test`의 `zoomed bar`(칸 자르기 %, 확대 전후 포인터 아래 지점 유지, 1배로 돌아가면 스크롤 0, 최대 배율, 재생 위치 따라가기).
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` + `tauri/custom-protocol` + 별도 WebView2 데이터 폴더 + CDP): 260517 32컷, 32칸 모두 그림(`docs/screens/preview-timeline.png`). Ctrl+휠 6번 → 8.6배, 포인터 아래 지점 0.400 → 0.402(`preview-timeline-zoom.png`). 확대 중 클릭 → 재생 위치 41.07%(계산 41.07%), Q → 17번 0:00→0:01 시작·같은 장면, 경계 60px 끌기 → 17번 시작 0:01→0:02·전체 길이 그대로, `−`/`+`는 재생 위치를 화면 같은 자리에 두고 최대 배율에서 멈춤, 재생하면 스크롤이 따라감. AI 선택: claude·sonnet·1분 → 다시 켜도 유지, 없는 모델·길이 45 → 기본 모델·길이 자동, 없는 엔진 → 로컬 AI. 시험 뒤 `aiPick`은 기본값으로, `session.json`·`sessions/`·`taste.json`은 백업으로 되돌림(해시 같음).
- `cargo test` 67개(선택 8), `npm test` 14개, `npm run build` 통과.

## 25차 작업 (2026-12-13): 전체 미리보기 타임라인 보완
- **섬네일 비율**: 컷 칸에 섬네일을 늘려 붙이던 것을, 프레임 원래 비율(높이 40px)로 칸 시작부터 이어 붙이고 넘치는 마지막 장은 잘라내게 바꿈. 각 장은 그 위치(칸 시작 + x/배율)의 프레임(`preview.ts` `tiles`). 비율은 섬네일 이미지 크기에서 읽음. 사진 컷은 전처럼 사진 원비율로 가로 반복. 파형은 전처럼 컷 구간만 늘려 표시.
- **확대 해상도**: 14장 strip으로는 프레임이 반복될 만큼(한 프레임 간격 > 섬네일 폭 1.5배) 확대하면, 그 영상만 Rust `frames`(초당 약 2장, 높이 60px, 최대 400장, 프록시 옆 `*.frames{n}.jpg` 캐시)를 한 번 만들어 바꿔 씀. 이유: 키프레임만 읽어 기존 strip과 비용이 같고 영상당 한 번뿐이라, 구간별 지연 생성보다 단순하면서 최대 확대(1초 80px)에서도 장면이 다 다름. 한계: 3분 넘는 영상은 400장으로 성겨짐.
- **재생 위치·지금 컷**: 재생선은 편집기 track과 같은 빨간 2px + 흰 테두리 + 위 손잡이, 지금 컷은 파란 2px 상자. 재생된 부분 파란 칠(`fill`)은 섬네일을 가려서 뺌.
- **컷 경계**: 칸마다 양옆 1px 안으로 잘라(`clip-path`, 둥근 모서리 3px) 컷 사이 2px 틈. 파형 줄은 회색 바탕이라 틈이 보임. 경계 끌기 강조선은 끌 수 있는 경계에 마우스가 있을 때만 그림.
- 검사: `npm test`의 `tiles`(마지막 장 잘림, 칸보다 좁을 때 한 장, 마지막 프레임 넘지 않음), `cargo test`의 `strip_makes_thumbnails_and_waveform_once`에 `frames`(14장 106x60, 30초면 60장).
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` + `tauri/custom-protocol` + 별도 WebView2 데이터 폴더 + CDP, 오너 앱은 켜 둔 채): 260517 32컷. 기본 화면에 원비율 섬네일·틈·빨간 재생선·파란 지금 컷(`docs/screens/preview-timeline.png`). Ctrl+휠 6번 → 8.6배, 12초 안에 보이는 영상들의 `frames`(53·94·185장)로 바뀌어 장면마다 다른 프레임(`preview-timeline-zoom.png`). 확대 중 클릭 → 재생선이 클릭 지점(189px, 계산 190px). Q/W·경계 끌기 코드는 그대로(이번엔 화면으로 다시 안 봄). `session.json`·`sessions/`·`taste.json` 백업으로 되돌림(해시 같음).
- `cargo test` 67개(선택 8), `npm test` 14개, `npm run build` 통과.

## 26차 작업 (2026-12-13): 렌더 기록 보관, 언제든 유튜브 업로드
- **렌더 기록**(`renders.rs`, 앱 데이터 `renders.json` 하나에 날짜 폴더별): 파일 경로·시각·길이·유튜브 링크. 렌더가 성공하면 Rust `render`가 기록(화면이 `folder`를 넘김), 완성본 업로드가 성공하면 Rust `sync`가 링크를 기록(이미 올린 파일도 링크 기록). 읽을 때마다 디스크에 없는 파일은 정리하고, 유튜브에 올린 것은 링크만 남김.
- **화면**: ③ `내보내기/정리` 메뉴 맨 위 `렌더 기록` — 줄마다 시각·길이, 재생·폴더 열기·유튜브 올리기(기존 final 업로드·진행 막대·중복 방지 그대로, 올렸으면 빨간 유튜브 아이콘 = 링크 열기)·지우기(확인 한 번, 파일+기록. 링크만 남은 줄은 기록만). 렌더 직후 아래 막대는 그대로. 시작 화면 카드 오른쪽 위에 렌더 있음(재생 아이콘)/유튜브에 올림(유튜브 아이콘) 표시.
- **자동 정리**: 새 렌더가 성공하면 같은 폴더의 이전 렌더 파일을 지움(올린 것은 링크 줄로 남음). 지우지 못한 파일(플레이어가 잡고 있음)은 목록에 남고 다음 렌더 때 다시 시도. 업로드 중엔 렌더 버튼이 막혀 있어 겹치지 않음. 한계: 외부 플레이어가 파일을 잠그지 않으면 재생 중이어도 지워질 수 있음.
- **기존 파일**: `out/`에 이미 있던 렌더는 어느 폴더 것인지 알 수 없어 기록에 넣지 않고 그대로 둠(자동 정리는 기록에 있는 파일만 지움).
- 검사: `cargo test`의 `a_new_render_keeps_only_the_last_file_and_uploaded_links`(이전 파일 삭제, 올린 것은 링크만, 다른 폴더 그대로, 폴더 표기 차이, 밖에서 지운 파일 정리, 지우기). `cargo test` 68개(선택 8), `npm test`, `npm run build` 통과.
- 실제 앱(창 한 번, 별도 `CARGO_TARGET_DIR` + `tauri/custom-protocol` + 별도 WebView2 + CDP, 오너 앱은 켜 둔 채, 가짜 유튜브 서버 + `UPSYNC_DRY`·임시 `UPSYNC_HOME`): 시험 기록 2개(파일 있는 것, 링크만 남은 것) → 시작 카드에 유튜브 표시, 메뉴에 두 줄. 기록에서 올리기 → 링크 `fakes1` 기록·아이콘 바뀜(`docs/screens/render-history.png`). 사진 1컷 렌더 → 이전 시험 파일 지워지고 링크 줄로 남음, 새 파일만 남음. `render_remove` → 파일·기록 삭제. 오너 `out/`의 기존 mp4 11개는 그대로(목록 비교). `session.json`·`sessions/`·`taste.json` 백업으로 되돌림(해시 같음), 시험 `renders.json`은 지움.

## 27차 작업 (2026-12-13): 기능 전 렌더도 렌더 기록에
- 오너 `renders.json`이 `[]`라 기능 전에 만든 `out/` mp4 11개(오늘 20:52 렌더 포함)가 메뉴에 안 보이던 것.
- **들여오기**(`renders.rs` `take_in`): 기록을 읽을 때 `out/`의 모르는 mp4를 한 번 ffprobe해 길이·파일 시각으로 기록에 넣음(`keep: true`). 저장된 편집 중 길이가 ±0.25초로 **하나만** 맞으면 그 폴더 기록으로(오늘 205203 = 67.67초 ↔ 260517 컷 합 67.65초), 아니면 `folder: ""` = **이전 렌더**. ffprobe가 못 읽는 파일(쓰는 중)은 다음에 다시. 한계: 렌더 뒤 편집을 바꾼 폴더는 길이가 달라 이전 렌더로 남음(정확히 하려면 mp4 메타데이터에 폴더를 적기).
- `keep` 파일은 새 렌더의 자동 정리 대상 아님(오너가 지울 때만). 렌더 확인 중 목록이 먼저 들여온 새 파일은 `add`가 중복 없이 바꿔 씀.
- 이전 렌더를 유튜브에 올리면 `sync`가 받은 `folder`(지금 열린 폴더) 기록으로 옮김.
- **화면**: ③ 메뉴 `렌더 기록`은 비어 있어도 보이고 `아직 렌더 없음`. 그 아래 `이전 렌더` 묶음(같은 줄 모양: 시각·길이, 재생·폴더·올리기·지우기). 목록은 화면 절반 높이에서 스크롤.
- 검사: `cargo test`의 `unrecorded_out_files_are_taken_in_and_never_cleaned_up`(길이 맞는 폴더로/이전 렌더로, 못 읽는 파일 대기, 새 렌더가 안 지움, 올리면 열린 폴더로). `cargo test` 69개(선택 8), `npm test` 14개, `npm run build` 통과.
- 실제 앱(별도 `CARGO_TARGET_DIR`·WebView2 + CDP, 오너 앱 켠 채, `UPSYNC_DRY`·임시 `UPSYNC_HOME`; CDP 스크립트 실수로 창을 세 번 띄움): 260517 열고 메뉴 → 렌더 기록에 205203, 이전 렌더에 10개 + 시험 복사본. 복사본 올리기 → 링크 `dry…`로 렌더 기록에 옮겨짐(`docs/screens/render-history.png`). 앱에서 지우기는 이번엔 확인 못 함(스크립트가 메뉴를 먼저 닫음, `remove`는 단위 검사). 복사본은 직접 지움, 오너 `out/` 목록 그대로, `session.json`·`sessions/`·`taste.json`·`renders.json` 백업으로 되돌림(해시 같음). 오너 앱이 다음에 기록을 읽을 때 들여오기가 일어남.

## 28차 작업 (2026-12-13): 유튜브 4K, 사진 줌 떨림
- **원인(4K)**: 렌더가 항상 1920x1080·crf 20(`render.rs` `VF`)이었다. 업로드 스크립트는 렌더 파일을 그대로 올림. 실제로 올라간 `wtfa9RY-gL0`(YouTube Data API `fileDetails`)이 1920x1080·2.6 Mbps였고, 260725 소스 영상은 3840x2160. 유튜브가 4K를 늦게 처리하는 문제가 아님.
- **고침**: `render::out_size` — 컷 소스 중 하나라도 짧은 변 ≥ 2160(사진 포함, 세로 4K 포함)이면 3840x2160, 아니면 1920x1080. 영상·사진·vidstab 모두 이 크기로. 조각 crf 20 → 18(4K 영상 컷 약 33 Mbps; 유튜브 권장 4K30 35–45 Mbps 근처, 사진 컷은 정지라 낮음). Gyroflow 중간 파일도 1920 → 최대 3840, 25 → 80 Mbps. 한계: 1080p 영상 + 24MP 사진 날짜도 4K로 나와 영상은 업스케일됨(유튜브 4K 화질 쪽이 비트레이트가 높아 손해는 아님), 4K 렌더는 느려짐(실측 7.6초 출력에 14초).
- **원인(줌 떨림)**: `zoompan`은 자르는 위치·크기를 정수 픽셀로 반올림해 프레임 간 움직임이 작은 걸음·큰 걸음을 오간다(4K로 키운 뒤 해도 남음). **고침**: 합성한 사진을 `loop`로 반복하고 `perspective`(eval=frame, cubic)로 매 프레임 부동소수 위치에서 확대.
- 검사: `portrait_photo_fills_frame_and_zooms_smoothly`를 프레임 차이 변동계수 < 0.25로 강화(옛 코드 0.40으로 실패 확인, 새 코드 0.14), 줌 여부는 첫·끝 프레임 차이로(2.35). `output_is_4k_only_for_4k_sources`(4K 가로·세로 → 3840x2160, 2560x1440 → 1080p). `cargo test` 70개(선택 8) 통과(병렬 실행 때 `ai::tests::fake_cli_edit…`가 한 번 실패, 단독·2스레드면 통과 → 시간 의존 불안정, 이번 변경과 무관).
- 실제 미디어(CLI, 앱 창 안 띄움): 260725 사진 DSC03086 1.3초 + C2303.MP4 20–25초 + 사진 → 3840x2160 30fps, 디코드 통과, 영상 컷 ~33.5 Mbps. 사진 컷 프레임 차이(YDIF) 줌인 1.06–1.16·줌아웃 1.06–1.16(변동계수 0.03); 같은 사진을 옛 방식(1080p zoompan)으로 하면 0.78–3.13(0.23), 새 방식 1080p는 0.84–0.90(0.016).
- 알아둘 것: 사진 조각은 `pc`(전체 범위) 태그, 영상 조각은 `tv`라 이어붙인 파일 안에서 색 태그가 바뀐다(예전부터 있던 것, 이번엔 안 건드림). 실제 유튜브 업로드는 안 함.

## 29차 작업 (2026-12-13): 항상 4K 출력
- 오너 결정: 유튜브는 4K 업로드에 더 높은 비트레이트를 주므로 1080p 시청 때도 덜 깨진다 → 소스 해상도와 상관없이 렌더는 항상 3840x2160. `render::out_size`(소스 분기)를 지우고 `render::OUT` 상수로. 영상(`vf`)·사진 전경 스케일에 `flags=lanczos`. 사진 줌(perspective 서브픽셀)·vidstab도 같은 4K 크기. 세로·쇼츠 출력 모드는 없음(출력은 늘 16:9, 세로 소스는 흐린 배경/검은 여백 그대로). Gyroflow 중간 파일은 그대로(소스 크기, 최대 3840) → 뒤의 `vf`가 4K로 키움.
- 검사: `output_is_always_4k`(1920x1080·600x900 사진 → 3840x2160). 사진·자막 검사의 자르는 좌표를 4K 기준으로. 4K x264 인코딩을 병렬로 여럿 돌리면 메모리가 모자라 상관없는 검사(ffmpeg "Could not open encoder")까지 실패해서, 검사 빌드에서만 `render()`를 한 번에 하나씩 돌린다(`#[cfg(test)]` 잠금). `cargo test` 70개(선택 8) 통과(`ai::tests::fake_cli_edit…`가 병렬에서 한 번 실패, 단독 통과 → 28차와 같은 기존 불안정).
- 실제 렌더(1080p 합성 샘플 10초, 앱 창 안 띄움): 4초 컷 2개 → 3840x2160, 8.0초, 디코드 통과, 20.6 Mbps. 렌더 시간: 같은 4초 컷 조각 1080p 0.7초 → 4K 2.5초(약 3.5배). 1080p 소스 날짜의 렌더가 그만큼 느려진다.

## 2026-12-19 여러 날짜 일괄 편집과 순차 4K 렌더
- 시작 화면에서 여러 폴더를 고르거나 최근 프로젝트를 추가한다. 같은 Windows 경로는 한 번만 처리한다. 새 폴더는 로컬 분석이 기본이고, 구독 AI를 직접 고르면 새 편집에만 쓴다.
- 기존 세션은 컷·자막·BGM·보정 설정을 읽어 그대로 렌더한다. 원본 누락, 손상, 저장 경로 충돌은 해당 폴더만 실패한다. 새 편집은 렌더 전에 폴더별로 생성하고 마지막 세션과 이전 렌더 파일을 유지한다. 앱의 공용 렌더 작업 경로는 파일 잠금으로 보호한다.
- 전체 취소는 AI·렌더에 취소를 보내며 로컬 분석은 진행 중인 명령이 끝나면 멈춘다. 실패만 재시도하거나 취소한 항목을 다시 시작할 수 있다. 대기 목록은 화면을 닫으면 사라지고 저장된 편집과 렌더 이력은 남는다. 기존 사진 줌을 유지했다.
- 검사에서 임시 세션·렌더 이력 보호 2건, npm test 17건, npm run build 통과. Chromium에서 모의 AI와 모의 렌더로 3개 중 두 번째 실패 화면을 캡처하고 재시도 후 3개 완료를 확인했다. 실제 업로드와 구독 AI 호출은 하지 않았다.

## 2026-12-19 편집안 비교와 장면 선별
- 편집기 ‘비교’에서 감성·하이라이트·기록형의 영상 구간, 사진 길이와 총 길이를 미리 본다. 선택과 사진 복원은 각각 한 번에 되돌린다. 구독 AI 적용은 기존 버튼에 유지했다. [임시 사진으로 확인한 화면](screens/choices.png)
- 같은 편집 세션에서 직접 다듬은 영상 구간과 삭제한 구간은 렌더 디코드 통과 후 기존 취향에 반영한다. 되돌린 변경과 자동 편집은 학습하지 않으며, 같은 구간의 기존 응답이 우선한다. 모델 평가·승인은 그대로다. 렌더 전 창을 닫으면 미반영 취향 신호는 사라진다.
- 영상은 시간대별 후보와 상위 점수 후보를 합쳐 최대 16개를 고른다. 긴 영상의 장면 시트에는 균등 표본 32개와 후보 중간 시각을 합쳐 최대 48칸, 대사는 최대 64개를 넣는다. AI 실행 전 JSON 3바이트당 1토큰과 이미지당 1,024토큰으로 추정해 128,000토큰 또는 이미지 64장을 넘으면 중단한다. 실제 모델별 토큰 수와 차이가 있다.
- export가 없으면 촬영 간격 10초 이내의 연속 사진을 dHash로 비교하고 선명도·노출·가능한 경우 미적 점수로 선별한다. 제외 목록은 새로 분석한 세션과 일괄 작업에 저장한다. 기존 사진 줌은 유지했다.
- 전체 Rust 검사 72개 통과, 8개 선택 검사 생략. 통합 후 렌더를 뺀 Rust 검사 62개 중 모의 CLI 취소·시간 제한 검사 2개가 병렬 부하에서 시간 기준을 넘었다. 같은 실행 파일로 AI 검사 5개를 단독 순차 실행해 모두 통과했다. 썸네일까지 합친 뒤 렌더를 제외한 Rust 검사 63개를 순차 실행해 모두 통과했다. 통합 후 npm test 19개와 npm run build 통과. Edge 모의 세션으로 편집안 선택·사진 복원·되돌리기, 모의 렌더로 구간 변경과 삭제 응답을 확인했다. 실제 업로드와 유료 AI 호출은 없었다.

## 2026-12-19 · 4K NVENC와 렌더 기록 썸네일

- RTX 4060 Laptop GPU에서 실제 H.264 NVENC(p4, CQ 23, b:v 0) 인코딩 확인. 컷 인코딩 실패 시 서로 다른 H.264 설정이 섞이지 않게 첫 컷부터 기존 x264 veryfast CRF 18로 한 번 재시도한다. 취소 시 재시도하지 않는다. 3840×2160, Lanczos, 사진 서브픽셀 줌은 유지했다. 인물 추적은 추가하지 않았다.
- 임시 testsrc2 1080p를 Lanczos로 4K 30fps로 확대한 원시 60프레임을 5회 반복해 10초 분량의 인코딩만 측정했다. CPU 10.14·8.58초, NVENC 7.29·7.97초로 평균 약 18% 단축됐다. 같은 첫 2초 MP4는 CPU 5.03 MB / SSIM 0.997803, NVENC 8.28 MB / 0.998867였다. 다른 렌더가 동시에 돌 때 단발 2초 측정은 CPU 3.96초, NVENC 11.69초까지 뒤집혔다. 필터·검사·JPG 생성까지 포함한 전체 렌더 속도와 실사 용량은 달라질 수 있다.
- 디코드 검사 통과 후 완성 영상에서 최대 여섯 컷의 중앙 프레임을 뽑아 명암이 뭉개지지 않고 윤곽이 뚜렷한 장면을 고른다. MP4 옆에 같은 이름의 1280×720 JPG를 저장하고 렌더 기록에 표시한다. 기존 JPG를 덮어쓰거나 지우지 않는다. 썸네일 실패 시 영상은 유지된다. 자동 업로드 없음.
- 렌더·썸네일 Rust 검사 12건 통과. CUDA_VISIBLE_DEVICES=-1에서 GPU 장치 오류와 가로·세로 CPU 4K 렌더 성공 확인. npm test 17건 및 npm run build 통과. Edge에서 임시 Tauri 응답과 실제 합성 렌더 JPG로 기록 메뉴 캡처 확인.

## 2026-12-19 편집 화면 개편
- **한 화면**: `전체 미리보기` 모드를 없앴다. 위는 컷 목록·플레이어·지금 컷 조절, 아래는 전체 너비 타임라인(`Workspace.tsx`, `Inspector.tsx`). 재생 중인 컷이 곧 선택된 컷이다. 재생하면서 삭제·이동·길이 조절·되돌리기를 해도 보던 원본 장면에 머문다(`follow`). 우클릭이나 목록 끌기는 재생 위치를 옮기지 않는다.
- 원본 막대를 누르거나 추천 칩에 마우스를 올리면 플레이어 위에 원본이 잠깐 나온다(`원본 ×`·Esc로 닫음). 반복 버튼은 지금 컷만 돌린다. 길이 손잡이를 끄는 동안에는 다음 컷으로 넘어가지 않는다. 프로젝트를 열면 멈춘 채 시작한다.
- **다중 선택**(`multi.ts`): 목록과 타임라인에서 Ctrl·Shift 클릭. 타임라인 위에 앞·뒤·길이(직접 입력, ±0.5초)·삭제가 나온다. 선택한 카드를 끌면 함께 옮겨진다. 길이는 원본 끝과 0.5초 안에서 가능한 만큼만 바뀐다. 일괄 수정 한 번은 되돌리기 한 번. Esc로 해제.
- **빠른 버튼**(`CutActions.tsx`): 목록과 타임라인의 컷에 마우스를 올리면 복제·삭제. 버튼 추가는 `main.tsx`의 `quick`에 한 줄. 타임라인에서는 컷 폭이 84px보다 좁으면 나오지 않는다(확대하면 나옴).
- **크기 조절**(`Splitter.tsx`): 목록 너비·미리보기 높이·타임라인 높이를 끌기·화살표 키로 조절, 두 번 누르면 기본값. `localStorage.panelSizes`에 저장하고 CSS가 창 크기에 맞게 제한한다.
- **다크 모드**(`theme.tsx`, `theme.css`): 시작 화면과 편집 화면의 해·달 버튼. 고르기 전에는 Windows 설정을 따르고, 고르면 저장한다. 어두운 바탕은 모두 무채색, 글자 대비 4.5:1 이상을 검사한다. 창 제목줄은 Windows 설정을 따른다.
- session.json 형식과 Rust 코드는 바꾸지 않았다.
- 검사: `npm test` 21개, `npm run build` 통과. `npm run test:ui [캡처 폴더]`는 숨은 Edge와 임시 합성 영상·모의 Tauri 응답으로 위 동작을 실제 마우스·키 입력으로 확인한다(ffmpeg·Edge 필요, 약 50초). 실제 앱 창과 실제 사용자 영상, 소리, 실제 렌더는 확인하지 않았다.
- 화면: `docs/screens/edit-dark.png`, `edit-light.png`, `edit-multi-select.png`, `edit-source-peek.png`, `edit-quick-buttons.png`, `edit-small-window.png`, `home-dark.png`, `batch-dark.png`, `menu-dark.png`, `choices-dark.png`.

## 2026-12-19 AI 편집 사용성
- **컷 고정**: 컷의 빠른 버튼(핀)이나 우클릭 메뉴. 컷에 `pinned`를 저장한다(예전 세션은 고정 없음). AI·로컬 편집안 적용, 편집안 비교, 편집안 불러오기, 박자 맞추기가 모두 고정 컷의 구간·길이·상대 순서를 그대로 둔다. 보장은 적용 코드(`assist.ts` `keepPinned`, `beat::snap`의 `fixed`)가 하고, AI에게도 `bundle.json`의 `pinned`로 알린다. 사람이 직접 고치는 것은 막지 않는다.
- **구간만 다시 편집**: 다중 선택 막대의 별 아이콘이나 우클릭 메뉴. 이어진 컷만 되고, 패널에서 시작·끝 컷을 바꿀 수 있다. 그 구간의 컷과 요청문만 구독 AI에 보내고 `replaceRun`이 구간만 바꾼다(밖의 컷은 같은 객체). 실패·취소·도중에 구간이 바뀌면 적용하지 않는다. 되돌리기 한 번.
- **원본 보관함**: 헤더 상자 아이콘. 폴더에 있지만 타임라인에 없는 영상·사진을 컷 목록이나 타임라인으로 끌거나 눌러서 추가한다. 세션의 `excluded` 목록을 같이 쓰므로 비교 창의 사진 복원과 데이터·추가 코드가 같다. 편집에서 빠진 원본은 분석 결과와 함께 여기 남는다. 분석한 적 없는 영상은 추가할 때 분석한다.
- **이전 편집**: 헤더 시계 아이콘. AI·로컬 편집안, 구간 편집, 편집안 선택·불러오기, 되돌아가기 직전의 컷 목록을 앱 데이터 `versions/<폴더>.json`에 폴더마다 최근 30개 저장(`versions.rs`). 컷 목록만 저장하고 BGM·자막·손떨림 설정은 넣지 않는다.
- **저장 표시**: 하단에 저장 중·저장됨·저장 실패(다시 시도). `save_session`의 실제 결과다. 다른 폴더를 열거나 처음 화면으로 갈 때 남은 저장을 먼저 끝내고, 실패하면 옮겨 가지 않는다.
- **렌더 전 점검**(`precheck.rs`, `assist.ts` `inspect`): 원본·BGM 파일 누락은 렌더를 막고, 무음과 자막 잘림은 알린 뒤 `그대로 렌더`할 수 있다. 항목을 누르면 그 컷으로 간다. 문제가 없으면 바로 렌더한다. 일괄 편집에는 넣지 않았다.
  - 무음: BGM이 없을 때 영상 컷에서 −50dB 아래가 1초 이상(1초 남짓한 짧은 컷은 길이의 90%). 사진은 원래 무음이라 알리지 않는다.
  - 자막 화면 밖: 4K로 구워 잰 값(한 줄 한글 46자, 20줄)으로 계산한다. 한글은 자동으로 줄이 바뀌므로 긴 링크 같은 글이나 20줄이 넘는 글만 걸린다. 자막 스타일을 바꾸면 다시 재야 한다.
  - 자막 끊김: 인식한 대사가 컷 경계에서 0.2초 넘게 잘릴 때. 이어 붙은 같은 영상 컷과 AI가 고친 자막은 제외.
- 세션을 다시 열 때 원본이 없는 컷을 빼던 동작은 아래 '사라진 원본 알림'에서 없앴다.
- 검사: `npm test`(`assist.test.mjs` 8개 추가), `cargo test` 77개 통과(선택 8개 제외, 순차 실행), `npm run build` 통과. `npm run test:ui`는 CPU 사용률 100%에서 8번 중 5번만 통과했다. 실패는 마우스 입력 응답 15초 초과 2번, 재생 위치 오차 1번, 이유는 확정하지 못했다. 이 작업을 넣기 전 main도 같은 조건에서 4번 중 2번 실패했다. 따로 만든 임시 스크립트로 숨은 Edge와 모의 Tauri 응답으로 고정 유지, 구간 편집 성공·취소, 보관함 끌기, 버전 복귀와 되돌리기, 저장 실패·재시도, 누락 차단, 예전 세션 열기를 확인했다. 실제 구독 AI 호출, 실제 앱 창, 실제 사용자 영상은 확인하지 않았다.
- 화면: `docs/screens/ai-pin-range.png`, `source-bin.png`, `edit-versions.png`, `render-check.png`, `save-failed.png`.

## 2026-12-19 사라진 원본 알림, 화면 검사 안정화
- **원본이 없는 컷을 빼지 않음**: `session::load`가 파일이 없는 컷과 `excluded` 항목을 버리던 것을 없앴다(그대로 자동 저장되면 편집이 사라졌다). 순서·구간·자막·고정이 그대로 남고 파일이 돌아오면 다시 쓴다.
- **알림**: 프로젝트를 열 때 없는 원본이 있으면 점검 패널이 `원본 없음`으로 뜬다. 누르면 그 컷으로 간다. 컷 카드에 `원본 없음`, 타임라인에 빨간 밑줄. 없는 동안 3초마다 다시 확인해 파일이 돌아오면 표시가 저절로 없어진다. 렌더는 기존 점검이 막고, 그 컷을 지우면 렌더된다.
- 영상은 원본이 없어도 프록시로 재생·썸네일이 나온다. 프록시까지 없으면 재생이 그 컷에서 멈추던 것을 시간만큼 지나가게 고쳤다. 원본 보관함과 사진 복원에서는 없는 파일을 숨기기만 하고 세션에는 남긴다. AI 편집은 없는 사진의 그림만 빼고 보낸다(기존 동작). 일괄 편집은 전처럼 그 폴더만 실패한다.
- 원본 폴더째 없으면 전처럼 시작 화면 카드가 흐리고 열리지 않는다. 저장된 편집은 그대로다.
- **앱 버그 수정**: 마지막 영상 컷 뒤에 사진이 이어지면 숨은 플레이어가 컷 끝을 지나 계속 재생했다(소리도 남). 이제 멈춘다.
- **`npm run test:ui`가 가끔 실패하던 원인**: 빈 임시 프로필인데도 Edge가 Windows 계정으로 자동 로그인하고 그 계정의 확장 프로그램을 설치했다. 12~14초 뒤 확장의 환영 탭이 앞에 열리면 검사 페이지가 숨겨져 프레임·입력 응답·재생이 멈추고 프로세스 우선순위도 떨어졌다. CPU가 바쁘면 검사가 그 시점을 넘겨 더 자주 걸렸다. 빈 페이지만 40초 띄웠을 때 12번 중 8번 숨겨졌고, `--guest`로는 6번 중 0번이었다. 계정·동기화·확장이 없는 `--guest`로 바꿨다.
  - 느린 PC에서 틀리던 검사 방식도 고쳤다: 편집 전후 위치는 명령 왕복 시간 대신 편집 바로 앞뒤 프레임으로 비교하고(허용 오차 1초 → 프레임 간격 + 0.1초), 재생은 정해진 시간 대신 실제로 진행됐는지 보고, 재생 중 편집은 `이 컷만 반복`을 켜고 본다. Vite 변환은 페이지를 열기 전에 끝낸다.
  - 부하(16스레드, CPU 100%)에서 고치기 전 코드는 6번 중 0번 통과했다. `--guest`까지 고친 뒤 첫 연속 실행은 3번 통과하고 4번째에 실패했다(재생이 다음 컷으로 넘어간 뒤 끌어 옮김 → 반복 재생으로 고침). 마지막 코드는 연속 8번 중 8번 통과(한 번에 142~343초).
- 검사: `cargo test` 77개 통과(선택 8개 제외, 순차 실행), `npm test` 29개, `npm run build` 통과. 누락 세션 열기 → 자동 저장 → 다시 열기는 Rust(`roundtrip_keeps_missing_sources_and_rejects_garbage`)와 `test:ui` 양쪽에 있다. 실제 앱 창, 실제 외장 드라이브, 실제 사용자 영상은 확인하지 않았다.
- 화면: `docs/screens/missing-dark.png`, `missing-light.png`, `missing-all.png`.

## 2026-12-19 사진 자동 고르기 · RapidRAW 보내기·돌아오기
- **들어가기**: 시작 화면 `사진 고르기`(또는 최근 프로젝트 우클릭 → 사진 고르기)로 폴더를 고른다. 큰 사진 + 오른쪽 정보 + 아래 썸네일 줄(`CullScreen.tsx`, `cull.ts`, `cull.css`). 분석은 `cull.rs`, RapidRAW 연동은 `rapidraw.rs`.
- **자동 점수 1~5**(`cull::auto`): 쓰레기는 1점 — 흔들림·초점(라플라시안 분산 12 미만, 또는 그날 중앙값의 12% 미만이면서 60 미만), 너무 어둡거나 밝음, 실수로 찍힘(대비가 거의 없고 흐리거나 어두움). 나머지는 CLIP 미적 점수(5.3 이상 5점 · 4.9 이상 4점 · 4.4 이상 3점 · 그 아래 2점, 260725 실사 72장으로 맞춤: 5점 3장), CLIP이 없으면 선명도로 3~4점. 노출이 조금 날아가면 한 점 뺀다. 눈 감은 얼굴은 얼굴 모델이 없어 못 잡는다.
- **비슷한 사진 묶기**(`cull::groups`): 앞 사진과 60초 안이고 묶음 첫 사진과 dHash 거리 12 이하 또는 CLIP 코사인 0.90 이상. 오너가 한 장면을 10~60초 간격으로 다시 찍어서(260725: 같은 장면 0.90~0.98, 다음 장면 0.45~0.89) 기존 10초 창을 넓혔다. 묶음마다 추천 한 장(왕관)과 이유(`가장 선명`, `구도·색 점수 최고`, `취향에 가장 가까움`)를 보여 주고, 자동 5점은 묶음당 한 장만(나머지는 4점, 이유 `더 나은 비슷한 사진 있음`).
- **사람 별점이 항상 이긴다**: 사람 별점은 사이드카에만 있고 자동 점수는 앱 캐시에만 있어 섞이지 않는다. 화면에서 사람 별은 채운 노란 별, 자동은 테두리 별 + `자동` 표시(썸네일 배지도 노란색/회색). `0`은 사람 별점을 지워 자동 점수로 돌려 준다.
- **고르기 화면 키**: `1`~`5` 별점, `0` 지움, `X` 뺌(다시 누르면 해제), `←→` 넘기기, `↑↓` 이전·다음 묶음, `C` 묶음 나란히 비교, `E` 지금 사진을 RapidRAW로. 별점을 주면 다음 사진으로 넘어간다(비교 중엔 묶음 안에서). 점수순(별점 → 추천 → 시각)/시간순(묶음 사이 띄움). 별점을 매기는 동안 순서는 그대로다.
- **별점 연동**(`rapidraw.rs`): 별점은 `<파일>.rrdata`의 `rating`/`flag:"reject"`와 `<이름>.xmp`의 `xmp:Rating`(뺌 = -1)에서 읽고, 여러 개면 가장 최근에 바뀐 파일이 이긴다(RapidRAW·PhotoPick·AutoVlog가 각각 일부를 쓴다). 쓸 때는 rrdata를 JSON 값으로 읽어 `rating`·`flag`만 바꾸고 나머지 필드와 순서는 그대로(serde_json `preserve_order`), 임시 파일에 쓴 뒤 이름 바꾸기, 읽은 뒤 RapidRAW가 그 사이에 저장했으면 다시 읽는다. 읽을 수 없는 rrdata는 덮어쓰지 않는다. XMP는 있는 파일만 고친다(오너 RapidRAW 설정이 `XMP 없으면 만들기` 꺼짐). 고르기 화면은 3초마다·창에 돌아올 때 사이드카를 다시 읽어 RapidRAW에서 바꾼 별점을 받아 온다.
- **RapidRAW로 편집**: 5점 사진 전부(없으면 지금 사진)를 `RapidRAW.exe 파일…`로 연다(켜져 있으면 그 창이 받음). RAW+JPG면 RAW. 명령줄 3.2만 자를 넘는 만큼은 빼고 몇 장 보냈는지 알린다. RapidRAW는 `RAPIDRAW_PATH` → `%LOCALAPPDATA%\RapidRAW` → Program Files 순으로 찾는다.
- **내보내기**: 5점(사람 별점이 있으면 그것, 없으면 자동)만 `<루트>/export/<날짜>`(없으면 `<날짜>/export`)에 `<이름>.jpg`로. RapidRAW 보정(rrdata `adjustments`에 값)이 있으면 `RapidRAW.exe export … --keep-metadata`(창 없음), 없으면 카메라 JPG 복사, RAW만 있으면 RapidRAW 기본 현상. AutoVlog가 만든 파일은 앱 데이터 `exports.json`에 원본·사이드카의 크기·시각과 함께 적어 두고, 그대로면 다시 만들지 않는다. 5점에서 내려가면 다음 내보내기에서 **AutoVlog가 만들었고 그 뒤 바뀌지 않은 파일만** 지운다. 오너가 직접 넣은 같은 이름 파일이나 손댄 파일은 그대로 두고 `직접 둔 파일 n개는 그대로`로 알린다. 원본 사진은 옮기거나 지우지 않는다. `영상 만들기`는 기존 편집기로 그 폴더를 연다(export 사진이 있으면 기존대로 그것만 씀). 구글포토 업로드는 기존 버튼 그대로(export JPG만).
- **취향 학습**(`cull::Taste`): 사람 별점이 있는 사진의 CLIP 768차원 + 품질 5개를 앱 데이터 `photo_taste.json`에 모으고, PhotoPick의 `Ranker`(폴더 단위로 나눠 검증, 평균 찍기보다 MAE가 0.03 이상 좋을 때만 켜짐)로 학습한다. 켜지면 쓰레기가 아닌 사진의 자동 점수를 학습 예측(2~5)으로 바꾸고 화면에 `내 취향 반영 중`. 영상 취향(taste_*)의 승인 버튼은 쓰지 않고 검증으로 자동 승인한다(사진은 바로 쓰는 별점이라). 사람 별점 12장·폴더 4개 미만이면 꺼져 있다.
- 분석 캐시: 앱 데이터 `cull/<폴더>.json`(파일 크기·시각별), 썸네일 `cache/cull/`. 사진 1장 약 2.5초(CLIP 포함, 첫 장은 모델 로드), 다시 열면 8장 14ms. RAW만 있는 사진은 RAW 안의 가장 큰 JPEG 미리보기로 분석·표시한다(TIFF 기반 RAW: ARW·NEF·CR2·DNG 등, CR3는 안 됨).
- **실제 확인**: 260725 JPG 8장을 임시 폴더에 복사해 실제 RapidRAW 1.7.4 CLI로 스캔→별점→내보내기(`real_cull_export`, 선택 검사). 보정 안 한 사진은 원본과 바이트가 같고, `exposure 1.5` 보정은 평균 밝기 0.594 → 0.861로 반영, 두 번째 내보내기는 0장 다시 만듦, 별점 4로 내리면 그 파일만 빠짐. 이 과정에서 RapidRAW가 내보내면서 rrdata를 고쳐 쓴다는 걸 찾아(그래서 매번 다시 만들던 버그) 만든 뒤의 사이드카 상태를 적도록 고쳤고, 단위 검사가 이를 잡는다. RapidRAW 설정 파일은 바뀌지 않았다. 별개로 같은 사진 복사본 CLI 내보내기 1장 약 3~8초(GPU), EXIF 촬영 시각 유지 확인.
- 검사: `cargo test` 88개 통과(선택 10개 제외, 순차 실행), `npm test` 34개(`cull.test.mjs` 5개 추가), `npm run build`, `npm run test:ui`(이제 `tests/ui.mjs`가 편집 화면과 새 `cull-screen.browser.mjs`를 차례로 돌린다: 점수순·자동/사람 구분·키 별점·뺌·지움·RapidRAW 쪽 별점이 돌아옴·묶음 비교·RapidRAW 열기 파일·내보내기 보고·시간순·어두운 테마). 깨지면 실패하는 검사: 자동 점수·쓰레기(`junk_gets_one_star…`), 묶음(`bursts_group_by_time_and_look`), 묶음 추천·사람 우선(`one_recommended_per_group_and_the_person_always_wins`), 5점 채택·안 바뀐 건 그대로·내리면 빠짐·직접 둔 파일 보존(`export_makes_five_star_jpgs…`), 사이드카 왕복·모르는 필드·순서 보존(`rrdata_round_trip…`, `newest_sidecar_wins…`, `xmp_rating…`), RAW 미리보기, 취향 학습.
- 화면: `docs/screens/cull-light.png`, `cull-dark.png`, `cull-compare.png`.
- 한계: 눈 감음 감지 없음. 보정 여부는 rrdata에 조정값이 하나라도 저장돼 있으면 보정으로 본다(RapidRAW 자체 판정은 기본값과 비교; 기본값으로 되돌린 사진은 RapidRAW로 다시 현상됨). JPG 안에 들어 있는 XMP 별점은 읽지 않는다. RapidRAW가 켜져 있을 때 파일 열기는 오너 창에 사진이 뜨므로 실제 실행 확인은 하지 않았다(명령 구성만 검사). 오너 폴더(260725 등)의 XMP 별점은 대부분 1점이라 그대로 사람 별점으로 보인다.

## 2026-12-22 촬영 폴더 한눈에 보기
- **등록**: 시작 화면 `촬영 폴더 등록`으로 상위 폴더(예: `Pictures/cam`)를 한 번 고르면 `localStorage.shootRoot`에 저장되고, 시작 화면을 열 때마다 그 아래 날짜 폴더를 다시 읽어 새 폴더가 보인다. 폴더 이름 버튼으로 바꾼다. 루트의 `export` 폴더는 날짜 폴더로 치지 않는다.
- **한 줄에**(`Days.tsx`, `days.css`, `overview.rs`): 대표 썸네일, 이름, 영상 개수·총 길이, 사진(샷: JPG+ARW = 1), 5점 수, 편집 상태(편집 안 함 / 편집 중 = 저장된 편집 있음 / 렌더함 = 렌더 기록 있음 / 업로드함 = 유튜브 링크 있음). 날짜순(`260522`, `2026-10-03`, `260415_체육관꽃` 모두 이름의 날짜로), 최신이 위.
- **편집할 것 있음**(`overview::needs_edit`): 영상이나 5점 사진이 있고, 렌더한 적이 없거나 마지막 렌더 뒤에 미디어·`xmp`·`rrdata` 파일이 바뀐(수정 또는 생성 시각, 복사해 온 파일은 생성 시각이 복사한 때) 폴더. 왼쪽 주황 막대, `편집할 것 n` 버튼으로 그것만 보기(선택 기억).
- **이동**: 줄을 누르면 기존 열기(`load`), 별 버튼은 사진 고르기, 체크해서 `n개 일괄 편집`이면 기존 일괄 편집 화면이 그 폴더들로 시작한다(`Batch`의 `initial`).
- **빠르게**: 파일 이름·크기·시각, MP4 `moov/mvhd` 헤더(파일당 몇 번 작은 읽기, 실패하면 ffprobe), 사이드카 별점(`rapidraw::read`, 사람 별점만)만 본다. 영상 길이는 앱 데이터 `overview.json`에 파일 내용(경로·크기·시각)별로 캐시. 썸네일은 목록이 뜬 뒤 위에서부터 하나씩 ffmpeg로 240px JPG를 만들어 `cache/overview/`에 캐시. 상위 폴더가 없으면(외장 드라이브 빠짐) 오류 한 줄만 보이고 나머지는 그대로.
- 폴더 걷기는 `media::files` 하나로 모았다(`media::scan`, `cull::shots`, 목록이 같이 씀). 사진 샷 묶기는 `cull::group`.
- 실제 `Pictures/cam`(날짜 폴더 59개, 영상 223, 샷 1800, 파일 4017개, 읽기만, 캐시는 임시 폴더): 처음 3.2초(길이 캐시 없음), 캐시 있을 때 0.67~0.86초. 썸네일 59장 처음 21.5초(목록은 이미 떠 있고 하나씩 채워짐), 캐시 9ms. 사람 5점 33장. `AUTOVLOG_CAM=<폴더> cargo test real_cam -- --ignored --nocapture`.
- 검사: `cargo test` 91개 통과(선택 11개 제외, 순차), `npm test` 34개, `npm run build`, `npm run test:ui`(편집 화면 + 시작 화면 목록·필터·일괄 편집 넘기기·별 버튼으로 사진 고르기 + 고르기 화면). 깨지면 실패: `todo_rule`(편집할 것 기준), `dates_in_names`, `reads_day_folders_and_their_state`(합성 폴더: 개수·길이(mvhd v0/v1)·5점·대표 사진·export 제외·길이 캐시·편집 중/렌더함/업로드함·렌더 뒤 변경·없는 루트).
- 화면: `docs/screens/home-days-light.png`, `home-days-dark.png`.
- 한계: 5점은 사람 별점(사이드카)만 센다. 자동 점수 5점은 사진 고르기 분석(CLIP 등)이 있어야 해서 넣지 않았다. ON1(`.on1`) 별점은 읽지 않는다. 렌더 기록을 지우면 상태가 편집 중으로 돌아간다. 실제 앱 창으로는 확인하지 않았다(숨은 Edge + 모의 응답).

## 2026-12-22 여러 날짜 폴더를 영상 하나로 (묶음)
- **길**: 묶음은 앱 데이터 `sets.json`의 `{id, name, folders}`이고, `id`(`set:<시각>`)가 폴더 경로 자리에 그대로 들어간다. 세션·이전 편집·렌더 기록·일괄 편집은 폴더와 같은 코드를 타고, 실제 폴더가 필요한 명령만 `sets::folders(키)`로 푼다(폴더 하나면 자기 자신 하나). 기존 세션 파일은 그대로 열린다.
- **시작 화면**: 두 줄 이상 체크하면 `한 영상으로 묶기`(하나로)와 `n개 따로 일괄 편집`(폴더마다 하나)이 나란히 나온다. 묶인 줄에는 고리와 묶음 이름이 붙고, 편집 상태·`편집할 것`은 묶음 기준이며, 누르면 묶음이 열린다. 최근 프로젝트에도 묶음 이름으로 나온다. 묶인 날 하나만 따로 편집하려면 `폴더 열기`나 최근 프로젝트로 연다.
- **편집 화면 ① 메뉴**(`SetMenu.tsx`): 이름 바꾸기(기본은 `260724–260726`, 비우면 기본으로), 폴더 추가(새 폴더 것만 분석해 촬영 시각 자리에 끼움, 기존 컷은 그대로), 빼기(그 폴더 컷만 빠짐, 빠지는 컷 수를 먼저 물음). 폴더를 빼면 되돌리기 기록은 비우고, 직전 편집은 `이전 편집`에 남되 그 폴더 컷은 되살리지 않는다.
- **합치기**(`media::unique`·`parts`, `photos::material`): 촬영 시각 순. 소스는 전체 경로로 구분하므로 `C0001.MP4`가 날마다 있어도 세션·프록시·편집안이 섞이지 않는다. **같은 날짜로 읽히는 서로 다른 폴더**에서만 이름과 크기가 같은 파일을 한 번만 쓴다(날짜가 다르거나 한 폴더 안이면 카메라 번호가 다시 돈 다른 파일일 수 있어 둘 다 둔다). 남기는 쪽: 이미 편집에 쓰는 것 > 사람 별점이 있는 것 > JPG+RAW가 다 있는 것 > 앞 폴더. 파일은 지우거나 옮기지 않는다.
- **같은 날 한 줄**: `261003` + `2026-10-03`이 한 줄(폴더 아이콘과 개수), 이름 뒤 글자는 살린다(`260530 v`). 열면 그 폴더들의 묶음이 만들어지고, 이미 편집한 폴더가 있으면 가장 최근 편집을 복사해 이어 간다(다른 폴더 편집과 이전 편집 기록은 묶음의 `이전 편집`으로). 이때 다른 폴더의 새 파일은 타임라인에 넣지 않고 원본 보관함에 보인다. 원래 폴더 세션은 그대로 남고, 따로 다시 편집하면 최근 프로젝트에 다시 나온다.
- **사진 고르기·내보내기**: 여러 폴더를 한 화면에서 고르고, 5점 JPG는 각 폴더의 export로 나간다. 한 날짜에 export가 하나라도 있으면 그날 사진은 export만 쓴다. 한 폴더 안에 이름이 같은 다른 사진이 있으면 `-2`를 붙인다(전엔 덮어썼다). 빠진 폴더의 export는 건드리지 않는다.
- **업로드**: 구글포토·원본 지우기는 묶음의 폴더를 차례로, 완성본 제목은 묶음 이름. 한글·빈칸이 있는 폴더 이름(`260522 제주`)이 "날짜 폴더 이름이 이상함"으로 막히던 것과, `UPSYNC_DRY=1`에서 사진 업로드가 구글로 요청을 보내던 것을 고쳤다.
- **실제 `Pictures/cam`**(읽기만, 다른 작업으로 CPU 100%일 때): 53줄(폴더 55개), 처음 1.2초, 이후 1.0~1.3초. `AUTOVLOG_THUMBS=1`이면 썸네일도 잰다.
- 검사(깨지면 실패): `folders_of_a_set_merge_in_time_order_without_copies`, `a_set_renders_both_days_in_order`(같은 이름 영상이 든 두 날짜 → 저장 → 폴더 하나 빠진 채 열기 → 실제 4K MP4, 앞은 첫날 뒤는 둘째 날 색), `a_same_day_set_takes_over_the_edits_of_its_folders`, `a_set_is_kept_renamed_and_changes_folders`, `a_set_exports_each_day_into_its_own_folder`, `a_set_uploads_every_day_and_joins_the_reports`, `reads_day_folders_and_their_state`(같은 날 한 줄·묶음 상태), `each_folder_comes_back_with_its_own_edit`(기존 폴더 하나 세션), `assist.test.mjs`의 폴더 추가, `cull-screen.browser.mjs`의 묶기→추가→이름→다시 켜기→빼기.
- 돌린 것: `cargo test` 98개 통과(선택 11개 제외), `npm test` 35개, `npm run build`, `npm run test:ui`의 두 화면 검사.
- 화면: `docs/screens/home-days-light.png`, `home-days-dark.png`, `home-days-pick.png`, `set-menu-light.png`, `set-menu-dark.png`.
- 한계: 실제 앱 창과 실제 업로드로는 확인하지 않았다(숨은 Edge + 모의 응답, 가짜 업로드). 빠진 폴더가 있는 채로 처음 연 묶음은 나중에 그 폴더가 돌아와도 타임라인에 자동으로 들어가지 않고 원본 보관함에 나온다. 한 폴더가 여러 묶음에 들면 목록에는 최근에 편집한 묶음만 보인다.

## 세로 사진 넘침 고침 (2026-12-22)
- 원인: 크게 보기(`.viewer`)의 격자 줄 높이가 사진 높이를 따라가서 `max-height: 100%`가 듣지 않았다. 세로 사진이 영역 아래로 약 900px 나갔다. 줄 높이를 영역 높이로 고정했다.
- 비교: 7장 이상이면 줄이 눌려 사진이 별점과 아랫줄 사진을 덮던 것을 고쳤다(두 줄까지 한 화면, 나머지는 스크롤). 크기는 창이 아니라 비교 영역 높이로 계산하고, 4장까지는 한 줄이 높이를 다 쓴다.
- 목록 썸네일: 위아래를 자르지 않고 사진 전체를 보인다.
- 다른 화면: 편집 미리보기는 원래 전체가 들어온다(검사 추가). 원본 보관함·날짜 목록은 고정 크기 칸이라 넘치지 않고, 칸을 채우느라 가장자리가 잘리는 것은 그대로 뒀다.
- 검사: `cull-screen.browser.mjs`가 2:3·9:16·EXIF 회전 6 사진을 1360x860·1000x640, 밝은·어두운 테마, 내보내기 결과 줄이 열린 상태로 본다(고치기 전 코드에서 실패 확인). 편집 미리보기는 `edit-screen.browser.mjs`.
- 돌린 것: `npm test` 35개, `npm run build`, `test:ui`의 두 화면 검사.
- 화면: `docs/screens/cull-portrait-before.png`(고치기 전), `cull-portrait-light.png`, `cull-portrait-dark-small.png`, `cull-portrait-compare.png`, `cull-portrait-compare-many.png`.
- 한계: 숨은 Edge와 만든 사진으로 확인했고 실제 앱 창으로는 보지 않았다. JPG 없이 RAW만 있는 사진은 내장 미리보기에 RAW의 회전 정보를 옮기지 않으므로 세로 사진이 누워 보일 수 있다(코드로만 확인).

## 폴더를 읽는 중에 뒤로 가기 (2026-12-22)
- 원인: 읽기·분석이 도는 동안 헤더의 처음 화면 버튼이 꺼져 있었고, 화면에도 Rust 쪽에도 읽기를 멈추는 길이 없었다. 분석 중 자동 저장이 돌아서 잘못 연 폴더가 바로 "편집 중"이 되기도 했다.
- **화면**: 폴더를 여는 동안 헤더 맨 앞이 `뒤로`(Esc도 됨)로 바뀐다. 첫 컷이 나오기 전에는 가운데에 폴더 이름과 도는 표시가 나온다. 누르면 바로 시작 화면으로 간다. 분석 중에 컷을 고쳤을 때만 먼저 묻는다. 사진 고르기의 점수 매기는 중도 같다. 열린 편집 안에서 읽는 일(묶음에 폴더 추가, 원본 보관함·이전 편집의 영상 분석, BGM 박자 분석)은 위쪽 막대의 `취소`로 멈추고 편집은 그대로다. 폴더 추가를 취소하면 묶음의 폴더 목록도 되돌린다. 일괄 편집의 `전체 취소`는 분석 중인 영상도 바로 멈춘다(전엔 그 영상이 끝나야 멈췄다).
- **작업 번호**(`reading.ts`, `ff.rs`): 읽기 한 번이 번호를 갖고 그 명령(`scan`·`analyze`·`transcribe`·`clip_onsets`·`analyze_beats`·`cull_scan`)에 `job`으로 붙는다. `read_cancel(job)`은 그 번호로 도는 자식 프로세스를 끄고 이후 명령은 시작하지 않는다. 화면에서 멈춘 읽기의 응답은 끝나지 않는 약속이 되어, 늦은 결과·오류가 다음 화면에 닿지 않는다. 진행률(`cull-progress`)에도 번호가 있다.
- **프로세스 끄기**: Windows 작업 개체(`Tree`)로 자식의 자식까지 한 번에 끈다. 처음엔 `taskkill /T`를 썼는데 바쁜 PC에서 ffmpeg가 12.1초 뒤에야 사라졌다. 바꾼 뒤 같은 검사에서 0.85초(프록시 만드는 중), 0.09초(분석 중), 0.32초(cmd가 띄운 ping까지). 렌더·AI 취소도 같은 방식이다(업로드 취소는 그대로 `taskkill`).
- **캐시**: 끝난 프록시·분석은 남아 다음에 쓴다. 멈춘 분석·장면 점수를 "0점"으로 저장하지 않고, 반쯤 쓴 `.part.mp4`·`.wav`·`.srt`는 지운다. 같은 영상을 바로 다시 열면 앞 작업이 사라질 때까지 기다린다(`claim`). 사진 점수는 멈춰도 전에 매긴 것을 잃지 않는다.
- **세션**(아래 "분석 중 고친 컷도 저장"에서 바뀜): 폴더를 다 읽은 뒤부터 자동 저장한다. 그래서 처음 여는 폴더를 멈추면 흔적이 없고, `처음부터 다시 분석`을 멈추면 이전 편집이 그대로다. 묶자마자 멈춘 묶음은 풀린다(편집이 있는 묶음과 같은 날 묶음은 그대로).
- 검사(깨지면 실패): `stop-reading.browser.mjs`(모든 길의 뒤로·Esc, 늦은 결과·오류·진행률, 세션 보존, 묶음 되돌리기, 일괄 편집), `stopping_a_job_kills_its_processes_and_starts_no_more`, `a_stopped_analysis_leaves_no_false_cache`, `a_stopped_scan_keeps_the_scores_it_had`, `a_set_is_kept_renamed_and_changes_folders`(풀기).
- 돌린 것: `cargo test` 101개 통과(선택 11개 제외), `npm test` 35개, `npm run build`, `npm run test:ui`의 세 화면 검사.
- 화면: `docs/screens/reading-light.png`, `reading-dark.png`, `analyzing-light.png`, `analyzing-dark.png`.
- 한계: 숨은 Edge와 만든 영상으로 확인했고 실제 앱 창으로는 보지 않았다. 앱 안에서 도는 사진 한 장의 점수 계산은 그 장이 끝나야 멈춘다. 분석 중 보이는 타임라인 띠 그림을 만드는 짧은 ffmpeg는 멈추지 않고 끝까지 돈다.

## 분석 중 고친 컷도 저장 (2026-12-22)
- 원인: 읽는 동안 자동 저장을 통째로 꺼 두어서, 분석이 끝나기 전에 앱을 닫으면 고친 컷이 사라졌다.
- **저장**: 읽는 중이라도 컷·고정·자막·손떨림을 바꾼 순간부터 자동 저장한다(바꾼 뒤 1초). 열기만 하면 읽는 동안은 저장하지 않는다.
- **이어서 분석**: 덜 읽은 영상의 경로를 세션의 `todo`에 같이 저장한다. 다시 열면 그 영상만 분석하고, 다 되면 `todo`가 사라진다. 분석에 실패한 영상도 `todo`에 남아 다음에 다시 해 본다. 예전 세션은 `todo`가 없어 그대로 열린다. 일괄 편집도 `todo`부터 분석하고 렌더한다.
- **고친 컷 유지**(`batch.ts`의 `readVideo`): 분석 결과는 같은 영상의 모든 컷(복제·나눈 컷, 되돌리기 단계, 보관함)에 붙는다. 구간은 처음 놓인 그대로인 컷만 추천 구간으로 옮긴다. 전에는 분석 중에 직접 줄인 구간을 추천 구간이 덮었고, 복제한 컷과 되돌린 컷은 분석 없이 남았다.
- **뒤로**: 고친 게 있으면 `저장하고 나가기`·`버리기`·`계속 편집` 중에 고른다. 버리면 열기 전 편집으로(없었으면 없음) 돌아간다.
- **처음부터 다시 분석**: 도중에 처음 고치는 순간 이전 편집을 "다시 분석 전" 버전으로 남긴다. 버리지 못하고 앱이 꺼져도 `이전 편집`에서 되찾는다(버전에는 컷만 있다).
- 검사(깨지면 실패): `stop-reading.browser.mjs`(열기만 함, 고친 뒤 새로 고침으로 닫기, 남은 영상만 분석, 분석 실패 뒤 재시도, 버리기, 저장하고 나가기, 다시 분석 취소), `batch.test.mjs`(덜 읽은 편집의 일괄 렌더, 드래그가 분석 결과를 지우지 않음). 자동 저장 끄기·항상 저장·`todo` 빼기·버리기에서 복원 빼기를 각각 넣어 보니 모두 실패했다.
- 돌린 것: `npm test` 36개, `npm run build`, 화면 검사 세 개. Rust는 고치지 않아 `cargo test`는 돌리지 않았다.
- 한계: 숨은 Edge와 만든 영상으로 확인했고, 실제 앱 창과 버튼 세 개짜리 Windows 확인 창은 보지 않았다. 고친 뒤 1초 안에 앱이 꺼지면 그 변경은 저장되지 않는다(분석이 끝난 뒤의 편집과 같다).

## 다음 할 일
귀로 듣는 박자 확인(지연 상수 조정), apad 원인, 구독 AI 자막 교정 품질과 고른 구간을 실제 렌더로 보고 길이 규칙 조정.
