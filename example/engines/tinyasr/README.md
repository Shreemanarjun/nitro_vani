# TinyASR engine plug-in

A standalone VaniSpeech ABI-2 engine backed by
[TinyASR](https://github.com/dkaraush/tinyasr)
([TelegramMessenger/TinyASR](https://huggingface.co/TelegramMessenger/TinyASR),
GPL-3.0-or-later). TinyASR ships quantized INT4 models (~29–38 MiB gzipped)
for 75 languages, with Zipformer/Zapformer streaming, second-pass full-context
recognition, Silero VAD and end-of-turn detection.

> **License:** TinyASR and its models are GPL-3.0-or-later. The plug-in links
> the TinyASR library statically, so distributing it requires complying with
> the GPL (including making source available as required). Keep it an optional
> external engine if the host app is not GPL-compatible.

## Models and optional files

TinyASR loads an uncompressed `.tzf` recognizer and `silero_vad.onnx` beside
it. Optional sibling files are picked up automatically:

- `tinylid.bin` — spoken language detection for `language == "auto"` when the
  model has multiple languages (otherwise `auto` uses the model's first
  language).
- `tinypar.tpar` — paragraph/line-break formatting. One-shot file
  transcription emits formatted pieces; live streaming keeps partials live
  and emits the final paragraph-formatted transcript on `stream_finish`.
- `.tzf.gz` / `.onnx.gz` / `.bin.gz` / `.tpar.gz` are rejected with a
  decompress-first error rather than silently failing inside TinyASR.

```sh
# From the repo root, download and decompress one model plus VAD/LID/para:
MODEL=en-es-it-pt   # or en-ru-uk, hi-mr-ur, zh, ja, ...
mkdir -p models/tinyasr
base="https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models"
curl -fL "$base/${MODEL}.tzf.gz"        | gzip -dc > models/tinyasr/model.tzf
curl -fL "$base/silero_vad.onnx.gz"     | gzip -dc > models/tinyasr/silero_vad.onnx
curl -fL "$base/tinylid.bin.gz"         | gzip -dc > models/tinyasr/tinylid.bin
curl -fL "$base/tinypar.tpar.gz"        | gzip -dc > models/tinyasr/tinypar.tpar
```

## Build

```sh
scripts/fetch_tinyasr.sh
scripts/build_tinyasr_plugin.sh            # host shared lib + focused tests
scripts/build_tinyasr_plugin.sh android    # Android .so + .a (arm64/armv7/x86_64)
scripts/build_tinyasr_plugin.sh ios        # iOS device+simulator xcframework
```

Host output: `example/engines/build/tinyasr-plugin/libvani_tinyasr_engine.{dylib,so}`
(or `vani_tinyasr_engine.dll` on Windows) plus `vani_tinyasr_engine_tests`.
Android output: `example/engines/build/tinyasr-plugin/android/<abi>/` with
`libvani_tinyasr_engine.so`, `libvani_tinyasr_engine.a` and `include/`.
iOS output: `example/engines/build/tinyasr-plugin/ios/vani_tinyasr_engine.xcframework`.

Requirements: Rust/Cargo, CMake (host/Android), the Android NDK for Android,
and Xcode plus Rust iOS targets for iOS (targets are installed on demand).
The build uses the rustup toolchain when available, so cross targets match.
The vendored source lives under `src/third_party/tinyasr/` (ignored); models
stay separate.

## Model path

Pass either the `.tzf` file or a directory containing it:

- `<dir>/model.tzf` or any single `.tzf` file in `<dir>` (a file named
  `model.tzf` wins if several exist)
- `<dir>/silero_vad.onnx` must sit beside the model
- optional `<dir>/tinylid.bin` and `<dir>/tinypar.tpar`

The plug-in claims `.tzf`, so after registration
`engineForPath('/path/model.tzf')` and `loadModel('/path/model.tzf')` route to
`tinyasr`. TinyASR recognizes one language per session: pass the model's
language code (e.g. `en`, `es`, `ru`); `auto` or empty uses tinylid when present
and the model has multiple languages, else the model's first language. Live
`auto` detection buffers the first ~2 s of audio to identify the language before
opening the session. A region tag such as `en-US` falls back to `en` when the
model has `en`.

## Register

From native code (dynamic plug-in):

```c
#include "vani_speech_engine.h"
const VaniSpeechEngine* vani_tinyasr_engine(void);
vani_speech_engine_register(vani_tinyasr_engine());
```

For static native builds (Android `.a` / iOS xcframework), include
`vani_tinyasr_engine.h` (and `vani_speech_engine.h`) and call
`vani_tinyasr_register_engine()` — a header-only helper around
`vani_speech_engine_register(vani_tinyasr_engine())` — before Dart starts:

```swift
// Swift bridging header imports vani_tinyasr_engine.h
_ = vani_tinyasr_register_engine()
```

```cpp
// Android NDK / native C++ startup
#include "vani_tinyasr_engine.h"
vani_tinyasr_register_engine();
```

From Dart (desktop/Android dynamic plug-in):

```dart
final lib = DynamicLibrary.open('libvani_tinyasr_engine.dylib');
final fn = lib.lookupFunction<Pointer<Void> Function(),
    Pointer<Void> Function()>('vani_tinyasr_engine');
vani.speech.registerEngine(fn().address);
await vani.speech.loadModelWithEngine('tinyasr', '/path/models/tinyasr');
```

The example app auto-registers `libvani_tinyasr_engine.*` from its app-support
directory (or a statically linked `vani_tinyasr_engine` symbol). Its model
picker includes curated TinyASR entries; downloads are multi-file, gzip-aware
and stored under a per-model directory. To run the E2E
`tinyasr engine transcribes and streams` test, place in app support:

- `libvani_tinyasr_engine.{dylib,so}` (desktop)
- `model.tzf` (or another `.tzf`), `silero_vad.onnx`, and optionally
  `tinylid.bin` / `tinypar.tpar`
- `speech16k.wav` (16 kHz mono 16-bit WAV)

## Streaming contract and threading

`tinyasr_session_push` / `tinyasr_session_finish` return JSON event arrays.
The plug-in maps `commit` events to final segment updates, `partial` events to
non-final updates (open + tail words joined with TinyASR's `join` flag), and
ignores `eou`. When `tinypar.tpar` is loaded, live `commit` events still emit
final chunks immediately; TinyASR's `replace` event is ignored once live
finals exist (VaniSpeech streaming is append-only), or emitted once if no live
finals were produced. One-shot `transcribe` uses TinyASR's full-context file
API (`tinyasr_file_*`), concatenating each paragraph-formatted piece.

Thread count uses Apple performance-core count (`hw.perflevel0.physicalcpu`)
with GCD parallel-for, or Android big-core capacity with thread affinity
pinning; other hosts use `hardware_concurrency`. The cap is 4 threads.

## Tests and CI

`scripts/build_tinyasr_plugin.sh` builds `vani_tinyasr_engine_tests` with
always-on focused coverage for JSON event parsing, language selection, model
path resolution (including gzip rejection and optional files), and
commit/partial/replace event mapping. Setting
`TINYASR_TEST_MODEL_DIR=/path/to/model-dir` and
`TINYASR_TEST_SPEECH=/path/to/speech16k.wav` also runs real one-shot and
streaming E2E (including `auto` language detection when `tinylid.bin` is
present). `.github/workflows/tinyasr.yml` builds the plug-in, runs focused
tests, downloads `en-es-it-pt`, VAD, tinylid and tinypar, and runs the
real-model E2E with the checked-in `testdata/speech16k.wav`.
