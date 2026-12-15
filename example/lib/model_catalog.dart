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
    this.userAdded = false,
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

  /// True for models registered at runtime by the user/app (persisted).
  final bool userAdded;

  String get url =>
      urlOverride ??
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$filename';

  Map<String, dynamic> toJson() => {
    'id': id,
    'label': label,
    'detail': detail,
    'filename': filename,
    'approxMb': approxMb,
    'engine': engine,
    'url': urlOverride,
    'userAdded': userAdded,
  };

  static SpeechModel fromJson(Map<String, dynamic> json) => SpeechModel(
    id: json['id'] as String,
    label: json['label'] as String? ?? json['id'] as String,
    detail: json['detail'] as String? ?? 'Downloaded model',
    filename: json['filename'] as String,
    approxMb: (json['approxMb'] as num?)?.toInt() ?? 0,
    engine: json['engine'] as String? ?? 'whisper',
    urlOverride: json['url'] as String?,
    userAdded: json['userAdded'] as bool? ?? true,
  );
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

/// Pluggable model registry used by the example app. Apps can register extra
/// [SpeechModel]s at runtime (or let users add HuggingFace/custom URLs), and
/// downloaded files can then be loaded through their chosen engine.
class ModelCatalog {
  ModelCatalog({Iterable<SpeechModel> initial = const []}) {
    for (final m in initial) {
      _models[m.id] = m;
    }
  }

  factory ModelCatalog.defaults() => ModelCatalog(initial: kSpeechModels);

  final Map<String, SpeechModel> _models = {};

  List<SpeechModel> get models => List.unmodifiable(_models.values);

  List<SpeechModel> get userAddedModels =>
      _models.values.where((m) => m.userAdded).toList(growable: false);

  SpeechModel? byId(String? id) => id == null ? null : _models[id];

  bool contains(String id) => _models.containsKey(id);

  bool register(SpeechModel model) {
    if (_models.containsKey(model.id)) return false;
    _models[model.id] = model;
    return true;
  }

  bool upsert(SpeechModel model) {
    _models[model.id] = model;
    return true;
  }

  SpeechModel? remove(String id) => _models.remove(id);
}
