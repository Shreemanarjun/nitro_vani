#!/usr/bin/env bash
# Builds the example TinyASR engine plug-in.
#
# Usage:
#   scripts/build_tinyasr_plugin.sh            # host shared library + tests
#   scripts/build_tinyasr_plugin.sh host       # same
#   scripts/build_tinyasr_plugin.sh android    # Android .so + .a per ABI
#   scripts/build_tinyasr_plugin.sh ios        # iOS static xcframework
#
# Requires: scripts/fetch_tinyasr.sh, Cargo/Rust, and CMake. Android needs the
# NDK; iOS needs Xcode and the Rust iOS targets (installed on demand).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${TINYASR_DIR:-$ROOT/src/third_party/tinyasr}"
[ -f "$SRC/Cargo.toml" ] || { echo "Run scripts/fetch_tinyasr.sh first"; exit 1; }
PLATFORM="${1:-host}"
BUILD_ROOT="$ROOT/example/engines/build/tinyasr-plugin"
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
CARGO_BIN="${CARGO:-cargo}"
if command -v rustup >/dev/null 2>&1; then
  if _rustup_cargo="$(rustup which cargo 2>/dev/null)"; then
    CARGO_BIN="$_rustup_cargo"
  fi
  if _rustup_rustc="$(rustup which rustc 2>/dev/null)"; then
    export RUSTC="$_rustup_rustc"
  fi
fi

ensure_target() {
  local target="$1"
  if ! rustup target list --installed 2>/dev/null | grep -qx "$target"; then
    rustup target add "$target"
  fi
}

build_host() {
  (cd "$SRC" && "$CARGO_BIN" build --release --features c-api)
  local lib="$SRC/target/release/libtinyasr.a"
  case "$(uname -s)" in
    MINGW*|MSYS*|CYGWIN*)
      if [ -f "$SRC/target/release/tinyasr.lib" ]; then
        lib="$SRC/target/release/tinyasr.lib"
      fi
      ;;
  esac
  local build="$BUILD_ROOT"
  cmake -S "$ROOT/example/engines/tinyasr" -B "$build" \
    -DCMAKE_BUILD_TYPE=Release \
    "-DTINYASR_DIR=$SRC" \
    "-DTINYASR_LIB=$lib" \
    -DVANI_TINYASR_BUILD_TESTS=ON
  cmake --build "$build" --config Release --parallel "$JOBS"
  echo "Built:"
  find "$build" -maxdepth 4 \( -name 'libvani_tinyasr_engine.dylib' \
    -o -name 'libvani_tinyasr_engine.so' \
    -o -name 'vani_tinyasr_engine.dll' \
    -o -name 'libvani_tinyasr_engine.dll' \
    -o -name 'vani_tinyasr_engine_tests' \
    -o -name 'vani_tinyasr_engine_tests.exe' \) -print
}

find_ndk() {
  if [ -n "${ANDROID_NDK_HOME:-}" ] && [ -d "$ANDROID_NDK_HOME" ]; then
    echo "$ANDROID_NDK_HOME"; return
  fi
  if [ -n "${ANDROID_NDK_ROOT:-}" ] && [ -d "$ANDROID_NDK_ROOT" ]; then
    echo "$ANDROID_NDK_ROOT"; return
  fi
  for base in "${ANDROID_HOME:-}" "$HOME/Library/Android/sdk" "${ANDROID_SDK_ROOT:-}"; do
    [ -n "$base" ] && [ -d "$base/ndk" ] || continue
    ls -d "$base"/ndk/* 2>/dev/null | sort -V 2>/dev/null | tail -n 1 || true
    return
  done
}

build_android_abi() {
  local abi="$1" rust_target="$2" clang_name="$3"
  local ndk="$4" toolchain="$5" llvm_ar="$6"
  ensure_target "$rust_target"
  local env_name
  env_name="CARGO_TARGET_$(echo "$rust_target" | tr '[:lower:]-' '[:upper:]_')_LINKER"
  export "$env_name=$toolchain/$clang_name"
  if [ "$rust_target" = "armv7-linux-androideabi" ]; then
    # TinyASR's ARMv7 kernels use NEON, which Android armv7 does not imply.
    export CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS="${CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_RUSTFLAGS:-} -C target-feature=+neon"
  fi
  (cd "$SRC" && "$CARGO_BIN" build --release --features c-api --target "$rust_target")
  local rustlib="$SRC/target/$rust_target/release/libtinyasr.a"
  local out="$BUILD_ROOT/android/$abi"
  local build="$BUILD_ROOT/.android-$abi"
  mkdir -p "$out/include"
  cp "$ROOT/src/vani_speech_engine.h" \
    "$ROOT/example/engines/tinyasr/vani_tinyasr_engine.h" "$out/include/"
  cmake -S "$ROOT/example/engines/tinyasr" -B "$build" \
    -DCMAKE_TOOLCHAIN_FILE="$ndk/build/cmake/android.toolchain.cmake" \
    -DANDROID_ABI="$abi" \
    -DANDROID_PLATFORM=android-24 \
    -DCMAKE_BUILD_TYPE=Release \
    "-DTINYASR_DIR=$SRC" \
    "-DTINYASR_LIB=$rustlib" \
    "-DCMAKE_LIBRARY_OUTPUT_DIRECTORY=$out"
  cmake --build "$build" --parallel "$JOBS"
  local obj
  obj="$(find "$build" -name 'vani_tinyasr_engine.cpp.o' | head -n 1)"
  if [ -n "$obj" ] && [ -x "$llvm_ar" ]; then
    local script="$build/merge-static.mri"
    {
      echo "CREATE $out/libvani_tinyasr_engine.a"
      echo "ADDLIB $rustlib"
      echo "ADDMOD $obj"
      echo "SAVE"
      echo "END"
    } > "$script"
    "$llvm_ar" -M < "$script"
  fi
}

build_android() {
  local ndk
  ndk="$(find_ndk)"
  [ -n "$ndk" ] && [ -d "$ndk" ] || { echo "Android NDK not found (set ANDROID_NDK_HOME)"; exit 1; }
  local host_tag
  host_tag="$(find "$ndk/toolchains/llvm/prebuilt" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
  local toolchain="$host_tag/bin"
  local llvm_ar="$toolchain/llvm-ar"
  [ -x "$toolchain/aarch64-linux-android24-clang" ] || {
    echo "NDK API 24 clang not found under $toolchain"; exit 1;
  }
  build_android_abi "arm64-v8a" "aarch64-linux-android" \
    "aarch64-linux-android24-clang" "$ndk" "$toolchain" "$llvm_ar"
  build_android_abi "armeabi-v7a" "armv7-linux-androideabi" \
    "armv7a-linux-androideabi24-clang" "$ndk" "$toolchain" "$llvm_ar"
  build_android_abi "x86_64" "x86_64-linux-android" \
    "x86_64-linux-android24-clang" "$ndk" "$toolchain" "$llvm_ar"
  echo "Built Android plug-ins under $BUILD_ROOT/android/"
}

build_ios_slice() {
  local name="$1" rust_target="$2" arch="$3" sdk="$4" min_flag="$5" archive="$6"
  ensure_target "$rust_target"
  (cd "$SRC" && \
    IPHONEOS_DEPLOYMENT_TARGET=13.0 \
    "$CARGO_BIN" build --release --features c-api --target "$rust_target")
  local rustlib="$SRC/target/$rust_target/release/libtinyasr.a"
  [ -f "$rustlib" ] || { echo "TinyASR Rust library missing: $rustlib"; exit 1; }
  local sdk_path
  sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
  local clangxx
  clangxx="$(xcrun --sdk "$sdk" --find clang++)"
  local slice_dir="$BUILD_ROOT/ios/.slices/$name"
  mkdir -p "$slice_dir"
  local obj="$slice_dir/vani_tinyasr_engine.o"
  "$clangxx" -std=c++17 -O2 -arch "$arch" "$min_flag" \
    -isysroot "$sdk_path" \
    -I"$SRC/include" -I"$ROOT/src" \
    -c "$ROOT/example/engines/tinyasr/vani_tinyasr_engine.cpp" \
    -o "$obj"
  xcrun libtool -static -o "$archive" "$obj" "$rustlib"
}

build_ios() {
  local build="$BUILD_ROOT/ios"
  rm -rf "$build"
  mkdir -p "$build/.slices"
  local device="$build/libvani_tinyasr_engine-device.a"
  local sim_arm64="$build/.slices/sim-arm64/libvani_tinyasr_engine.a"
  local sim_x86_64="$build/.slices/sim-x86_64/libvani_tinyasr_engine.a"
  build_ios_slice device aarch64-apple-ios arm64 iphoneos \
    -miphoneos-version-min=13.0 "$device"
  build_ios_slice sim-arm64 aarch64-apple-ios-sim arm64 iphonesimulator \
    -mios-simulator-version-min=13.0 "$sim_arm64"
  build_ios_slice sim-x86_64 x86_64-apple-ios x86_64 iphonesimulator \
    -mios-simulator-version-min=13.0 "$sim_x86_64"
  local sim="$build/libvani_tinyasr_engine-simulator.a"
  xcrun lipo -create "$sim_arm64" "$sim_x86_64" -output "$sim"
  local headers_device="$build/Headers-device"
  local headers_sim="$build/Headers-simulator"
  mkdir -p "$headers_device" "$headers_sim"
  for header_dir in "$headers_device" "$headers_sim"; do
    cp "$ROOT/src/vani_speech_engine.h" \
      "$ROOT/example/engines/tinyasr/vani_tinyasr_engine.h" "$header_dir/"
  done
  xcodebuild -create-xcframework \
    -library "$device" -headers "$headers_device" \
    -library "$sim" -headers "$headers_sim" \
    -output "$build/vani_tinyasr_engine.xcframework" >/dev/null
  echo "Built: $build/vani_tinyasr_engine.xcframework"
}

case "$PLATFORM" in
  host) build_host ;;
  android) build_android ;;
  ios) build_ios ;;
  *) echo "Usage: $0 [host|android|ios]"; exit 1 ;;
esac
