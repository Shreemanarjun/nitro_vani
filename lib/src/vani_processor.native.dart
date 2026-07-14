import 'package:nitro/nitro.dart';

part 'vani_processor.g.dart';

/// Pure PCM/WAV math — one shared C++ implementation on every platform.
///
/// No device or OS dependencies: WAV container read/write, level metering,
/// and resampling over raw 16-bit mono PCM buffers. This is the single
/// source of truth for WAV files (native capture code never writes files).
@NitroModule(
  ios: NativeImpl.cpp,
  android: NativeImpl.cpp,
  macos: NativeImpl.cpp,
  windows: NativeImpl.cpp,
  linux: NativeImpl.cpp,
)
abstract class VaniProcessor extends HybridObject {
  static final VaniProcessor instance = _VaniProcessorImpl();

  // ── Streaming WAV writer (handle-based; supports concurrent files) ──

  /// Opens [path] for writing and reserves the 44-byte RIFF header.
  /// Returns a writer handle. Throws on IO error.
  int wavWriterOpen(String path, int sampleRate, int channels);

  /// Appends raw 16-bit PCM to an open writer (buffered write —
  /// microseconds per 20–100 ms chunk).
  void wavWriterAppend(int handle, @zeroCopy Uint8List pcm);

  /// Flushes, patches the RIFF/data sizes, syncs and closes the file.
  /// Resolves with the number of PCM data bytes written.
  @nitroNativeAsync
  Future<int> wavWriterFinalize(int handle);

  /// Closes a writer and deletes the partial file (error paths).
  void wavWriterAbort(int handle);

  // ── WAV reader ──

  /// Parses the WAV header only. Throws on a malformed or missing file.
  WavInfo wavInfo(String path);

  /// Reads the whole PCM payload of a 16-bit WAV file (zero-copy return).
  @zeroCopy
  Uint8List wavReadPcm(String path);

  // ── Analysis / conversion (16-bit mono PCM in) ──

  /// RMS and peak levels of a PCM buffer, normalized to 0.0–1.0.
  LevelInfo computeLevels(@zeroCopy Uint8List pcm);

  /// Linear-interpolation resampler for 16-bit mono PCM.
  @zeroCopy
  Uint8List resamplePcm16(@zeroCopy Uint8List pcm, int fromRate, int toRate);
}

@hybridRecord
class WavInfo {
  final int sampleRate;
  final int channels;
  final int bitsPerSample;
  final int dataBytes;
  final int durationMs;
  const WavInfo({
    required this.sampleRate,
    required this.channels,
    required this.bitsPerSample,
    required this.dataBytes,
    required this.durationMs,
  });
}

@hybridRecord
class LevelInfo {
  final double rms; // 0.0–1.0
  final double peak; // 0.0–1.0
  const LevelInfo({required this.rms, required this.peak});
}
