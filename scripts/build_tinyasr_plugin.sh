#!/usr/bin/env bash
# Builds the example TinyASR engine plug-in for the host.
# Produces libvani_tinyasr_engine.{dylib,so} under
# example/engines/build/tinyasr-plugin/.
#
# Requires: scripts/fetch_tinyasr.sh and a Rust toolchain (cargo).
# Usage: scripts/build_tinyasr_plugin.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${TINYASR_DIR:-$ROOT/src/third_party/tinyasr}"
[ -f "$SRC/Cargo.toml" ] || { echo "Run scripts/fetch_tinyasr.sh first"; exit 1; }

(cd "$SRC" && cargo build --release --features c-api)

BUILD="$ROOT/example/engines/build/tinyasr-plugin"
cmake -S "$ROOT/example/engines/tinyasr" -B "$BUILD" \
  -DCMAKE_BUILD_TYPE=Release \
  "-DTINYASR_DIR=$SRC" \
  "-DTINYASR_LIB=$SRC/target/release/libtinyasr.a"
cmake --build "$BUILD" -j"$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"

echo "Built:"
find "$BUILD" -maxdepth 3 \( -name 'libvani_tinyasr_engine.dylib' -o -name 'libvani_tinyasr_engine.so' \) -print
