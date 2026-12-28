# Changelog

## Unreleased

### Added
* TinyASR streaming engine plug-in example (`example/engines/tinyasr/`):
  GPL-3.0-or-later Rust/INT4 ASR with live partial/final updates and
  full-context one-shot transcription, built by `scripts/fetch_tinyasr.sh` /
  `scripts/build_tinyasr_plugin.sh`. Model path accepts a `.tzf` file or a
  directory containing it plus sibling `silero_vad.onnx`; optional
  `tinylid.bin` drives real `auto` spoken-language detection on multilingual
  models, and optional `tinypar.tpar` adds paragraph formatting to one-shot
  file transcription while keeping live commits streaming immediately (late
  `replace` events never duplicate already-emitted finals). Clear errors
  reject compressed `.gz` models.
* TinyASR cross-compilation: Android `.so` + static `.a` per ABI
  (`arm64-v8a`, `armeabi-v7a`, `x86_64`) with headers, iOS device/simulator
  static `vani_tinyasr_engine.xcframework`, Windows `.dll`/staticlib wiring,
  and the header-only `vani_tinyasr_register_engine()` static registration
  helper. Threading uses Apple performance cores + GCD and Android big-core
  affinity.
* Example model picker now supports multi-file models with gzip decompression
  and includes two curated TinyASR models (EN/ES/IT/PT and EN/RU/UK). The
  optional `tinyasr` plug-in is auto-registered.
* Focused TinyASR C++ tests (JSON events, language selection, model paths,
  gzip errors, optional files, event mapping) plus real-model E2E via
  `TINYASR_TEST_MODEL_DIR`/`TINYASR_TEST_SPEECH`; CI workflow
  `.github/workflows/tinyasr.yml` builds the plug-in and runs both with a
  downloaded TinyASR model, VAD, tinylid and tinypar.

## 0.5.0

### Packaging migration
* iOS/macOS are Swift Package Manager only (`ios/nitro_vani/Package.swift`,
  `macos/nitro_vani/Package.swift`); the CocoaPods podspecs were removed.
  Requires Flutter 3.41+ for the nested SPM layout. The example keeps
  CocoaPods only for the Patrol test dependency until Patrol supports SPM.

### Added
* True token streaming: ABI 2 adds optional `stream_begin/feed/finish/free`
  engine callbacks; `VaniSpeech.startLiveTranscription` feeds raw PCM directly
  to streaming engines and emits partial/final segment updates on `liveSegments`
  without VAD re-transcription.
* transcribe.cpp streaming engine plug-in example
  (`example/engines/transcribe/`): Moonshine Streaming Small/Medium (MIT,
  English) and Nemotron 3.5 ASR Streaming 0.6B (OpenMDW-1.1, 32 locales),
  build scripts `scripts/fetch_transcribe_cpp.sh` /
  `scripts/build_transcribe_plugin.sh`, example model picker entries and
  bundled/test coverage.
* Pluggable transcription engines: stable C ABI in `src/vani_speech_engine.h`
  with `vani_speech_engine_register` / `vani_speech_engine_unregister`, Dart
  `registerEngine` / `unregisterEngine` / `loadModelWithEngine` /
  `listEngines` (`availableEngines`) / `activeEngine`. Built-in `reference`
  (always) and `whisper` (when compiled) engines; extension-based engine
  selection for `.tflite`/other models; example mock plug-in + E2E tests.
* Example model picker accepts custom model files (including `.tflite`/`.gguf`/
  `.onnx`, etc.) with auto or explicit engine selection, shows available
  engines and the active engine, and lets users add any model from an HTTP(S)
  URL. Added a pluggable `ModelCatalog` with persisted user-added models,
  failure rollback, and custom-engine preference restore.
* `VaniSpeech.engineForPath(path)` exposes the extension-based engine routing
  used by `loadModel(path)`; the transcribe.cpp plug-in claims `.gguf` so
  Moonshine/Nemotron models load automatically once registered.
* Example app UI overhauled into a responsive production studio shell: new
  theme tokens/typography (accessible light/dark palettes), full-width studio
  header with quick model switcher and live status, three-column/medium/narrow
  layouts, instrument-style live monitor panel, redesigned model library
  bottom sheet with active-model/engine summary, compact permission card,
  scan-friendly library tiles/replay panel, and session-insight tiles.

### Fixes
* `transcribeStream`: a failing `startLiveTranscription` now errors + closes the
  stream (no leaked `liveSegments` listener); every cancel/done path awaits the
  same in-flight flush.
* `RecordingSession.stop()` waits for the PCM stream to go quiet instead of a
  fixed 20 ms before finalizing the WAV.
* `VaniSpeech.unloadModel()` throws while a live session runs; whisper's
  non-speech (empty) segments are dropped everywhere; `transcribePcm` rejects
  `sampleRate <= 0`.
* `VaniProcessor`: per-writer locks (no cross-file I/O contention), 32-bit size
  saturation in `transcodeToWav`/`trimWav`, `wavReadPcm` requires mono.
* Desktop: immortal audio/speech singletons (detached threads can't outlive
  them), chunk pools freed, `deviceDisconnected` on unplug.
* Android: capture effects released on a failed start, >2-channel replay
  rejected, unsigned WAV chunk sizes (no infinite skip loop), `resumeReplay`
  serialized with seeks, concurrent permission requests share one prompt.
* Apple: state flags behind their own locks, observers removed, pools freed,
  seek pre-rolls the full queue, no AVAudio calls on a torn-down session
  (fixed an abort on stop after a seek).
* `startReplay` is WAV-only on every platform (was format-dependent).
* `trimWav` / `transcodeToWav` delete their partial output on failure.
* Example: Stop on the playing recording stops it; picking another recording
  stops and restarts playback; model downloads check the HTTP status; long
  microphone names no longer overflow the device picker.

### Packaging
* One Swift source (`ios/Classes`), symlinked into macOS and both SPM targets.
* macOS `whisper.xcframework` is universal (arm64 + x86_64).
* CocoaPods links the same `whisper.xcframework` as SPM (device builds and
  macOS included); `scripts/build_whisper_apple.sh` replaces the iOS-only script.
* Real podspec / pubspec metadata.

### Tests & CI
* One shared E2E suite for the flutter_test and Patrol runners, plus
  regression tests for each fix and an example-app UI test.
* CI analyzes the root package and checks generated bindings are current.

### Upgrade
- Upgraded to Nitro 1.1.0 (`nitro` / `nitro_generator` / `nitro_annotations` / `nitrogen_cli` 1.1.0) and regenerated all bridges (shared Dart bridge bootstrap, lazy Swift/Kotlin registration, packed-53 instance-id layout).


## 0.4.0

Transcription module, streaming API, and recorder trust polish.

### VaniSpeech (new module — shared C++, all platforms)

On-device transcription with an explicit model lifecycle. The recognition
engine is **swappable**: by default it runs VAD-based utterance segmentation
with accurate per-segment timing and confidence (placeholder text); building
with `-DVANI_WITH_WHISPER=ON` swaps in a real whisper.cpp backend (see the
opt-in section below). The Dart API is identical either way.

* Lifecycle: `loadModel(path)` / `isModelLoaded` / `unloadModel()`.
* One-shot: `transcribeFile(path, language)`, `transcribePcm(pcm, rate, language)`
  → `Transcript` (segments with text/startMs/endMs/confidence/isFinal +
  fullText + durationMs). Both throw until a model is loaded.
* Live: `startLiveTranscription(rate, language)` → `feedAudio(pcm)` →
  `stopLiveTranscription()`, with a `liveSegments` stream (non-final partials,
  final at each utterance boundary) and an `isTranscribing` flag.

### Streaming API

* `NitroVani.transcribeStream(Stream<Uint8List>, sampleRate, language)` — pipe
  any PCM stream (e.g. `audio.pcmStream.map((c) => c.pcmData)` during capture)
  straight into VaniSpeech and receive recognized segments in real time;
  completes and flushes when the source ends or the subscription is cancelled.

### VaniProcessor

* `wavWriterCheckpoint(handle)` — flush + patch RIFF/data sizes mid-write so a
  crash leaves a playable file, without closing the writer.

### Playback

* Seamless replay: buffer refills now ride `.dataConsumed` completions with a
  ~1 s pre-roll queue (late `.dataPlayedBack` callbacks were draining the
  queue → per-second dropouts), position comes from the player's sample clock,
  and the time-pitch unit is bypassed at 1×.

### Real speech-to-text (whisper.cpp, opt-in)

* `VaniSpeech` now has a real whisper.cpp backend behind `-DVANI_WITH_WHISPER=ON`
  (vendored via `scripts/fetch_whisper.sh`; off by default so the plugin stays
  light and tests stay engine-free — a missing vendor dir falls back to the
  reference engine with a warning). `loadModel` loads GGML/GGUF weights,
  `transcribeSamples()` runs `whisper_full` and returns real words.
* **Verified end-to-end on Android AND iOS** (and macOS via a standalone
  harness): guarded tests transcribe `say`-generated speech through the real
  whisper build and assert the recognized words. Android links whisper via the
  NDK CMake (`libvani_speech.so`, ~11 MB, 808 symbols); **iOS links a vendored
  `whisper.xcframework` (device + simulator) through the SPM `VaniSpeechCpp`
  binary target** — real STT confirmed running on the iOS simulator.
* `scripts/build_whisper_ios_sim.sh` builds the iOS xcframework (device + sim
  slices) from the vendored sources.
* Example: Android build pre-enables whisper (`vani.whisper=true`); a
  "Use Whisper tiny (~31 MB)" action downloads `ggml-tiny.en-q5_1` and loads it.
  Startup now prefers a cached whisper model, falling back to the bundled
  reference; the same transcribeFile/transcribeStream APIs then yield real text.
* Speech tests are engine-agnostic: they run full assertions on the reference
  engine and skip gracefully on a whisper build (which rejects the synthetic
  test model).

### Example

* Responsive redesign: a gradient hero header with live status pills (record /
  play / model / library) and a light/dark/auto theme toggle; a single
  scrolling column on phones that becomes an independently-scrolling two-pane
  (capture · library) at ≥ 900 px for tablet and desktop windows.
* Bundled light reference model (`assets/models/vani_reference.model`) loaded
  on startup so transcription works out of the box.
* Live transcript panel over the capture stream, a "Transcribe while
  recording" toggle, and a model-status line.
* New SPM `VaniSpeechCpp` target (relative-path forwarders, per the packaging
  rule from 0.3.0).

### Tests

* 32 Patrol / 33 integration tests — green on Android emulator, macOS, and iOS
  simulator. New oracles: model lifecycle + error paths, utterance-timing
  accuracy, live streaming + flush, `transcribeStream` end-to-end, and the
  crash-safe checkpoint.

## 0.3.0

End-user experience batch — every Tier 1/Tier 2 API from the roadmap, plus
the mel spectrogram from Tier 3.

### VaniPermission
* `openSettings()` — deep-links to the OS page that can fix `deniedForever`
  (app settings on Android/iOS, the Microphone privacy pane on macOS and
  Windows, no-op on Linux).

### VaniAudio
* `setReplaySpeed(0.5–2.0)` — pitch-preserving on Android (PlaybackParams,
  with a verified varispeed fallback where Sonic is unavailable) and Apple
  (AVAudioUnitTimePitch); varispeed on desktop miniaudio.
* `setReplayVolume(0.0–1.0)`.
* `getInputDevices()` / `setInputDevice(id)` — capture-device enumeration and
  selection (AudioManager, AVAudioSession/AVCaptureDevice + CoreAudio UID
  translation on macOS, miniaudio device ids on desktop).
* `audioEvents` stream — interruptions, device connect/disconnect, route
  changes; the example auto-pauses capture/replay on disruptive events.
* `setCaptureProcessing(ns, aec, agc)` — Android per-effect
  (NoiseSuppressor/AEC/AGC), Apple voice-processing mode, desktop no-op.

### VaniProcessor (shared C++)
* `trimWav`, `appendWav` — file editing with header patching and range
  validation.
* `trimSilencePcm`, `normalizePcm` — VAD-based edge trimming and peak
  normalization.
* `computePeaks`, `detectSpeechFile` — streaming file analysis (no
  whole-file load).
* `computeMelSpectrogram` — log-mel frames from the radix-2 FFT (HTK scale),
  the stepping stone to on-device speech models.

### Example / tooling
* Player speed chip, input-device picker, "Open Settings" button, auto-pause
  on audio session events.
* SPM targets now use relative-path *forwarders* for the processor impl and
  generated headers — fixes a vtable-mismatch SIGBUS caused by stale copies
  after regeneration.
* Suites grown to 25 Patrol / 26 integration tests — green on Android
  emulator, macOS, and iOS simulator.

## 0.2.0

Player, DSP, and VAD update.

* **`VaniAudio.seekReplay(positionMs)`** (`@nitroNativeAsync`) and
  **`replayPositionMs`** getter on every platform: Kotlin repositions the
  WAV stream and flushes `AudioTrack`; Swift restarts the scheduleBuffer
  pump at the target frame (session-guarded, works while paused); desktop
  applies the seek inside the miniaudio callback (decoder is not
  thread-safe against reads).
* **`VaniProcessor.computeSpectrum(pcm, fftSize)`** — Hann-windowed radix-2
  FFT in shared C++, returns `Float32List` magnitudes (full-scale sine ≈ 1.0).
* **`VaniProcessor.detectSpeech(pcm, sampleRate, windowMs, thresholdDb)`** —
  energy-threshold VAD with one-window hangover, one flag byte per window.
* Example app: full player UI (tap/drag-to-seek waveform with playback
  cursor, ±5 s skip, play/pause/stop, position/duration readout), realtime
  spectrum analyzer, live oscilloscope, VAD highlighting on both the live
  bars and the replay waveform, dB meter with peak-hold, recording timer.
* Tests: FFT peak-bin oracle, VAD tone/silence separation, and seek-position
  assertions added to both the Patrol and integration suites
  (14 tests total, green on Android/macOS/iOS-sim).

## 0.1.0

Production-grade multi-module rewrite. **Breaking** — the single `NitroVani`
spec is replaced by three Nitro modules plus a hand-written facade.

### Architecture

* Split into three Nitro specs, auto-discovered by `nitrogen generate` /
  `nitrogen link`:
  * **`VaniPermission`** — mic permission (Kotlin / Swift / C++ desktop).
  * **`VaniAudio`** — capture + replay device I/O (Kotlin `AudioRecord`/
    `AudioTrack`, Swift `AVAudioEngine`, miniaudio on Windows/Linux).
  * **`VaniProcessor`** — pure PCM/WAV math in ONE shared C++ implementation
    on every platform (streaming WAV writer, WAV reader, RMS/peak levels,
    linear resampler).
* `NitroVani` is now a plain-Dart facade (`permission` / `audio` /
  `processor`, `ensurePermission()`, `startRecording()` →
  `RecordingSession`); the three spec singletons are also exported.
* All async methods use `@nitroNativeAsync` (zero Dart-isolate hop; native
  posts results via `Dart_PostCObject_DL`). `stopCapture`/`startReplay`/
  `stopReplay` are now awaited — "stopped means stopped".
* WAV files are written exclusively by the shared C++ writer; the facade
  pipes `pcmStream` into it. Native capture code no longer touches files.

### Platforms

* **Windows/Linux**: first real implementation — vendored miniaudio
  (WASAPI / PulseAudio / ALSA) with a null-backend fallback for machines
  without audio devices (`NITRO_VANI_NULL_AUDIO=1`).
* **Android**: removed debug artifacts (emulator sine-tone synth, hidden 4×
  gain), condition-based pause (no busy-wait), `deniedForever` mapping,
  session-guarded replay, `AudioTrack.Builder`.
* **iOS/macOS**: one unified impl for both platforms; capture now really
  converts to the requested sample rate via `AVAudioConverter` (chunks were
  previously mislabeled at hardware rate); replay uses a scheduleBuffer pump
  that emits `replayStream` chunks in lockstep with playback; bounded chunk
  buffer pool (fixes a per-chunk leak); per-module SPM targets
  (`VaniPermissionCpp`/`VaniAudioCpp`/`VaniProcessorCpp`).
* macOS example gained the `com.apple.security.device.audio-input`
  entitlement (mic capture under the sandbox).

### Testing / CI

* Patrol suite (11 tests) covering permission-dialog automation, capture,
  rapid start/stop races, pause/resume, facade record→WAV→verify, processor
  math against analytic oracles, resampling, replay, and stream teardown —
  green on Android emulator; the same suite as plain `integration_test` is
  green on macOS and the iOS simulator.
* Android test orchestrator enabled (required by Patrol's
  one-test-per-app-instance model).
* CI rewritten: Android runs Patrol; iOS/macOS run the integration suite
  (release-build linker check first); new Windows and Linux jobs run against
  the miniaudio null backend.

### Removed

* `add()`/`getGreeting()` template methods, ffigen leftovers
  (`ffigen.yaml`, generated bindings), `plugin_platform_interface`
  dependency, stale template `README`.

## 0.0.1

* Initial single-module prototype (capture, replay, permissions).
