#!/usr/bin/env bash
# Builds whisper.cpp for iOS (device arm64 + simulator arm64) and assembles
# ios/nitro_vani/whisper.xcframework, which the SPM VaniSpeechCpp target links
# for real speech-to-text. Requires whisper vendored: scripts/fetch_whisper.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WHISPER="$ROOT/src/third_party/whisper"
[ -f "$WHISPER/CMakeLists.txt" ] || { echo "Run scripts/fetch_whisper.sh first"; exit 1; }

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

build_slice() { # <name> <sysroot>
  local name="$1" sysroot="$2"
  mkdir -p "$TMP/$name"
  cat > "$TMP/$name/CMakeLists.txt" <<EOF
cmake_minimum_required(VERSION 3.16)
project(w CXX C)
set(WHISPER_BUILD_EXAMPLES OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(WHISPER_BUILD_SERVER OFF CACHE BOOL "" FORCE)
set(GGML_METAL OFF CACHE BOOL "" FORCE)
set(GGML_OPENMP OFF CACHE BOOL "" FORCE)
set(GGML_BLAS OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
add_subdirectory($WHISPER whisper)
EOF
  cmake -S "$TMP/$name" -B "$TMP/$name/build" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sysroot" \
    -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 >/dev/null
  cmake --build "$TMP/$name/build" -j"$(sysctl -n hw.ncpu)" >/dev/null
  libtool -static -o "$ROOT/ios/Frameworks/libwhisper_ios_$name.a" \
    $(find "$TMP/$name/build" -name '*.a')
}

echo "Building whisper for iOS simulator …"; build_slice sim iphonesimulator
echo "Building whisper for iOS device …";    build_slice dev iphoneos

mkdir -p "$ROOT/ios/whisper_include"
cp "$WHISPER/include/whisper.h" "$ROOT/ios/whisper_include/"
cp "$WHISPER"/ggml/include/*.h "$ROOT/ios/whisper_include/"
# Headers next to the forwarder so #include "whisper.h" resolves.
cp "$WHISPER/include/whisper.h" "$WHISPER"/ggml/include/*.h \
   "$ROOT/ios/nitro_vani/Sources/VaniSpeechCpp/include/"

rm -rf "$ROOT/ios/nitro_vani/whisper.xcframework"
xcodebuild -create-xcframework \
  -library "$ROOT/ios/Frameworks/libwhisper_ios_dev.a" -headers "$ROOT/ios/whisper_include" \
  -library "$ROOT/ios/Frameworks/libwhisper_ios_sim.a" -headers "$ROOT/ios/whisper_include" \
  -output "$ROOT/ios/nitro_vani/whisper.xcframework"
echo "Built ios/nitro_vani/whisper.xcframework (device + simulator)."
