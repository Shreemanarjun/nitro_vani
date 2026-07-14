# nitro_vani

Cross-platform audio capture, playback, and PCM/WAV processing for Flutter,
built on the [Nitro](https://pub.dev/packages/nitro) FFI bridge (~µs call
overhead, zero-copy PCM streams).

| Platform | Capture / Replay backend | Permission |
|---|---|---|
| Android | `AudioRecord` / `AudioTrack` (Kotlin) | `RECORD_AUDIO` runtime flow |
| iOS | `AVAudioEngine` (Swift) | `AVCaptureDevice` |
| macOS | `AVAudioEngine` (Swift) | `AVCaptureDevice` |
| Windows | miniaudio → WASAPI (C++) | always granted¹ |
| Linux | miniaudio → PulseAudio/ALSA (C++) | always granted¹ |

¹ Desktop has no prompt at this layer; an OS privacy block surfaces as a
`startCapture` error. Machines without audio devices (CI) fall back to
miniaudio's null backend (`NITRO_VANI_NULL_AUDIO=1` forces it).

## Architecture

Three Nitro modules, generated and linked by `nitrogen`:

```
lib/src/
├── vani_permission.native.dart   VaniPermission  — mic permission
├── vani_audio.native.dart        VaniAudio       — capture + replay device I/O
├── vani_processor.native.dart    VaniProcessor   — pure PCM/WAV math,
│                                                   ONE shared C++ impl everywhere
└── nitro_vani_facade.dart        NitroVani       — hand-written convenience facade
```

All `Future` methods are `@nitroNativeAsync`: no Dart isolate hop — the
native side (Kotlin `suspend`, Swift `async`, C++ worker thread) posts the
result straight to a Dart port. PCM chunks cross the bridge zero-copy.

WAV files are written only by the shared C++ writer: capture emits PCM, the
facade pipes `pcmStream` into `VaniProcessor`'s handle-based writer, and
`RecordingSession.stop()` awaits both device shutdown and file finalization.

## Usage

```dart
import 'package:nitro_vani/nitro_vani.dart';

final vani = NitroVani.instance;

// Permission (prompts only when undetermined)
final status = await vani.ensurePermission();

// Record to a WAV file while observing live audio
final session = await vani.startRecording(
  sampleRate: 16000,
  outputFile: '$dir/take1.wav',
);
final sub = vani.audio.pcmStream.listen((chunk) {
  final levels = vani.processor.computeLevels(chunk.pcmData); // C++ RMS/peak
});
final bytesWritten = await session.stop(); // WAV finalized when this returns
await sub.cancel();

// Inspect / read / resample
final info = vani.processor.wavInfo('$dir/take1.wav');
final pcm = vani.processor.wavReadPcm('$dir/take1.wav'); // zero-copy
final pcm8k = vani.processor.resamplePcm16(pcm, 16000, 8000);

// Spectrum + voice-activity detection (shared C++ DSP)
final spectrum = vani.processor.computeSpectrum(pcm, 1024); // 512 magnitudes
final vadFlags = vani.processor.detectSpeech(pcm, 16000, 20, -45.0);

// Replay through the speaker, chunks mirrored on replayStream, with seek
await vani.audio.startReplay('$dir/take1.wav');
await vani.audio.seekReplay(1500);            // jump to 1.5 s
await vani.audio.setReplaySpeed(1.5);         // 1.5× (pitch-preserving on mobile)
final posMs = vani.audio.replayPositionMs;    // live playback position
await vani.audio.stopReplay();

// Transcription (VaniSpeech) — load a model, then transcribe or stream
await vani.speech.loadModel(modelPath);
final transcript = await vani.speech.transcribeFile('$dir/take1.wav', 'auto');
for (final seg in transcript.segments) {
  print('${seg.startMs}–${seg.endMs}ms: ${seg.text}');
}

// Real-time: pipe the capture stream straight into transcription
final sub = vani.transcribeStream(
  vani.audio.pcmStream.map((c) => c.pcmData),
  sampleRate: 16000,
).listen((seg) => print('live: ${seg.text} (final: ${seg.isFinal})'));
await vani.startRecording(sampleRate: 16000);
// … later: await sub.cancel();
```

> **Transcription engine.** `VaniSpeech` ships a swappable engine. The default
> does real VAD-based utterance segmentation with accurate timing; its segment
> *text* is a placeholder. A whisper.cpp (GGML) backend plugs in at
> `transcribeSamples()` in `src/HybridVaniSpeech.cpp` — `loadModel()` would
> load the `.gguf` weights there. The lifecycle, streaming, and record
> marshaling are production-shaped and stay unchanged.

Power users can skip the facade: `VaniPermission.instance`,
`VaniAudio.instance`, and `VaniProcessor.instance` are exported directly.

## Host app requirements

- **Android**: `<uses-permission android:name="android.permission.RECORD_AUDIO"/>`
- **iOS**: `NSMicrophoneUsageDescription` in `Info.plist`
- **macOS**: `NSMicrophoneUsageDescription` **and** the
  `com.apple.security.device.audio-input` entitlement (both Debug and Release)

## Development

Specs live in `lib/src/*.native.dart`. After editing:

```sh
nitrogen generate   # build_runner codegen + auto-link (Dart/Kotlin/Swift/C++)
nitrogen link       # re-wire platform builds only
```

Hand-written native code:

- `android/src/main/kotlin/.../VaniPermissionImpl.kt`, `VaniAudioImpl.kt`
- `ios/Classes/` + `macos/Classes/` (CocoaPods) and
  `ios/nitro_vani/`, `macos/nitro_vani/` (SPM — canonical for Flutter 3.41+;
  keep the impl copies in sync)
- `src/HybridVaniProcessor.cpp` (all platforms),
  `src/HybridVaniAudio.cpp` + `src/HybridVaniPermission.cpp` (desktop),
  `src/third_party/miniaudio.h` (vendored, MIT-0)

## Testing

```sh
# Android / iOS (Patrol: native permission-dialog automation)
cd example && patrol test -t patrol_test/nitro_vani_patrol_test.dart

# macOS / Windows / Linux (and iOS simulator)
cd example && flutter test integration_test/desktop_test.dart -d macos
```

The example app doubles as a live demo: oscilloscope, rolling waveform,
dB meter with peak-hold, and a replay waveform with playback progress — all
fed by `pcmStream`/`replayStream` and the C++ `computeLevels`.
