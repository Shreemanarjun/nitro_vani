import 'package:nitro/nitro.dart';

part 'vani_speech.g.dart';

/// On-device speech transcription with an explicit model lifecycle
/// (load → transcribe / live → dispose), implemented in shared C++ on every
/// platform.
///
/// The recognition **engine** is swappable. The shipped reference engine does
/// real VAD-based utterance segmentation with accurate word/segment timing;
/// its [TranscriptSegment.text] is a placeholder pending a real acoustic
/// model. A whisper.cpp (GGML) backend plugs in at the documented seam in
/// `src/HybridVaniSpeech.cpp` (`transcribeSamples`) — [loadModel] would load
/// the `.gguf` weights there.
@NitroModule(
  ios: NativeImpl.cpp,
  android: NativeImpl.cpp,
  macos: NativeImpl.cpp,
  windows: NativeImpl.cpp,
  linux: NativeImpl.cpp,
)
abstract class VaniSpeech extends HybridObject {
  static final VaniSpeech instance = _VaniSpeechImpl();

  // ── Model lifecycle ──

  /// Loads the transcription model from [modelPath] (the reference engine
  /// validates the file; a whisper backend loads GGML weights here).
  /// Resolves true on success. Idempotent — reloading swaps the model.
  @nitroNativeAsync
  Future<bool> loadModel(String modelPath);

  /// Whether a model is currently loaded and ready.
  bool get isModelLoaded;

  /// Releases the model and frees its memory. Safe to call when nothing is
  /// loaded. A live session must be stopped first.
  void unloadModel();

  // ── One-shot transcription ──

  /// Transcribes a 16-bit PCM WAV file. Throws [StateError]-style if no model
  /// is loaded. [language] is an ISO code or "auto".
  @nitroNativeAsync
  Future<Transcript> transcribeFile(String path, String language);

  /// Transcribes a 16-bit mono PCM buffer at [sampleRate].
  @nitroNativeAsync
  Future<Transcript> transcribePcm(
    @zeroCopy Uint8List pcm,
    int sampleRate,
    String language,
  );

  // ── Live (streaming) transcription ──

  /// Begins a live session at [sampleRate]. Feed audio with [feedAudio];
  /// partial/final segments arrive on [liveSegments]. Throws if no model is
  /// loaded or a session is already active.
  void startLiveTranscription(int sampleRate, String language);

  /// Feeds a 16-bit mono PCM chunk into the active live session. Segments are
  /// emitted as enough audio accumulates and at utterance boundaries.
  void feedAudio(@zeroCopy Uint8List pcm);

  /// Ends the live session, flushes the final segment, and resolves with the
  /// complete transcript of everything fed.
  @nitroNativeAsync
  Future<Transcript> stopLiveTranscription();

  /// True while a live session is active.
  bool get isTranscribing;

  /// Live segments as they are recognized. Non-final segments update as more
  /// audio arrives; a final segment closes each utterance.
  @NitroStream(backpressure: Backpressure.block)
  Stream<TranscriptSegment> get liveSegments;
}

@hybridRecord
class TranscriptSegment {
  final String text;
  final int startMs;
  final int endMs;
  final double confidence; // 0.0–1.0
  final bool isFinal;

  /// Wall-clock milliseconds the engine spent recognizing this segment
  /// (whisper inference time; 0 on the reference engine). Useful for surfacing
  /// per-segment transcription latency in a UI.
  final int inferenceMs;
  const TranscriptSegment({
    required this.text,
    required this.startMs,
    required this.endMs,
    required this.confidence,
    required this.isFinal,
    required this.inferenceMs,
  });
}

@hybridRecord
class Transcript {
  final String fullText;
  final List<TranscriptSegment> segments;
  final int durationMs;
  const Transcript({
    required this.fullText,
    required this.segments,
    required this.durationMs,
  });
}
