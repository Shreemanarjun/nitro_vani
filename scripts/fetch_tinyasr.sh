#!/usr/bin/env bash
# Vendors TinyASR (GPL-3.0-or-later) into src/third_party/tinyasr for building
# the optional VaniSpeech streaming engine plug-in. Models are not fetched here;
# download and gunzip a .tzf model + silero_vad.onnx separately.
#
# Usage: scripts/fetch_tinyasr.sh [git-ref]
set -euo pipefail

REF="${1:-39021c5372df3d311c9968583c60331e03ab097b}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEST="$ROOT/src/third_party/tinyasr"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "Fetching TinyASR $REF …"
git clone --depth 1 --filter=blob:none --sparse \
  https://github.com/dkaraush/tinyasr.git "$TMP/tinyasr"
if [ "$REF" != "39021c5372df3d311c9968583c60331e03ab097b" ]; then
  git -C "$TMP/tinyasr" fetch --depth 1 origin "$REF"
  git -C "$TMP/tinyasr" checkout --detach FETCH_HEAD
fi
git -C "$TMP/tinyasr" sparse-checkout set src include

rm -rf "$DEST"
mkdir -p "$DEST"
rsync -a --exclude '.git' "$TMP/tinyasr/" "$DEST/"
echo "Vendored TinyASR $REF → $DEST"
