# OpenCV + gyroflow-core 빌드 플랜 (Windows)

## 목표
`gyroflow_stabilizer` Rust 크레이트에 OpenCV를 정적/동적 링크하여
DIS optical flow + FindEssentialMat pose estimation 사용 가능하게 함.

## 현재 상태
- `StabilizationMethod::gyroflow` 선택 시 동작하나 Akaze+Almeida (순수 Rust) 조합 사용 중
- 더 빠르고 정확한 DIS + FindEssentialMat은 `use-opencv` feature 필요
- `StabilizationMethod::vidstab`은 이미 동작 (ffmpeg vidstab 필터)

## 작업 순서

### 1. vcpkg로 OpenCV 설치
```powershell
git clone https://github.com/microsoft/vcpkg C:\vcpkg
C:\vcpkg\bootstrap-vcpkg.bat
C:\vcpkg\vcpkg install opencv4[core,calib3d,features2d,imgproc,optflow,video]:x64-windows
```

### 2. 환경변수 설정
```powershell
$env:VCPKG_ROOT = "C:\vcpkg"
$env:OPENCV_INCLUDE_PATHS = "C:\vcpkg\installed\x64-windows\include"
$env:OPENCV_LINK_PATHS = "C:\vcpkg\installed\x64-windows\lib"
$env:OPENCV_LINK_LIBS = "opencv_world4"
```
→ `build_windows.bat`에 영구 추가 또는 시스템 환경변수로 설정.

### 3. Cargo.toml 수정
파일: `rust/gyroflow_stabilizer/Cargo.toml`

```toml
[dependencies]
gyroflow-core = { git = "https://github.com/gyroflow/gyroflow", package = "gyroflow-core", features = ["use-opencv"] }
opencv = { version = "0.98", default-features = false, features = ["calib3d", "features2d", "imgproc", "optflow", "clang-runtime"] }
```

### 4. lib.rs 수정
`of_method`를 2 (DIS), `pose_method`를 0 (FindEssentialMat)으로 변경:

```rust
mgr.set_of_method(2);  // DIS (OpenCV)
// pose_method 기본값 0 = FindEssentialMat (OpenCV) 이미 OK
```

현재 코드에서 `pose_method.store(1, ...)` 줄 제거.

### 5. build_windows.bat 수정
OpenCV DLL을 flutter runner에 복사하는 줄 추가:
```bat
copy /Y "C:\vcpkg\installed\x64-windows\bin\opencv_world4*.dll" "..\..\windows\runner\"
```

### 6. 빌드 및 테스트
```bat
cd rust\gyroflow_stabilizer
build_windows.bat
flutter run -d windows
```

## 주의사항
- vcpkg OpenCV 빌드는 20-40분 소요
- `clang-runtime` feature는 clang/LLVM 설치 필요: `winget install LLVM.LLVM`
- opencv crate 버전은 gyroflow-core Cargo.toml의 `0.98`과 맞춰야 함
- 배포 시 opencv_world4.dll을 앱과 함께 패키징 필요

## 퀄리티 비교
| 방식 | 속도 | 정확도 |
|------|------|--------|
| vidstab (현재 기본) | 빠름 | 충분 |
| Akaze + Almeida | 매우 느림 | 낮음 |
| DIS + FindEssentialMat (OpenCV) | 빠름 | 높음 |
