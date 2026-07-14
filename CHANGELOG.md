# Changelog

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
