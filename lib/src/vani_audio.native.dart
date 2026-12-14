import 'package:nitro/nitro.dart';

part 'vani_audio.g.dart';

/// Native audio device I/O: microphone capture and WAV file replay.
///
/// Android: AudioRecord / AudioTrack. iOS/macOS: AVAudioEngine.
/// Windows/Linux: miniaudio (WASAPI / PulseAudio / ALSA; falls back to the
/// null backend when no device exists or NITRO_VANI_NULL_AUDIO=1 is set).
///
/// This module never touches the filesystem for capture — recording to a WAV
/// file is composed in Dart by piping [pcmStream] into [VaniProcessor]'s WAV
/// writer (see the NitroVani facade's startRecording()).
@NitroModule(
  ios: NativeImpl.swift,
  android: NativeImpl.kotlin,
  macos: NativeImpl.swift,
  windows: NativeImpl.cpp,
  linux: NativeImpl.cpp,
)
abstract class VaniAudio extends HybridObject {
  static final VaniAudio instance = _VaniAudioImpl();

  // ── Capture (mic → pcmStream) ──

  /// Starts microphone capture at [sampleRate] Hz (16-bit mono PCM).
  /// Resolves once the device is actually delivering audio; throws when the
  /// device cannot be opened (missing permission, device busy, OS privacy
  /// block on Windows).
  @nitroNativeAsync
  Future<void> startCapture(int sampleRate);

  /// Stops capture. Resolves after the capture thread is joined and the
  /// device is released — once this completes, no more [pcmStream] chunks
  /// will be emitted.
  @nitroNativeAsync
  Future<void> stopCapture();

  /// Pauses chunk emission without releasing the device.
  @nitroFast
  void pauseCapture();

  /// Resumes chunk emission after [pauseCapture].
  @nitroFast
  void resumeCapture();

  /// Live 16-bit mono PCM chunks (zero-copy).
  @NitroStream(backpressure: Backpressure.dropLatest)
  Stream<PcmChunk> get pcmStream;

  // ── Replay (WAV file → speaker + replayStream) ──

  /// Plays a 16-bit PCM WAV file through the default output device while
  /// emitting decoded chunks on [replayStream]. Throws if the file is
  /// missing or not a valid WAV.
  @nitroNativeAsync
  Future<void> startReplay(String filePath);

  /// Stops replay. Resolves after playback resources are released.
  @nitroNativeAsync
  Future<void> stopReplay();

  void pauseReplay();
  void resumeReplay();

  /// Seeks the active replay to [positionMs] (clamped to the file bounds).
  /// No-op when nothing is replaying. Works while paused.
  @nitroNativeAsync
  Future<void> seekReplay(int positionMs);

  /// Playback speed for the active and future replays, clamped to 0.5–2.0.
  /// Android/Apple keep pitch constant (time-stretch); the desktop miniaudio
  /// backend is varispeed (pitch shifts with speed).
  @nitroNativeAsync
  Future<void> setReplaySpeed(double speed);

  /// Replay volume 0.0–1.0 (applies immediately and to future replays).
  void setReplayVolume(double volume);

  /// Available capture devices. [AudioDeviceList.defaultIndex] is -1 when
  /// the default cannot be determined.
  @nitroNativeAsync
  Future<AudioDeviceList> getInputDevices();

  /// Selects the capture device (an id from [getInputDevices]) used by
  /// future [startCapture] calls. Pass an empty string for the system
  /// default. Does not affect a capture already in progress.
  @nitroNativeAsync
  Future<void> setInputDevice(String deviceId);

  /// Best-effort capture processing for future captures: noise suppression,
  /// echo cancellation, automatic gain control. Android maps each flag to
  /// its own effect; Apple enables voice processing when any flag is set;
  /// desktop is a no-op.
  void setCaptureProcessing(
    bool noiseSuppression,
    bool echoCancellation,
    bool autoGain,
  );

  /// Decoded PCM chunks while replaying a file.
  @NitroStream(backpressure: Backpressure.dropLatest)
  Stream<PcmChunk> get replayStream;

  /// Audio session events: interruptions (phone calls), device
  /// connect/disconnect, route changes (headphones unplugged). Use these to
  /// pause capture/replay instead of playing on through them.
  @NitroStream(backpressure: Backpressure.block)
  Stream<AudioSessionEvent> get audioEvents;

  // ── State ──

  bool get isCapturing;
  bool get isReplaying;

  /// Current replay position in milliseconds (0 when not replaying).
  int get replayPositionMs;
}

@HybridEnum()
enum AudioSessionEvent {
  interruptionBegan,
  interruptionEnded,
  deviceConnected,
  deviceDisconnected,
  routeChanged,
}

@hybridRecord
class AudioDeviceList {
  final List<String> ids;
  final List<String> names;
  final int defaultIndex; // index into ids/names, -1 if unknown
  const AudioDeviceList({
    required this.ids,
    required this.names,
    required this.defaultIndex,
  });
}

@HybridStruct(zeroCopy: ['pcmData'])
class PcmChunk {
  PcmChunk({
    required this.pcmData,
    required this.timestampMs,
    required this.sampleRate,
  });

  @ZeroCopy()
  final Uint8List pcmData; // raw 16-bit mono PCM — zero copy
  final int timestampMs; // wall-clock ms
  final int sampleRate;
}
