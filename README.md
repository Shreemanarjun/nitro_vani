# nitro_vani

Cross-platform audio **capture, playback, PCM and WAV processing, and on-device
transcription** for Flutter and DartNative, built on the [Nitro](https://pub.dev/packages/nitro)
FFI bridge (~µs call overhead, zero-copy PCM streams).

| Platform | Capture and Playback | Permission | Processing & Speech |
|---|---|---|---|
| Android | `AudioRecord` and `AudioTrack` (Kotlin) | `RECORD_AUDIO` runtime flow | shared C++ |
| iOS | `AVAudioEngine` (Swift) | `AVCaptureDevice` | shared C++ |
| macOS | `AVAudioEngine` (Swift) | `AVCaptureDevice` | shared C++ |
| Windows | miniaudio → WASAPI (C++) | always granted¹ | shared C++ |
| Linux | miniaudio → PulseAudio/ALSA (C++) | always granted¹ | shared C++ |

¹ Desktop has no OS prompt at this layer; a privacy block surfaces as a
`startCapture` error. Machines with no audio device (CI) use miniaudio's null
backend (`NITRO_VANI_NULL_AUDIO=1`).

---

## Architecture

Four Nitro modules, generated and linked by `nitrogen`, plus a plain-Dart
facade:

```
lib/src/
├── vani_permission.native.dart   VaniPermission  : microphone permission
├── vani_audio.native.dart        VaniAudio       : capture + playback device I/O
├── vani_processor.native.dart    VaniProcessor   : pure PCM/WAV math (one shared C++ impl)
├── vani_speech.native.dart       VaniSpeech      : on-device transcription
└── nitro_vani_facade.dart        NitroVani       : convenience facade (+ transcribeStream)
```

- Every `Future`-returning method is `@nitroNativeAsync`, no Dart-isolate hop;
  native (Kotlin `suspend` and Swift `async` and C++ worker) posts the result
  straight to a Dart port.
- PCM crosses the bridge **zero-copy** (`PcmChunk.pcmData`).
- `VaniProcessor` and `VaniSpeech` are one shared C++ implementation on every
  platform; capture/playback and permission are native per platform.

---

## Install

```yaml
dependencies:
  nitro_vani: ^0.5.0
```

iOS and macOS use **Swift Package Manager** (`ios/nitro_vani/Package.swift` and
`macos/nitro_vani/Package.swift`). CocoaPods packaging has been removed; apps
need Flutter 3.41+ for the nested SPM layout.

```dart
import 'package:nitro_vani/nitro_vani.dart';
final vani = NitroVani.instance;
```

### DartNative

The package core is pure Dart and resolves without the Flutter SDK. It has no
`package:flutter` imports and no `dart:ui` imports, so the same spec and facade
run under DartNative. Add the DartNative runtime packages, Nitro, and the
plugin:

```yaml
dependencies:
  dartnative: ^1.0.0
  dartnative_ios: ^1.0.0
  dartnative_android: ^1.0.0
  nitro: ^1.1.0
  nitro_vani: ^0.5.0
```

```dart
import 'package:dartnative/dartnative.dart';
import 'package:nitro_vani/nitro_vani.dart';

void main() {
  DartNativePluginRegistrant.registerAll();
  final vani = NitroVani.instance;
  runApp(MyApp(vani: vani));
}
```

DartNative supports Android and iOS. The macOS, Windows, and Linux backends
are for Flutter builds only.

On Apple platforms, `VaniPermissionImpl` and `VaniAudioImpl` are `@objc`
classes that adopt `VaniPermissionImplementationProvider` and
`VaniAudioImplementationProvider`. The generated Nitro registries discover
and register them on first use, so no Flutter plugin registrar or plugin entry
class is needed. The shared C++ processor and speech implementations
auto-register when the Swift Package Manager targets load.

On Android, `NitroVaniPlugin` implements only `FlutterPlugin`. It loads the
native libraries, registers the generated permission and audio factories with
the application context, and tracks the foreground host Activity with
`Application.ActivityLifecycleCallbacks` so the generated bridge exposes it to
implementations. The microphone runtime permission prompt runs in a
transparent helper Activity owned by the plugin, `PermissionRequestActivity`.
Pending request state is persisted in SharedPreferences before the helper
starts, and results return through the helper's own permission callback, so no
host Activity plugin callbacks or `ActivityAware` support are required.

DartNative limitations:

- Only Android and iOS are supported. Desktop implementations remain Flutter
  only.
- iOS and Android still need the host app microphone configuration described
  below: `RECORD_AUDIO` on Android and `NSMicrophoneUsageDescription` in
  `Info.plist` on iOS.
- Real whisper speech-to-text on iOS is linked from the vendored
  `whisper.xcframework` with device arm64 plus simulator arm64 and x86_64
  slices. On Android, whisper stays opt-in through the
  `-Pvani.whisper=true` Gradle property. A DartNative Android build that does
  not pass that property uses the built-in reference VAD engine.
- The example app is a Flutter app and is not a DartNative UI sample.

---

## Configuration

### Host-app permissions (required for capture)

- **Android**, `android/app/src/main/AndroidManifest.xml`:
  ```xml
  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
  ```
- **iOS**, `ios/Runner/Info.plist`:
  ```xml
  <key>NSMicrophoneUsageDescription</key>
  <string>… why your app records …</string>
  ```
- **macOS**, `Info.plist` (same `NSMicrophoneUsageDescription`) **and** both
  entitlement files (`Runner/DebugProfile.entitlements`, `Release.entitlements`):
  ```xml
  <key>com.apple.security.device.audio-input</key><true/>
  ```
- **Windows and Linux**, no manifest entries; on Windows a privacy block surfaces
  as a `startCapture` error.

### Audio format

Capture is **16-bit mono PCM** at the sample rate you pass to `startCapture` /
`startRecording` (Apple converts the hardware rate down for you). Common rates:
`8000`, `16000` (default, ideal for speech/ASR), `44100`, `48000`.

### Real speech-to-text (whisper.cpp)

Off by default (the plugin stays light). See **[Transcription](#transcription-vanispeech)**
for the per-platform enable steps.

### Environment flags

| Flag | Effect |
|---|---|
| `NITRO_VANI_NULL_AUDIO=1` | Desktop miniaudio uses the null backend (silent capture and swallowed playback), for CI/headless. |

---

## Quick start

```dart
final vani = NitroVani.instance;

// Permission, prompts only when undetermined, never twice.
final status = await vani.ensurePermission();          // MicPermissionStatus

// Record to a WAV while observing live audio.
final session = await vani.startRecording(sampleRate: 16000, outputFile: path);
final sub = vani.audio.pcmStream.listen((chunk) {
  final levels = vani.processor.computeLevels(chunk.pcmData);  // C++ RMS/peak
});
final bytesWritten = await session.stop();             // WAV finalized here
await sub.cancel();

// Play back with seek + speed.
await vani.audio.startReplay(path);
await vani.audio.seekReplay(1500);                      // jump to 1.5 s
await vani.audio.setReplaySpeed(1.5);                   // pitch-preserving on mobile
await vani.audio.stopReplay();
```

---

## API reference

### `NitroVani` (facade, `NitroVani.instance`)

| Member | Description |
|---|---|
| `permission` and `audio` and `processor` and `speech` | the four module singletons |
| `Future<MicPermissionStatus> ensurePermission()` | check, and prompt only if undetermined |
| `Future<RecordingSession> startRecording({int sampleRate = 16000, String? outputFile})` | start capture; pipes `pcmStream` into the C++ WAV writer when `outputFile` is set |
| `Stream<TranscriptSegment> transcribeStream(Stream<Uint8List> source, {int sampleRate = 16000, String language = 'auto'})` | feed any PCM stream into `VaniSpeech`, yield live segments; cancelling awaits the final flush |
| `Future<Transcript> transcribeAudioFile(String path, {String language = 'auto', int sampleRate = 16000})` | transcribe WAV and MP3 and FLAC (non-WAV is decoded via `transcodeToWav` first) |

`RecordingSession`: `String? outputFile`, `Future<int> stop()` (awaits device
shutdown + WAV finalize, returns bytes written), `Future<void> abort()` (discard
partial file).

### `VaniPermission` (`vani.permission`)

| Member | Kind |
|---|---|
| `Future<MicPermissionStatus> checkPermission()` | async |
| `Future<MicPermissionStatus> requestPermission()` | async (shows OS prompt) |
| `MicPermissionStatus get currentPermissionStatus` | sync snapshot |
| `Stream<MicPermissionStatus> get permissionStream` | changes mid-session |
| `Future<void> openSettings()` | deep-link to the OS mic settings |

`enum MicPermissionStatus { granted, denied, deniedForever, restricted, notDetermined }`

### `VaniAudio` (`vani.audio`)

| Member | Kind |
|---|---|
| `Future<void> startCapture(int sampleRate)` and `Future<void> stopCapture()` | async |
| `void pauseCapture()` and `void resumeCapture()` | sync |
| `Stream<PcmChunk> get pcmStream` | live 16-bit mono PCM (zero-copy) |
| `Future<void> startReplay(String filePath)` and `Future<void> stopReplay()` | async, 16-bit PCM **WAV only** on every platform (use `transcodeToWav` for MP3/FLAC); Android also requires mono/stereo |
| `void pauseReplay()` and `void resumeReplay()` | sync |
| `Future<void> seekReplay(int positionMs)` | async (works while paused) |
| `Future<void> setReplaySpeed(double speed)` | 0.5–2.0, pitch-preserving on mobile |
| `void setReplayVolume(double volume)` | 0.0–1.0 |
| `Stream<PcmChunk> get replayStream` | decoded chunks during playback |
| `Future<AudioDeviceList> getInputDevices()` and `Future<void> setInputDevice(String id)` | enumerate and select mic (`''` = default) |
| `void setCaptureProcessing(bool noiseSuppression, bool echoCancellation, bool autoGain)` | best-effort mic DSP |
| `Stream<AudioSessionEvent> get audioEvents` | interruptions and device and route changes (Windows/Linux report `deviceDisconnected` on unplug but not `deviceConnected`, miniaudio has no hot-plug event) |
| `bool get isCapturing` · `bool get isReplaying` · `int get replayPositionMs` | state |

`PcmChunk { Uint8List pcmData; int timestampMs; int sampleRate; }`
`AudioDeviceList { List<String> ids; List<String> names; int defaultIndex; }`
`enum AudioSessionEvent { interruptionBegan, interruptionEnded, deviceConnected, deviceDisconnected, routeChanged }`

### `VaniProcessor` (`vani.processor`), shared C++, no device/OS deps

| Member | Description |
|---|---|
| `int wavWriterOpen(String path, int sampleRate, int channels)` | open a streaming WAV writer → handle |
| `void wavWriterAppend(int handle, Uint8List pcm)` | append raw PCM (buffered) |
| `int wavWriterCheckpoint(int handle)` | flush + patch header mid-write (crash-safe) → bytes |
| `Future<int> wavWriterFinalize(int handle)` | flush, patch sizes, fsync, close → bytes |
| `void wavWriterAbort(int handle)` | close + delete partial file |
| `WavInfo wavInfo(String path)` | parse header (throws on malformed) |
| `Uint8List wavReadPcm(String path)` | whole PCM payload of a **mono** 16-bit WAV (zero-copy; throws otherwise) |
| `LevelInfo computeLevels(Uint8List pcm)` | RMS + peak, 0.0–1.0 |
| `Uint8List resamplePcm16(Uint8List pcm, int fromRate, int toRate)` | linear resample |
| `Float32List computeSpectrum(Uint8List pcm, int fftSize)` | Hann-windowed FFT magnitudes (power-of-two 64–8192) |
| `Uint8List detectSpeech(Uint8List pcm, int sampleRate, int windowMs, double thresholdDb)` | 1 byte/window energy VAD |
| `Float32List computeMelSpectrogram(Uint8List pcm, int sampleRate, int fftSize, int hopSize, int melBands)` | log-mel frames |
| `Future<int> trimWav(String inPath, int startMs, int endMs, String outPath)` | copy a range → new file |
| `Future<int> appendWav(String dstPath, String srcPath)` | concatenate matching WAVs |
| `Uint8List trimSilencePcm(Uint8List pcm, int sampleRate, int windowMs, double thresholdDb)` | drop leading/trailing silence |
| `Uint8List normalizePcm(Uint8List pcm, double targetPeakDb)` | peak-normalize (e.g. `-1.0`) |
| `Float32List computePeaks(String path, int buckets)` | streamed file envelope (no full load) |
| `Uint8List detectSpeechFile(String path, int windowMs, double thresholdDb)` | file variant of `detectSpeech` |
| `AudioInfo getAudioInfo(String path)` | header info for WAV and MP3 and FLAC (native layout) |
| `Future<int> transcodeToWav(String inPath, String outPath, int sampleRate)` | decode any supported format → 16-bit mono WAV, returns frames |

`WavInfo { int sampleRate, channels, bitsPerSample, dataBytes, durationMs; }`
`LevelInfo { double rms, peak; }`

### `VaniSpeech` (`vani.speech`)

| Member | Description |
|---|---|
| `List<String> get availableEngines` | registered engine names (built-ins + plug-ins) |
| `String get activeEngine` | engine backing the loaded model, or `''` |
| `String engineForPath(String path)` | engine `loadModel` will pick for a file path (by registered extension, else default) |
| `bool registerEngine(int engineAddress)` | register an external `VaniSpeechEngine` struct pointer |
| `bool unregisterEngine(String engineName)` | remove an external engine (unload its model first) |
| `Future<bool> loadModel(String modelPath)` | load the model using the engine claiming its extension, else the default (`whisper` if built in, else `reference`) |
| `Future<bool> loadModelWithEngine(String engineName, String modelPath)` | load with an explicitly chosen engine |
| `bool get isModelLoaded` · `void unloadModel()` | lifecycle (`unloadModel` throws while a live session runs) |
| `Future<Transcript> transcribeFile(String path, String language)` | one-shot from a WAV |
| `Future<Transcript> transcribePcm(Uint8List pcm, int sampleRate, String language)` | one-shot from a buffer |
| `void startLiveTranscription(int sampleRate, String language)` | begin a live session |
| `void feedAudio(Uint8List pcm)` | push a chunk into the live session |
| `Future<Transcript> stopLiveTranscription()` | end + flush → full transcript |
| `bool get isTranscribing` | state |
| `Stream<TranscriptSegment> get liveSegments` | partials (non-final) + finals |

`TranscriptSegment { String text; int startMs, endMs; double confidence; bool isFinal; int inferenceMs; }`
(`inferenceMs` = engine time spent on the segment; whisper drops non-speech, so
segments never carry empty text)
`Transcript { String fullText; List<TranscriptSegment> segments; int durationMs; }`

Transcription methods throw until a model is loaded. `language` is an ISO code
(e.g. `'en'`) or `'auto'`.

---

## Transcription (VaniSpeech)

`VaniSpeech` ships a **pluggable engine** architecture. Built-in engines are
`reference` (real VAD-based utterance segmentation and timing; placeholder
text, available in every build) and `whisper` (whisper.cpp, when compiled in).
Any other runtime, LiteRT/TFLite, ONNX Runtime, sherpa, Vosk, a cloud
client, plugs in through a small stable C ABI; the Dart API is identical
either way.

**Per-platform wiring** (all verified transcribing `say`-generated speech -
"the quick brown fox …"):

| Platform | How whisper links | Status |
|---|---|---|
| **iOS** | Vendored `ios/nitro_vani/whisper.xcframework` (device + sim), linked by SPM (`binaryTarget`). Rebuild with `scripts/build_whisper_apple.sh ios`. | ✅ verified on the simulator |
| **Android** | NDK CMake `-DVANI_WITH_WHISPER=ON` via `-Pvani.whisper=true` (set in `example/android/gradle.properties`). | ✅ verified on the emulator |
| **macOS** | Vendored `macos/nitro_vani/whisper.xcframework` (universal arm64 + x86_64), linked by SPM (`binaryTarget`). Rebuild with `scripts/build_whisper_apple.sh macos`. | ✅ whisper by default |
| **Windows and Linux** | CMake `-DVANI_WITH_WHISPER=ON`; falls back to the reference engine (with a warning) if whisper isn't vendored. | reference by default |

Enable, once: `scripts/fetch_whisper.sh` (vendor sources), then the per-platform
step above, then load a model (any whisper GGML/GGUF, e.g. `ggml-tiny.en-q5_1.bin`
~31 MB from <https://huggingface.co/ggerganov/whisper.cpp>). The example's
**"Use Whisper tiny (~31 MB)"** button downloads and loads it for you.

```dart
await vani.speech.loadModel(modelPath);
final t = await vani.speech.transcribeFile(wavPath, 'en');
for (final s in t.segments) print('${s.startMs}–${s.endMs}ms: ${s.text}');

// Real-time: pipe the capture stream straight into transcription.
final sub = vani.transcribeStream(
  vani.audio.pcmStream.map((c) => c.pcmData), sampleRate: 16000,
).listen((seg) => print('${seg.isFinal ? "final" : "partial"}: ${seg.text}'));
await vani.startRecording(sampleRate: 16000);
```

### Custom engines (LiteRT, ONNX, transcribe.cpp, …)

External engines implement the ABI in [`src/vani_speech_engine.h`](src/vani_speech_engine.h):
`load(path, &error)`, `unload(model)`, `transcribe(model, pcm16k, count, language)`
and `free_text(text)`. VaniSpeech still owns VAD segmentation, timing, live
streaming, threading and Dart marshaling; the engine only turns one utterance
of 16 kHz mono float32 audio into text.

**True token streaming (ABI 2):** an engine may also provide
`stream_begin/stream_feed/stream_finish/stream_free`. When all four are set,
`startLiveTranscription` bypasses VAD re-transcription and feeds 16 kHz PCM
chunks directly to the engine; the engine calls its update callback with
partial (`is_final=0`) and committed (`is_final=1`) segment text, which
VaniSpeech emits on `liveSegments` as they arrive. Engines without streaming
callbacks keep the VAD-based live path.

```c
// my_litert_engine.c, compile into your app or a separate shared library.
#include "vani_speech_engine.h"
static void* load(const char* path, char** error) { /* init LiteRT model */ }
static void unload(void* m) { /* release */ }
static char* transcribe(void* m, const float* pcm, size_t n, const char* lang) {
  /* run model, return malloc'd UTF-8 text (NULL/"" = no speech) */
}
static void free_text(char* t) { free(t); }
VANI_ENGINE_EXPORT const VaniSpeechEngine* my_litert_engine(void) {
  static const VaniSpeechEngine e = {VANI_SPEECH_ENGINE_ABI, "litert",
      ".tflite,.lite", load, unload, transcribe, free_text};
  return &e;
}
```

Register natively (recommended for statically linked plugins, including iOS)
by calling `vani_speech_engine_register(my_litert_engine())` before Dart runs,
or from Dart for a separate shared library (desktop and Android):

```dart
import 'dart:ffi';
final lib = DynamicLibrary.open('libmy_litert_engine.so');
final fn = lib.lookupFunction<Pointer<Void> Function(),
    Pointer<Void> Function()>('my_litert_engine');
vani.speech.registerEngine(fn().address);
print(vani.speech.availableEngines);        // [reference, whisper, litert]
await vani.speech.loadModel('/models/whisper-tiny.tflite'); // picked by .tflite
// or force one: await vani.speech.loadModelWithEngine('litert', path);
```

`example/engines/vani_mock_engine.c` is a complete minimal template that the
E2E suite compiles, registers and drives (including ABI-2 streaming). A
later-registered engine claiming an extension (e.g. `.tflite`) wins over
built-ins; unknown extensions fall back to the default engine.

### True streaming with Moonshine and Nemotron (transcribe.cpp plug-in)

The example includes a complete ABI-2 streaming engine plug-in backed by
[`transcribe.cpp`](https://github.com/handy-computer/transcribe.cpp) (MIT,
ggml/GGUF):

- **Moonshine Streaming Small and Medium**, MIT, English, true token streaming
  (`moonshine-streaming-small-Q8_0.gguf` ~199 MB, `moonshine-streaming-medium-Q8_0.gguf` ~296 MB).
- **Nemotron 3.5 ASR Streaming 0.6B**, OpenMDW-1.1, 32 language-locales,
  true streaming with token timestamps (`nemotron-3.5-asr-streaming-0.6b-Q4_K_M.gguf` ~496 MB).

```sh
scripts/fetch_transcribe_cpp.sh
scripts/build_transcribe_plugin.sh
# → example/engines/build/transcribe-plugin/libvani_transcribe_engine.{dylib,so,dll}
```

The plug-in is a separate shared library so its vendored ggml cannot collide
with the built-in whisper.cpp ggml. Register it with
`vani.speech.registerEngine(addr)` from the exported `vani_transcribe_engine`
symbol or `vani_speech_engine_register()` natively, then select models with
`loadModelWithEngine('transcribe', modelPath)`. The plug-in claims `.gguf`, so
after registration `loadModel(modelPath)` and `engineForPath(modelPath)` route
GGUF models to `transcribe` automatically. The example app auto-loads the
plug-in from its app-support directory and offers Moonshine Small/Medium and
Nemotron in the model picker. The E2E suite exercises real Moonshine
Small/Medium and Nemotron streams when the plug-in and GGUF files are present
in app support.

The example model list is also pluggable via `ModelCatalog` in
`example/lib/model_catalog.dart` (`registerModel` and `unregisterModel` on
`VaniController`). Users can add any downloadable model through **Add model
from URL…** (with auto or explicit engine selection), load a local custom
model file with an explicit engine, and delete user-added models; additions
are persisted in app support and restored on launch.

### TinyASR multilingual INT4 engine (TinyASR plug-in)

The example also includes an optional ABI-2 streaming engine backed by
[TinyASR](https://github.com/dkaraush/tinyasr) (GPL-3.0-or-later): quantized
INT4 models (~29–38 MiB gzipped) for 75 languages with live streaming,
second-pass full-context file transcription, Silero VAD and end-of-turn
detection. See [`example/engines/tinyasr/README.md`](example/engines/tinyasr/README.md)
for the license note, model download/decompress commands and registration.

```sh
scripts/fetch_tinyasr.sh
scripts/build_tinyasr_plugin.sh            # host shared lib + focused tests
scripts/build_tinyasr_plugin.sh android    # Android .so + .a (+ headers)
scripts/build_tinyasr_plugin.sh ios        # iOS static xcframework
```

Pass a `.tzf` model file (or a directory containing it) whose sibling
`silero_vad.onnx` holds the VAD. Optional sibling files enable extra features:
`tinylid.bin` detects the spoken language for `language == "auto"` when a model
has multiple languages, and `tinypar.tpar` adds paragraph/line-break
formatting. `loadModelWithEngine('tinyasr', path)` or `loadModel(path)` after
registration routes `.tzf` to the plug-in. The example model picker includes
curated TinyASR models with multi-file gzip downloading; the app auto-registers
the plug-in from app support and the E2E suite exercises real TinyASR
transcription/streaming when the assets are provisioned. Static Android/iOS
builds use the header-only `vani_tinyasr_register_engine()` helper in
`example/engines/tinyasr/vani_tinyasr_engine.h`. `.github/workflows/tinyasr.yml`
builds the plug-in and runs focused plus real-model E2E tests.

---

## Example app

`example/` is a production-style studio demo and test bed: responsive
three-column and two-column and phone layouts, accessible light/dark themes with a
full-width header, quick model library sheet, live status and session
telemetry, oscilloscope, spectrum analyzer, VAD-tinted waveforms, dB meter,
scrubbable replay (tap-to-seek, ±5 s, speed), device picker, and a live
markdown transcript workspace. It bundles a tiny reference model so
transcription works out of the box, and supports adding any compatible model
from a URL or local file.

---

## Development

Specs live in `lib/src/*.native.dart`. After editing:

```sh
nitrogen generate   # build_runner codegen + auto-link (Dart/Kotlin/Swift/C++)
nitrogen link       # re-wire platform builds only
```

Hand-written native code: `android/src/main/kotlin/.../Vani*Impl.kt`,
`android/src/main/kotlin/.../PermissionRequestActivity.kt`,
`ios/Classes/Vani*Impl.swift` (the single Apple source, `macos/Classes/` and
both SPM `Sources/NitroVani/` dirs symlink to it), `src/HybridVani*.cpp`
(shared C++), `src/third_party/miniaudio.h` (vendored).

Apple implementations register themselves through the generated
`VaniPermissionImplementationProvider` and `VaniAudioImplementationProvider`
protocols, so there is no Swift Flutter plugin entry class. Android registers
the generated factories from a `FlutterPlugin` only entry class and runs the
microphone permission prompt in the transparent `PermissionRequestActivity`
helper.

## Testing

The core package has pure Dart tests that run under `dart test` and
`flutter test`:

```sh
dart format lib test
flutter analyze
dart test
```

One end-to-end suite, `example/integration_test/vani_suite.dart`, runs under
both runners against the real native plugin; `integration_test/app_test.dart`
drives the example UI. Whisper tests run when `MODEL_PATH` and `SPEECH_PATH` are
passed via `--dart-define` (or `ggml-tiny.en-q5_1.bin` and `speech16k.wav` sit in
the app support dir) and skip otherwise.

```sh
# Android and iOS (Patrol, native permission-dialog automation)
cd example && patrol test -t patrol_test/nitro_vani_patrol_test.dart

# macOS and Windows and Linux (and iOS simulator)
cd example && flutter test integration_test/desktop_test.dart integration_test/app_test.dart -d macos
```

Green on Android (whisper), iOS simulator (whisper), and macOS (whisper). Real transcription is verified by tests that transcribe generated
speech and assert the recognized words.

## License

MIT. See [LICENSE](LICENSE).
