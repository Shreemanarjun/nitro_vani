/// A downloadable speech model for one of the registered VaniSpeech engines.
class SpeechModel {
  const SpeechModel({
    required this.id,
    required this.label,
    required this.detail,
    required this.filename,
    required this.approxMb,
    this.engine = 'whisper',
    this.urlOverride,
  });

  /// Stable id used for persistence and active-model tracking.
  final String id;

  /// Short display name, e.g. "Base".
  final String label;

  /// One-line description, e.g. "English · balanced".
  final String detail;

  /// On-disk file name (matches the HuggingFace asset).
  final String filename;

  /// Approximate download size in MB (for the UI).
  final int approxMb;

  /// Registered VaniSpeech engine name used to load this model.
  final String engine;

  /// Direct download URL; defaults to the curated whisper.cpp repo.
  final String? urlOverride;

  String get url =>
      urlOverride ??
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$filename';
}

/// Curated models offered by the demo: built-in whisper.cpp models plus true
/// token-streaming Moonshine (MIT) and Nemotron 3.5 (multilingual) models for
/// the optional transcribe.cpp engine plug-in.
const kSpeechModels = <SpeechModel>[
  SpeechModel(
    id: 'tiny.en-q5_1',
    label: 'Whisper Tiny',
    detail: 'English · fastest',
    filename: 'ggml-tiny.en-q5_1.bin',
    approxMb: 31,
  ),
  SpeechModel(
    id: 'tiny-q5_1',
    label: 'Whisper Tiny',
    detail: 'Multilingual',
    filename: 'ggml-tiny-q5_1.bin',
    approxMb: 31,
  ),
  SpeechModel(
    id: 'base.en-q5_1',
    label: 'Whisper Base',
    detail: 'English · balanced',
    filename: 'ggml-base.en-q5_1.bin',
    approxMb: 57,
  ),
  SpeechModel(
    id: 'small.en-q5_1',
    label: 'Whisper Small',
    detail: 'English · most accurate',
    filename: 'ggml-small.en-q5_1.bin',
    approxMb: 182,
  ),
  SpeechModel(
    id: 'moonshine-small-q8',
    label: 'Moonshine Small',
    detail: 'English · MIT · true token streaming',
    filename: 'moonshine-streaming-small-Q8_0.gguf',
    approxMb: 199,
    engine: 'transcribe',
    urlOverride:
        'https://huggingface.co/handy-computer/moonshine-streaming-small-gguf/resolve/main/moonshine-streaming-small-Q8_0.gguf',
  ),
  SpeechModel(
    id: 'moonshine-medium-q8',
    label: 'Moonshine Medium',
    detail: 'English · MIT · most accurate streaming',
    filename: 'moonshine-streaming-medium-Q8_0.gguf',
    approxMb: 296,
    engine: 'transcribe',
    urlOverride:
        'https://huggingface.co/handy-computer/moonshine-streaming-medium-gguf/resolve/main/moonshine-streaming-medium-Q8_0.gguf',
  ),
  SpeechModel(
    id: 'nemotron-3.5-q4',
    label: 'Nemotron 3.5',
    detail: '32 locales · 0.6B · Q4_K_M · streaming',
    filename: 'nemotron-3.5-asr-streaming-0.6b-Q4_K_M.gguf',
    approxMb: 496,
    engine: 'transcribe',
    urlOverride:
        'https://huggingface.co/handy-computer/nemotron-3.5-asr-streaming-0.6b-gguf/resolve/main/nemotron-3.5-asr-streaming-0.6b-Q4_K_M.gguf',
  ),
];

SpeechModel? speechModelById(String? id) {
  if (id == null) return null;
  for (final m in kSpeechModels) {
    if (m.id == id) return m;
  }
  return null;
}
