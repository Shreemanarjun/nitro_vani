/// A downloadable whisper.cpp GGML model (quantized q5_1 to keep sizes small).
class WhisperModel {
  const WhisperModel({
    required this.id,
    required this.label,
    required this.detail,
    required this.filename,
    required this.approxMb,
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

  String get url =>
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$filename';
}

/// Curated whisper models offered by the demo. All quantized q5_1.
const kWhisperModels = <WhisperModel>[
  WhisperModel(
    id: 'tiny.en-q5_1',
    label: 'Tiny',
    detail: 'English · fastest',
    filename: 'ggml-tiny.en-q5_1.bin',
    approxMb: 31,
  ),
  WhisperModel(
    id: 'tiny-q5_1',
    label: 'Tiny',
    detail: 'Multilingual',
    filename: 'ggml-tiny-q5_1.bin',
    approxMb: 31,
  ),
  WhisperModel(
    id: 'base.en-q5_1',
    label: 'Base',
    detail: 'English · balanced',
    filename: 'ggml-base.en-q5_1.bin',
    approxMb: 57,
  ),
  WhisperModel(
    id: 'small.en-q5_1',
    label: 'Small',
    detail: 'English · most accurate',
    filename: 'ggml-small.en-q5_1.bin',
    approxMb: 182,
  ),
];

WhisperModel? whisperModelById(String? id) {
  if (id == null) return null;
  for (final m in kWhisperModels) {
    if (m.id == id) return m;
  }
  return null;
}
