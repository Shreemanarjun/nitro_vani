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

  /// Flushes buffered PCM and patches the RIFF/data sizes on disk *without*
  /// closing the writer — call periodically so a crash leaves a playable
  /// file. Returns bytes written so far.
  int wavWriterCheckpoint(int handle);

  // ── WAV reader ──

  /// Parses the WAV header only. Throws on a malformed or missing file.
  WavInfo wavInfo(String path);

  /// Reads the whole PCM payload of a 16-bit mono WAV file (zero-copy
  /// return). Throws for other layouts — the DSP functions expect mono.
  @zeroCopy
  Uint8List wavReadPcm(String path);

  // ── Analysis / conversion (16-bit mono PCM in) ──

  /// RMS and peak levels of a PCM buffer, normalized to 0.0–1.0.
  @nitroFast
  LevelInfo computeLevels(@zeroCopy Uint8List pcm);

  /// Linear-interpolation resampler for 16-bit mono PCM.
  @zeroCopy
  Uint8List resamplePcm16(@zeroCopy Uint8List pcm, int fromRate, int toRate);

  /// Magnitude spectrum of the last [fftSize] samples of [pcm]
  /// (Hann-windowed radix-2 FFT). Returns fftSize/2 magnitudes normalized so
  /// a full-scale sine reads ~1.0. [fftSize] must be a power of two 64–8192.
  @zeroCopy
  Float32List computeSpectrum(@zeroCopy Uint8List pcm, int fftSize);

  /// Energy-threshold voice-activity detection: one byte per [windowMs]
  /// window of [pcm] — 1 when the window RMS exceeds [thresholdDb]
  /// (dBFS, e.g. -45.0), with a one-window hangover to bridge short gaps.
  @zeroCopy
  Uint8List detectSpeech(
    @zeroCopy Uint8List pcm,
    int sampleRate,
    int windowMs,
    double thresholdDb,
  );

  // ── File editing ──

  /// Copies the [startMs, endMs) range of a 16-bit PCM WAV into [outPath].
  /// Resolves with the number of PCM data bytes written.
  @nitroNativeAsync
  Future<int> trimWav(String inPath, int startMs, int endMs, String outPath);

  /// Appends [srcPath]'s PCM onto [dstPath] (sample rate/channels must
  /// match). Resolves with [dstPath]'s new PCM data byte count.
  @nitroNativeAsync
  Future<int> appendWav(String dstPath, String srcPath);

  // ── Buffer editing ──

  /// Removes leading and trailing silence (windows below [thresholdDb])
  /// from 16-bit mono PCM. Returns the trimmed copy.
  @zeroCopy
  Uint8List trimSilencePcm(
    @zeroCopy Uint8List pcm,
    int sampleRate,
    int windowMs,
    double thresholdDb,
  );

  /// Peak-normalizes 16-bit PCM so the loudest sample sits at
  /// [targetPeakDb] dBFS (e.g. -1.0). Only ever amplifies up to the target;
  /// already-louder audio is attenuated to it. Silence is returned as-is.
  @zeroCopy
  Uint8List normalizePcm(@zeroCopy Uint8List pcm, double targetPeakDb);

  // ── File analysis (streaming — no whole-file load) ──

  /// Peak envelope of a WAV file: [buckets] values 0.0–1.0, read in
  /// windows so hour-long files don't need a full-buffer load.
  @zeroCopy
  Float32List computePeaks(String path, int buckets);

  /// File variant of [detectSpeech]: one byte per [windowMs] window.
  @zeroCopy
  Uint8List detectSpeechFile(String path, int windowMs, double thresholdDb);

  /// Log-mel spectrogram of 16-bit mono PCM: row-major
  /// frames × [melBands] Float32 values (natural log of mel energy, floored
  /// at -10). Frame count = 1 + (samples - fftSize) / hopSize.
  @zeroCopy
  Float32List computeMelSpectrogram(
    @zeroCopy Uint8List pcm,
    int sampleRate,
    int fftSize,
    int hopSize,
    int melBands,
  );

  // ── Any-format decode (WAV / MP3 / FLAC / OGG via miniaudio) ──

  /// Reads format/duration metadata from any supported audio file
  /// (WAV, MP3, FLAC, OGG). Throws if the file can't be opened or the format
  /// isn't recognized.
  AudioInfo getAudioInfo(String path);

  /// Decodes any supported audio file into a 16-bit mono PCM WAV at
  /// [sampleRate], written to [outPath]. Resolves with the number of PCM
  /// frames written. Lets non-WAV files be replayed or transcribed by the
  /// rest of the WAV-based pipeline.
  @nitroNativeAsync
  Future<int> transcodeToWav(String inPath, String outPath, int sampleRate);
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

@hybridRecord
class AudioInfo {
  final int sampleRate;
  final int channels;
  final int durationMs;
  final int totalFrames;
  final String format; // "wav" | "mp3" | "flac" | "ogg" | "unknown"
  const AudioInfo({
    required this.sampleRate,
    required this.channels,
    required this.durationMs,
    required this.totalFrames,
    required this.format,
  });
}
