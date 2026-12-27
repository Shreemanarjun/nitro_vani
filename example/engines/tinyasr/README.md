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

## Models

TinyASR loads an uncompressed `.tzf` recognizer and `silero_vad.onnx`; the
optional `tinypar.tpar` paragraph model is not loaded by this plug-in. The
plug-in rejects `.tzf.gz` / `.onnx.gz` with a decompress-first error rather
than silently failing inside TinyASR.

```sh
# From the repo root, download and decompress one model plus the VAD:
MODEL=en-es-it-pt   # or en-ru-uk, hi-mr-ur, zh, ja, ...
mkdir -p models/tinyasr
curl -fL "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/${MODEL}.tzf.gz" \
  | gzip -dc > models/tinyasr/model.tzf
curl -fL "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/silero_vad.onnx.gz" \
  | gzip -dc > models/tinyasr/silero_vad.onnx
```

## Build

```sh
scripts/fetch_tinyasr.sh
scripts/build_tinyasr_plugin.sh
# → example/engines/build/tinyasr-plugin/libvani_tinyasr_engine.{dylib,so}
```

Requires Rust/Cargo (`cargo build --release --features c-api`) and CMake.
The build vendors TinyASR source under `src/third_party/tinyasr/` (ignored);
models stay separate.

## Model path

Pass either the `.tzf` file or a directory containing it:

- `<dir>/model.tzf` or any single `.tzf` file in `<dir>` (a file named
  `model.tzf` wins if several exist)
- `<dir>/silero_vad.onnx` must sit beside the model

The plug-in claims the `.tzf` extension, so after registration
`engineForPath('/path/model.tzf')` and `loadModel('/path/model.tzf')` route to
`tinyasr`. TinyASR recognizes exactly one language per session: pass the
model's language code (e.g. `en`, `es`, `ru`); `auto` or an empty language
uses the model's first language. A region tag such as `en-US` falls back to
`en` when the model has `en`.

## Register

From native code:

```c
#include "vani_speech_engine.h"
const VaniSpeechEngine* vani_tinyasr_engine(void);
vani_speech_engine_register(vani_tinyasr_engine());
```

From Dart (desktop dynamic plug-in):

```dart
final lib = DynamicLibrary.open('libvani_tinyasr_engine.dylib');
final fn = lib.lookupFunction<Pointer<Void> Function(),
    Pointer<Void> Function()>('vani_tinyasr_engine');
vani.speech.registerEngine(fn().address);
await vani.speech.loadModelWithEngine('tinyasr', '/path/models/tinyasr');
```

The example app auto-registers `libvani_tinyasr_engine.*` from its app-support
directory (or a statically linked `vani_tinyasr_engine` symbol). To run the
E2E `tinyasr engine transcribes and streams` test, place in app support:

- `libvani_tinyasr_engine.{dylib,so}` (desktop)
- `model.tzf` (or another `.tzf`)
- `silero_vad.onnx`
- `speech16k.wav` (16 kHz mono 16-bit WAV)

## Streaming contract

`tinyasr_session_push` / `tinyasr_session_finish` return JSON event arrays.
The plug-in maps `commit` events to final segment updates, `partial` events to
non-final updates (open + tail words joined with TinyASR's `join` flag), and
ignores `eou`. One-shot `transcribe` uses TinyASR's full-context file API
(`tinyasr_file_*`) and concatenates each returned piece. The plug-in uses up
to 4 TinyASR worker threads (capped by host CPUs).
