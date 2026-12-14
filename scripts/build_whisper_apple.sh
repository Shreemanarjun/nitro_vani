#!/usr/bin/env bash
# Builds whisper.cpp static libs and assembles the xcframeworks that BOTH the
# SPM (VaniSpeechCpp binaryTarget) and CocoaPods (vendored_frameworks) builds
# link for real speech-to-text:
#   ios/nitro_vani/whisper.xcframework    (iOS device arm64 + simulator arm64)
#   macos/nitro_vani/whisper.xcframework  (macOS universal: arm64 + x86_64)
# Requires whisper vendored first: scripts/fetch_whisper.sh
# Usage: scripts/build_whisper_apple.sh [ios|macos|all]   (default: all)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WHISPER="$ROOT/src/third_party/whisper"
[ -f "$WHISPER/CMakeLists.txt" ] || { echo "Run scripts/fetch_whisper.sh first"; exit 1; }
TARGET="${1:-all}"

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

build_slice() { # <name> <cmake system> <sysroot> <deployment target> <archs> → $TMP/<name>.a
  local name="$1" system="$2" sysroot="$3" deploy="$4" archs="$5"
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
set(GGML_NATIVE OFF CACHE BOOL "" FORCE)
set(BUILD_SHARED_LIBS OFF CACHE BOOL "" FORCE)
add_subdirectory($WHISPER whisper)
EOF
  cmake -S "$TMP/$name" -B "$TMP/$name/build" \
    -DCMAKE_SYSTEM_NAME="$system" -DCMAKE_OSX_SYSROOT="$sysroot" \
    -DCMAKE_OSX_ARCHITECTURES="$archs" -DCMAKE_OSX_DEPLOYMENT_TARGET="$deploy" >/dev/null
  cmake --build "$TMP/$name/build" -j"$(sysctl -n hw.ncpu)" >/dev/null
  libtool -static -o "$TMP/libwhisper_$name.a" $(find "$TMP/$name/build" -name '*.a')
}

assemble() { # <platform dir> <slice>...
  local platform="$1"; shift
  local headers="$TMP/headers" args=()
  mkdir -p "$headers"
  cp "$WHISPER/include/whisper.h" "$WHISPER"/ggml/include/*.h "$headers/"
  # Headers next to the forwarder so #include "whisper.h" resolves in both builds.
  cp "$headers"/*.h "$ROOT/$platform/nitro_vani/Sources/VaniSpeechCpp/include/"
  for slice in "$@"; do args+=(-library "$TMP/libwhisper_$slice.a" -headers "$headers"); done
  rm -rf "$ROOT/$platform/nitro_vani/whisper.xcframework"
  xcodebuild -create-xcframework "${args[@]}" \
    -output "$ROOT/$platform/nitro_vani/whisper.xcframework"
  echo "Built $platform/nitro_vani/whisper.xcframework"
}

if [ "$TARGET" = ios ] || [ "$TARGET" = all ]; then
  build_slice ios_sim iOS iphonesimulator 13.0 arm64
  build_slice ios_dev iOS iphoneos 13.0 arm64
  assemble ios ios_dev ios_sim
fi
if [ "$TARGET" = macos ] || [ "$TARGET" = all ]; then
  build_slice macos Darwin macosx 10.15 "arm64;x86_64"
  assemble macos macos
fi
