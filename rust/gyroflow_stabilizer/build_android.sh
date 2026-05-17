#!/bin/bash
# Build gyroflow_stabilizer for Android arm64-v8a and armeabi-v7a
# Prerequisites:
#   cargo install cargo-ndk
#   rustup target add aarch64-linux-android armv7-linux-androideabi
#   Android NDK installed and ANDROID_NDK_HOME set

set -e

TARGETS=("aarch64-linux-android" "armv7-linux-androideabi")
ABI_NAMES=("arm64-v8a" "armeabi-v7a")
OUT_DIR="../../android/app/src/main/jniLibs"

for i in "${!TARGETS[@]}"; do
    TARGET="${TARGETS[$i]}"
    ABI="${ABI_NAMES[$i]}"

    echo "Building for $TARGET ($ABI)..."
    cargo ndk --target "$TARGET" --android-platform 21 -- build --release

    mkdir -p "$OUT_DIR/$ABI"
    cp "target/$TARGET/release/libgyroflow_stabilizer.so" "$OUT_DIR/$ABI/"
    echo "  → $OUT_DIR/$ABI/libgyroflow_stabilizer.so"
done

echo "Done. Rebuild Flutter app with: flutter build apk"
