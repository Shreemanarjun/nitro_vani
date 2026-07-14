#!/usr/bin/env bash
# Vendors whisper.cpp into src/third_party/whisper so VaniSpeech can be built
# with real speech-to-text (-DVANI_WITH_WHISPER=ON). Kept out of the default
# build so the plugin stays light and dependency-free unless you opt in.
#
# Usage: scripts/fetch_whisper.sh [tag]   (default tag: v1.7.4)
set -euo pipefail

TAG="${1:-v1.7.4}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/src/third_party/whisper"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Fetching whisper.cpp $TAG …"
git clone --depth 1 --branch "$TAG" https://github.com/ggerganov/whisper.cpp.git "$TMP/whisper"

rm -rf "$DEST"
mkdir -p "$DEST"
rsync -a \
  --exclude '.git' --exclude 'build' --exclude 'samples' \
  --exclude 'models/*.bin' --exclude 'bindings' --exclude 'examples/*/*.wav' \
  "$TMP/whisper/" "$DEST/"

echo "Vendored whisper.cpp $TAG → $DEST"
echo "Build the plugin with: cmake -DVANI_WITH_WHISPER=ON …"
echo "Then load a model, e.g. ggml-tiny.en-q5_1.bin from"
echo "  https://huggingface.co/ggerganov/whisper.cpp"
