#!/usr/bin/env bash
# Vendors transcribe.cpp (MIT, ggml/GGUF) into src/third_party/transcribe.cpp
# for building the optional VaniSpeech streaming engine plug-in.
#
# Usage: scripts/fetch_transcribe_cpp.sh [git-ref]
# Default ref is the pinned commit validated with this plugin.
set -euo pipefail

REF="${1:-fcdf11ce393741db1bf7a84c9d3b6d74c6684866}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/src/third_party/transcribe.cpp"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Fetching transcribe.cpp $REF …"
git clone --depth 1 https://github.com/handy-computer/transcribe.cpp.git "$TMP/transcribe.cpp"
# If a non-default ref was requested, fetch it explicitly.
if [ "$REF" != "fcdf11ce393741db1bf7a84c9d3b6d74c6684866" ]; then
  git -C "$TMP/transcribe.cpp" fetch --depth 1 origin "$REF"
  git -C "$TMP/transcribe.cpp" checkout --detach FETCH_HEAD
fi

rm -rf "$DEST"
mkdir -p "$DEST"
rsync -a --exclude '.git' --exclude 'build' --exclude 'reports' \
  "$TMP/transcribe.cpp/" "$DEST/"

# transcribe.cpp's src/CMakeLists.txt uses CMAKE_SOURCE_DIR for its public
# include path, which breaks when embedded via add_subdirectory. Patch it to
# resolve relative to its own source tree instead.
python3 - "$DEST/src/CMakeLists.txt" <<'PYCODE'
import sys
from pathlib import Path
p = Path(sys.argv[1])
s = p.read_text()
s = s.replace(
    "$<BUILD_INTERFACE:${CMAKE_SOURCE_DIR}/include>",
    "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/../include>",
)
p.write_text(s)
PYCODE

echo "Vendored transcribe.cpp $REF → $DEST"
