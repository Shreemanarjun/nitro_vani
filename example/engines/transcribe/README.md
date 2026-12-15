# transcribe.cpp streaming engine plug-in

A standalone VaniSpeech ABI-2 engine backed by
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT,
ggml/GGUF). It supports both one-shot transcription and true token streaming
for streaming-capable GGUF models:

- `moonshine-streaming-small-Q8_0.gguf` — Moonshine Streaming Small (MIT, English)
  <https://huggingface.co/handy-computer/moonshine-streaming-small-gguf>
- `moonshine-streaming-medium-Q8_0.gguf` — Moonshine Streaming Medium (MIT, English)
  <https://huggingface.co/handy-computer/moonshine-streaming-medium-gguf>
- `nemotron-3.5-asr-streaming-0.6b-Q4_K_M.gguf` — Nemotron 3.5 ASR Streaming
  0.6B (OpenMDW-1.1, multilingual) <https://huggingface.co/handy-computer/nemotron-3.5-asr-streaming-0.6b-gguf>

## Build

```sh
scripts/fetch_transcribe_cpp.sh
scripts/build_transcribe_plugin.sh
```

The plug-in is built as a separate shared library with hidden visibility and
only `vani_transcribe_engine` exported, because transcribe.cpp vendors its own
ggml (keeping it separate avoids symbol collisions with the built-in
whisper.cpp ggml). On Apple Silicon Metal is enabled by default (with shaders
embedded in the dylib) so 0.6B streaming models keep up with real-time audio;
override with `VANI_TRANSCRIBE_METAL=0|1` when needed. Output:
`example/engines/build/transcribe-plugin/libvani_transcribe_engine.{dylib,so,dll}`.

## Register

From native code:

```c
#include "vani_speech_engine.h"
const VaniSpeechEngine* vani_transcribe_engine(void);
vani_speech_engine_register(vani_transcribe_engine());
```

From Dart (desktop/Android shared library):

```dart
final lib = DynamicLibrary.open('libvani_transcribe_engine.dylib');
final fn = lib.lookupFunction<Pointer<Void> Function(),
    Pointer<Void> Function()>('vani_transcribe_engine');
vani.speech.registerEngine(fn().address);
await vani.speech.loadModelWithEngine('transcribe', modelPath);
```

The example app checks `getApplicationSupportDirectory()` for
`libvani_transcribe_engine.*` and registers it automatically. Place the
library and the downloaded GGUF files there to try Moonshine/Nemotron in the
model picker. The E2E test `transcribe.cpp engine streams partial text`
verifies real streaming (non-final partials plus final transcript) when those
files are present.

## Streaming contract

`stream_feed` receives mono float32 16 kHz PCM chunks (VaniSpeech resamples).
The plug-in calls `on_update` synchronously during feed/finalize with the
current full transcript hypothesis and `is_final` set on finalize; timestamps
are stream-relative milliseconds.
