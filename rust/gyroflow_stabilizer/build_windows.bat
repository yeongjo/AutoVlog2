@echo off
REM Build gyroflow_stabilizer for Windows x64
REM Prerequisites: Rust MSVC toolchain, Visual Studio Build Tools
REM   rustup target add x86_64-pc-windows-msvc

echo Building gyroflow_stabilizer for Windows x64...
cargo build --release --target x86_64-pc-windows-msvc

if %ERRORLEVEL% NEQ 0 (
    echo Build failed!
    exit /b %ERRORLEVEL%
)

set OUT_DIR=..\..\windows\runner\
copy /Y "target\x86_64-pc-windows-msvc\release\gyroflow_stabilizer.dll" "%OUT_DIR%"
echo Copied to %OUT_DIR%gyroflow_stabilizer.dll

echo Done. Rebuild Flutter app with: flutter build windows
