#!/usr/bin/env bash
# Builds the example transcribe.cpp streaming engine plug-in for the host.
# Produces libvani_transcribe_engine.{dylib,so,dll} under
# example/engines/build/transcribe-plugin/.
#
# Requires: scripts/fetch_transcribe_cpp.sh (or a TRANSCRIBE_CPP_DIR override).
# Usage: scripts/build_transcribe_plugin.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${TRANSCRIBE_CPP_DIR:-$ROOT/src/third_party/transcribe.cpp}"
[ -f "$SRC/CMakeLists.txt" ] || { echo "Run scripts/fetch_transcribe_cpp.sh first"; exit 1; }

BUILD="$ROOT/example/engines/build/transcribe-plugin"
CMAKE_ARGS=(
  -S "$ROOT/example/engines/transcribe"
  -B "$BUILD"
  -DCMAKE_BUILD_TYPE=Release
  "-DTRANSCRIBE_CPP_DIR=$SRC"
)
if [ "${VANI_TRANSCRIBE_METAL:-0}" = "1" ]; then
  CMAKE_ARGS+=(-DVANI_TRANSCRIBE_METAL=ON)
else
  CMAKE_ARGS+=(-DVANI_TRANSCRIBE_METAL=OFF)
fi
cmake "${CMAKE_ARGS[@]}"
cmake --build "$BUILD" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"

echo "Built:"
find "$BUILD" -maxdepth 3 \( -name 'libvani_transcribe_engine.dylib' -o -name 'libvani_transcribe_engine.so' -o -name 'vani_transcribe_engine.dll' \) -print
