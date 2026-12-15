import 'package:nitro/nitro.dart';

part 'vani_speech.g.dart';

/// On-device speech transcription with an explicit model lifecycle
/// (load → transcribe / live → dispose), implemented in shared C++ on every
/// platform.
///
/// The recognition **engine** is pluggable. Built-in engines are `reference`
/// (real VAD-based utterance segmentation and timing; placeholder text) and
/// `whisper` (whisper.cpp GGML/GGUF, when the native build compiles it in).
/// Any other runtime — LiteRT/TFLite, ONNX Runtime, sherpa, Vosk, a cloud
/// client — plugs in through the stable C ABI in `src/vani_speech_engine.h`
/// and [registerEngine]. [availableEngines] lists registered names;
/// [loadModel] picks an engine by registered file extension (e.g. `.bin` →
/// whisper, `.tflite` → a registered LiteRT engine) and falls back to the
/// default engine; [loadModelWithEngine] selects one explicitly.
///
/// Engines implementing ABI 2 streaming callbacks get true token streaming:
/// [startLiveTranscription] feeds raw PCM chunks straight into the engine and
/// the engine's partial/final segment updates are emitted on [liveSegments]
/// as they arrive (no VAD utterance re-transcription). Engines without
/// streaming callbacks use the VAD-based live path.
@NitroModule(
  ios: NativeImpl.cpp,
  android: NativeImpl.cpp,
  macos: NativeImpl.cpp,
  windows: NativeImpl.cpp,
  linux: NativeImpl.cpp,
)
abstract class VaniSpeech extends HybridObject {
  static final VaniSpeech instance = _VaniSpeechImpl();

  // ── Engines ──

  /// Names of all registered recognition engines (built-ins + plug-ins), in
  /// registration order. See the `availableEngines` extension getter on
  /// [VaniSpeech] in the facade for the idiomatic accessor.
  List<String> listEngines();

  /// Name of the engine backing the loaded model, or `''` when no model is
  /// loaded.
  String get activeEngine;

  /// Returns the engine [loadModel] will use for [path]: the registered engine
  /// claiming its file extension, otherwise the default engine. Useful for
  /// deciding how to load a user-supplied or downloaded model file.
  String engineForPath(String path);

  /// Registers (or replaces) an external engine from a pointer to a native
  /// `VaniSpeechEngine` struct (see `src/vani_speech_engine.h`). Returns false
  /// for a null/invalid struct or an attempt to replace a built-in engine.
  bool registerEngine(int engineAddress);

  /// Removes a previously registered external engine. Returns false when the
  /// engine is unknown, built-in, or currently has a model loaded.
  bool unregisterEngine(String engineName);

  // ── Model lifecycle ──

  /// Loads the transcription model from [modelPath] using the engine that
  /// claims its file extension, falling back to the default engine (whisper
  /// when compiled in, else reference). Resolves true on success. Idempotent —
  /// reloading swaps the model.
  @nitroNativeAsync
  Future<bool> loadModel(String modelPath);

  /// Loads [modelPath] with the named engine from [availableEngines].
  /// Throws when the engine is not registered or fails to load the model.
  @nitroNativeAsync
  Future<bool> loadModelWithEngine(String engineName, String modelPath);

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
  /// partial/final segments arrive on [liveSegments]. Uses the engine's true
  /// token-streaming callbacks when available (ABI 2), otherwise VAD
  /// utterance segmentation. Throws if no model is loaded or a session is
  /// already active.
  void startLiveTranscription(int sampleRate, String language);

  /// Feeds a 16-bit mono PCM chunk into the active live session. Segments are
  /// emitted as enough audio accumulates and at utterance boundaries.
  void feedAudio(@zeroCopy Uint8List pcm);

  /// Ends the live session, flushes the engine's final segment (or trailing
  /// VAD utterance), and resolves with the complete transcript of everything
  /// fed.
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
