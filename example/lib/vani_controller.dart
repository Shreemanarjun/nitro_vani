import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:path_provider/path_provider.dart';
import 'package:signals_flutter/signals_flutter.dart';

import 'model_catalog.dart';
import 'transcribe_engine_loader.dart';

/// Last path segment for both `/` and Windows `\\` separators.
String fileName(String path) => path.split(RegExp(r'[/\\]')).last;

/// `dir` + `name` with the platform's separator.
String joinPath(String dir, String name) =>
    '$dir${Platform.pathSeparator}$name';

/// A saved recording with its file facts, read once per refresh (never in a
/// widget's build).
typedef Recording = ({
  File file,
  int bytes,
  DateTime modified,
  bool hasTranscript,
});

class _ModelDownloadFile {
  const _ModelDownloadFile({
    required this.filename,
    required this.url,
    required this.gzip,
    required this.primary,
  });

  final String filename;
  final String url;
  final bool gzip;
  final bool primary;
}

class VaniController {
  VaniController() {
    models.value = _catalog.models;
    unawaited(
      _init().whenComplete(() {
        if (!_ready.isCompleted) _ready.complete();
      }),
    );
  }

  final _vani = plugin.NitroVani.instance;
  final _ready = Completer<void>();

  /// Completes when initial startup work (permissions, engines, models,
  /// recordings) has finished or the controller was disposed.
  Future<void> get ready => _ready.future;

  /// Pluggable model registry (built-in catalog + runtime/user-added models).
  final _catalog = ModelCatalog.defaults();
  final models = signal<List<SpeechModel>>(const []);

  // --- Permission ---
  final permissionStatus = signal<plugin.MicPermissionStatus>(
    plugin.MicPermissionStatus.notDetermined,
  );

  // --- Capture ---
  final isCapturing = signal(false);
  final isCapturePaused = signal(false);
  final saveToFile = signal(false);
  final recordingFilePath = signal<String?>(null);
  final pcmChunksReceived = signal(0);
  final rmsLevel = signal(0.0);
  final peakLevel = signal(0.0);
  final peakHold = signal(0.0);

  /// Rolling per-chunk RMS history for the live waveform bars (newest last).
  final levelHistory = signal<List<double>>(const []);

  /// Downsampled samples (-1.0–1.0) of the latest chunk for the oscilloscope.
  final scopeSamples = signal<List<double>>(const []);

  /// Seconds of audio captured this session (from PCM byte count, not clock).
  final recordingSeconds = signal(0.0);

  /// Magnitude spectrum of the latest chunk (C++ FFT, 256 bins, 0.0–1.0).
  final spectrumBins = signal<List<double>>(const []);

  /// Per-chunk speech flags parallel to [levelHistory] (energy VAD).
  final speechHistory = signal<List<bool>>(const []);

  /// True while the latest chunk is above the speech threshold.
  final isSpeechActive = signal(false);

  /// Seconds of the current session classified as speech (energy VAD).
  final speechSeconds = signal(0.0);

  /// Energy threshold for live VAD tinting, in dBFS.
  static const double vadThresholdDb = -45.0;

  // --- Transcription / models ---
  final modelLoaded = signal(false);

  /// Human label of the active model (for the header/status text).
  final modelKind = signal('Reference (bundled)');

  /// Recognition engines registered in the native plugin (built-ins + any
  /// plug-ins, e.g. whisper, reference, litert).
  final availableEngines = signal<List<String>>(const []);

  /// Engine backing the active model, or '' when none is loaded.
  final activeEngine = signal('');

  /// Id of the active model: a [kSpeechModels] id, 'custom', 'reference',
  /// or null when none is loaded.
  final activeModelId = signal<String?>(null);

  /// Path of the loaded custom model, if [activeModelId] == 'custom'.
  final customModelPath = signal<String?>(null);

  /// Catalog ids currently downloaded on this device.
  final installedModelIds = signal<Set<String>>(const {});

  /// Download progress (0.0–1.0) of the model being fetched, or null.
  final modelDownloadProgress = signal<double?>(null);

  /// Id of the model currently downloading, or null (for per-row UI state).
  final downloadingModelId = signal<String?>(null);

  /// Catalog model id / human label currently being loaded (switching models),
  /// or null. Driving a dedicated signal lets the UI show immediate progress
  /// and prevents concurrent switches while the native engine is swapping.
  final switchingModelId = signal<String?>(null);
  final switchingModelLabel = signal<String?>(null);

  /// Live transcript text accumulated during recording (from transcribeStream).
  final liveTranscript = signal('');

  /// Finalized transcript segments (one per recognized utterance), oldest
  /// first — each carries its audio time range, confidence, and the wall-clock
  /// ms the engine spent recognizing it ([plugin.TranscriptSegment.inferenceMs]).
  final transcriptSegments = signal<List<plugin.TranscriptSegment>>(const []);

  /// The in-progress (non-final) segment currently being recognized, or null.
  final partialSegment = signal<plugin.TranscriptSegment?>(null);

  /// The WAV file the current transcript was produced from (the recording that
  /// was being transcribed), or null if the transcript wasn't saved to a file.
  /// Tapping a chunk plays THIS file so it's exactly the audio that was
  /// transcribed — never some other recording.
  final transcriptSourceFile = signal<String?>(null);

  /// Cumulative wall-clock ms the engine has spent transcribing this session.
  final totalInferenceMs = signal(0);

  /// Whether live transcription runs alongside capture.
  final transcribeWhileRecording = signal(true);

  /// Start-ms and end-ms of the transcript chunk currently being played back
  /// from the paragraph links, or null. Playing another chunk supersedes this
  /// one.
  final playingChunkStart = signal<int?>(null);
  int _playingChunkEndMs = 0;
  int? get playingChunkEndMs =>
      playingChunkStart.value == null ? null : _playingChunkEndMs;
  // True while a chunk is being (re)seeked. The auto-stop watcher ignores
  // transient positions during this window so a stale pre-seek position (from
  // the 100ms poll timer) can't instantly stop the newly-selected chunk.
  bool _chunkSeeking = false;
  void Function()? _chunkStopEffect;

  StreamSubscription<plugin.TranscriptSegment>? _transcriptSub;
  Future<void>? _liveTeardown;
  final _liveSegments = <plugin.TranscriptSegment>[];

  // --- Replay ---
  final isReplaying = signal(false);
  final isReplayPaused = signal(false);
  final replayFilePath = signal<String?>(null);
  final replayChunksReceived = signal(0);
  final recordings = signal<List<Recording>>([]);

  /// Whole-file peak envelope (0.0–1.0 per bucket) for the replay waveform.
  final replayEnvelope = signal<List<double>>(const []);

  /// Per-envelope-bucket speech flags from the C++ VAD (detectSpeech).
  final replaySpeechFlags = signal<List<bool>>(const []);

  /// Playback position, 0.0–1.0 (from the native replayPositionMs getter).
  final replayProgress = signal(0.0);

  /// Native playback position and total duration, in milliseconds.
  final replayPositionMs = signal(0);
  final replayDurationMs = signal(0);

  /// File facts for the player header.
  final replaySampleRate = signal(0);
  final replayFileBytes = signal(0);

  /// Fraction (0.0–1.0) of the file classified as speech by the C++ VAD.
  final replaySpeechFraction = signal(0.0);

  /// Playback speed multiplier (0.5–2.0).
  final replaySpeed = signal(1.0);

  /// Available capture devices + current selection ('' = system default).
  final inputDevices = signal<plugin.AudioDeviceList?>(null);
  final selectedInputDevice = signal('');

  // --- Shared ---
  final selectedSampleRate = signal(16000);
  final isLoading = signal(false);
  final error = signal<String?>(null);

  // --- Internals ---
  bool _disposed = false;
  int _activeModelOps = 0;
  int _modelRequestSeq = 0;
  int? _activeDownloadSeq;
  HttpClient? _activeDownloadClient;
  Future<void>? _nativeModelLoad;
  bool get _modelOperation => _activeModelOps > 0;
  bool _stoppingCapture = false;
  bool _startingReplay = false;
  final List<double> _levelRing = <double>[];
  final List<bool> _speechRing = <bool>[];
  final Stopwatch _visualTimer = Stopwatch();
  plugin.RecordingSession? _session;
  StreamSubscription<plugin.MicPermissionStatus>? _permSub;
  StreamSubscription<plugin.PcmChunk>? _pcmSub;
  StreamSubscription<plugin.PcmChunk>? _replaySub;
  StreamSubscription<plugin.AudioSessionEvent>? _eventsSub;
  Timer? _replayPollTimer;
  Directory? _recordingsDir;

  Future<void> _init() async {
    try {
      final status = await _vani.permission.checkPermission();
      if (_disposed) return;
      permissionStatus.value = status;
    } catch (_) {}
    if (_disposed) return;
    _permSub = _vani.permission.permissionStream.listen((s) {
      if (!_disposed) permissionStatus.value = s;
    });
    // Drives the player position from the native getter and detects natural
    // end-of-file completion.
    _replayPollTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_disposed || !isReplaying.value) return;
      if (!_vani.audio.isReplaying) {
        isReplaying.value = false;
        isReplayPaused.value = false;
        replayFilePath.value = null;
        replayProgress.value = 0.0;
        replayPositionMs.value = 0;
        replayDurationMs.value = 0;
        replayEnvelope.value = const [];
        replaySpeechFlags.value = const [];
        replaySpeechFraction.value = 0.0;
        replaySampleRate.value = 0;
        replayFileBytes.value = 0;
        return;
      }
      final positionMs = _vani.audio.replayPositionMs;
      final durationMs = replayDurationMs.value;
      replayPositionMs.value = positionMs;
      if (durationMs > 0) {
        replayProgress.value = (positionMs / durationMs).clamp(0.0, 1.0);
      }
    });
    // Auto-pause on interruptions/unplugs — what users expect from a
    // real recorder instead of capturing through a phone call.
    _eventsSub = _vani.audio.audioEvents.listen((event) {
      if (_disposed) return;
      final disruptive =
          event == plugin.AudioSessionEvent.interruptionBegan ||
          event == plugin.AudioSessionEvent.deviceDisconnected;
      if (disruptive && isCapturing.value && !isCapturePaused.value) {
        pauseCapture();
        error.value = 'Recording paused — audio session was interrupted';
      }
      if (disruptive && isReplaying.value && !isReplayPaused.value) {
        pauseReplay();
      }
    });
    try {
      await registerTranscribeEngine();
    } catch (_) {}
    if (_disposed) return;
    try {
      await registerTinyAsrEngine();
    } catch (_) {}
    if (_disposed) return;
    availableEngines.value = _vani.speech.availableEngines;
    await loadInputDevices();
    if (_disposed) return;
    await _loadUserModels();
    if (_disposed) return;
    await _loadInitialModel();
    if (_disposed) return;
    _recordingsDir = await _getRecordingsDir();
    if (_disposed) return;
    await refreshRecordings();
    if (_disposed) return;

    // Auto-stop chunk playback the moment the playhead passes the chunk's end
    // (or replay stops). Reads playingChunkStart via peek() so writing it back
    // to null here doesn't retrigger the effect.
    _chunkStopEffect = effect(() {
      final pos = replayPositionMs.value;
      final replaying = isReplaying.value;
      final paused = isReplayPaused.value;
      if (_chunkSeeking) return; // ignore transient positions during a switch
      final start = playingChunkStart.peek();
      if (start == null) return;
      if (!replaying) {
        playingChunkStart.value = null;
      } else if (!paused && pos >= _playingChunkEndMs) {
        pauseReplay();
        playingChunkStart.value = null;
      }
    });
  }

  // ── Model management (pluggable catalog / download / custom) ──

  /// Registers (or replaces) a model in the pluggable catalog at runtime.
  /// User-added models are persisted across launches.
  void registerModel(SpeechModel model) {
    _catalog.upsert(model);
    models.value = _catalog.models;
    if (model.userAdded) unawaited(_saveUserModels());
  }

  /// Removes a model from the runtime catalog (does not delete its file).
  bool unregisterModel(String id) {
    final removed = _catalog.remove(id);
    if (removed == null) return false;
    models.value = _catalog.models;
    if (removed.userAdded) unawaited(_saveUserModels());
    return true;
  }

  SpeechModel? modelById(String id) => _catalog.byId(id);

  Future<File> _modelFile(SpeechModel m) async {
    final dir = await getApplicationSupportDirectory();
    return File(joinPath(dir.path, m.filename));
  }

  Future<File> _modelPrefFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(joinPath(dir.path, 'model_pref.json'));
  }

  Future<File> _userModelsFile() async {
    final dir = await getApplicationSupportDirectory();
    return File(joinPath(dir.path, 'user_models.json'));
  }

  bool _modelFileReady(File file, SpeechModel m) {
    if (!file.existsSync()) return false;
    return m.userAdded ? file.lengthSync() > 0 : file.lengthSync() > 1000000;
  }

  bool _modelReadyInDir(Directory dir, SpeechModel m) {
    if (!_modelFileReady(File(joinPath(dir.path, m.filename)), m)) return false;
    for (final extra in m.extraFiles) {
      final file = File(joinPath(dir.path, extra.filename));
      if (!file.existsSync()) return false;
      if (!m.userAdded && file.lengthSync() <= 1000) return false;
    }
    return true;
  }

  Future<void> _loadUserModels() async {
    if (_disposed) return;
    try {
      final file = await _userModelsFile();
      if (_disposed || !file.existsSync()) return;
      final data = jsonDecode(await file.readAsString());
      if (_disposed || data is! List) return;
      for (final raw in data) {
        if (raw is! Map<String, dynamic>) continue;
        final model = SpeechModel.fromJson(raw);
        if (model.userAdded) _catalog.upsert(model);
      }
      models.value = _catalog.models;
    } catch (_) {}
  }

  Future<void> _saveUserModels() async {
    if (_disposed) return;
    try {
      final file = await _userModelsFile();
      await file.writeAsString(
        jsonEncode(_catalog.userAddedModels.map((m) => m.toJson()).toList()),
        flush: true,
      );
    } catch (_) {}
  }

  /// Rescans which catalog models are downloaded on this device.
  Future<void> refreshInstalledModels() async {
    if (_disposed) return;
    final dir = await getApplicationSupportDirectory();
    if (_disposed) return;
    final ids = <String>{};
    for (final m in _catalog.models) {
      if (_modelReadyInDir(dir, m)) ids.add(m.id);
    }
    if (_disposed) return;
    installedModelIds.value = ids;
  }

  Future<void> _saveModelPref() async {
    if (_disposed) return;
    try {
      await (await _modelPrefFile()).writeAsString(
        jsonEncode({
          'activeId': activeModelId.value,
          'customPath': customModelPath.value,
          'customEngine':
              customModelPath.value == null || activeEngine.value.isEmpty
              ? null
              : activeEngine.value,
        }),
      );
    } catch (_) {}
  }

  /// Restores the last-used model at startup; otherwise loads the bundled
  /// reference (non-whisper builds) or auto-fetches the default whisper model.
  Future<void> _loadInitialModel() async {
    if (_disposed) return;
    await refreshInstalledModels();
    if (_disposed) return;
    try {
      final pref = await _modelPrefFile();
      if (_disposed) return;
      if (pref.existsSync()) {
        final data =
            jsonDecode(await pref.readAsString()) as Map<String, dynamic>;
        if (_disposed) return;
        final activeId = data['activeId'] as String?;
        final customPath = data['customPath'] as String?;
        final customEngine = (data['customEngine'] as String?)?.trim();
        if (activeId == 'custom' &&
            customPath != null &&
            File(customPath).existsSync()) {
          await loadCustomModel(
            customPath,
            engine: (customEngine != null && customEngine.isNotEmpty)
                ? customEngine
                : null,
          );
          if (_disposed || modelLoaded.value) return;
        }
        final m = _catalog.byId(activeId);
        if (m != null && installedModelIds.value.contains(m.id)) {
          await useModel(m);
          if (_disposed || modelLoaded.value) return;
        }
      }
    } catch (_) {}

    if (_disposed) return;
    // Nothing stored — bundled reference (non-whisper) or auto-fetch default.
    try {
      final dir = await getApplicationSupportDirectory();
      if (_disposed) return;
      final bytes = await rootBundle.load('assets/models/vani_reference.model');
      if (_disposed) return;
      final file = File(joinPath(dir.path, 'vani_reference.model'));
      await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      if (_disposed) return;
      final loaded = await _loadSpeechModel(file.path);
      _unloadIfDisposed(loaded);
      if (_disposed) return;
      modelLoaded.value = loaded;
      modelKind.value = 'Reference (bundled)';
      activeModelId.value = 'reference';
      activeEngine.value = _vani.speech.activeEngine;
    } catch (_) {
      if (_disposed) return;
      // Whisper build: the placeholder is rejected — fetch the default model.
      modelLoaded.value = false;
      final candidates = _catalog.models.isEmpty
          ? kSpeechModels
          : _catalog.models;
      final fallback = candidates.firstWhere(
        (m) => availableEngines.value.contains(m.engine),
        orElse: () => candidates.first,
      );
      modelKind.value = 'Fetching ${fallback.label}…';
      unawaited(useModel(fallback));
    }
  }

  /// Unloads a model that finished loading after this controller was disposed,
  /// so the shared native singleton doesn't retain it with no owner left.
  void _unloadIfDisposed(bool loaded) {
    if (!_disposed || !loaded) return;
    try {
      _vani.speech.unloadModel();
    } catch (_) {}
  }

  /// Cancels the controller's live transcription stream and waits until the
  /// native live session is fully stopped. Idempotent: concurrent callers share
  /// the same teardown future.
  Future<void> _cancelLiveTranscription() {
    final pending = _liveTeardown;
    if (pending != null) return pending;
    final sub = _transcriptSub;
    _transcriptSub = null;
    final future = _finishLiveTranscription(sub);
    _liveTeardown = future;
    future.whenComplete(() {
      if (identical(_liveTeardown, future)) _liveTeardown = null;
    });
    return future;
  }

  Future<void> _finishLiveTranscription(
    StreamSubscription<plugin.TranscriptSegment>? sub,
  ) async {
    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {}
    }
    if (_vani.speech.isTranscribing) {
      try {
        await _vani.speech.stopLiveTranscription();
      } catch (_) {}
    }
  }

  /// Blocks model operations until any live session (including a stop-flush
  /// that outlived stopCapture's UI timeout) has released the native engine.
  Future<void> _waitForLiveSessionToStop() async {
    final pending = _liveTeardown;
    if (pending != null) {
      try {
        await pending;
      } catch (_) {}
    } else if (_transcriptSub != null) {
      try {
        await _cancelLiveTranscription();
      } catch (_) {}
    }
    if (_vani.speech.isTranscribing) {
      await _vani.speech.stopLiveTranscription();
    }
  }

  /// Single model-loading path: drains any live session before asking the
  /// native speech engine to swap models, and picks an explicit engine or the
  /// extension-based default when [engine] is omitted.
  Future<bool> _loadSpeechModel(String path, {String? engine}) async {
    if (isCapturing.value) {
      throw StateError('Stop recording before changing models');
    }
    await _waitForLiveSessionToStop();
    if (_disposed) return false;
    final selected = engine?.trim();
    return (selected != null && selected.isNotEmpty)
        ? _vani.speech.loadModelWithEngine(selected, path)
        : _vani.speech.loadModel(path);
  }

  /// Serializes native model swaps so concurrent requests never overlap
  /// inside VaniSpeech while still allowing superseded downloads to abort.
  Future<bool> _runSerializedNativeLoad(
    int seq,
    String path, {
    String? engine,
  }) async {
    while (_nativeModelLoad != null) {
      try {
        await _nativeModelLoad;
      } catch (_) {}
      if (_disposed || seq != _modelRequestSeq) return false;
    }
    final completer = Completer<void>();
    _nativeModelLoad = completer.future;
    try {
      return await _loadSpeechModel(path, engine: engine);
    } finally {
      completer.complete();
      if (identical(_nativeModelLoad, completer.future)) {
        _nativeModelLoad = null;
      }
    }
  }

  void _cancelActiveDownload() {
    _activeDownloadClient?.close(force: true);
    _activeDownloadClient = null;
    _activeDownloadSeq = null;
    if (!_disposed) {
      modelDownloadProgress.value = null;
      downloadingModelId.value = null;
    }
  }

  List<_ModelDownloadFile> _modelDownloadFiles(SpeechModel m) => [
    _ModelDownloadFile(
      filename: m.filename,
      url: m.url,
      gzip: m.gzip,
      primary: true,
    ),
    for (final extra in m.extraFiles)
      _ModelDownloadFile(
        filename: extra.filename,
        url: extra.url,
        gzip: extra.gzip,
        primary: false,
      ),
  ];

  bool _downloadFileReady(
    Directory dir,
    SpeechModel m,
    _ModelDownloadFile spec,
  ) {
    final file = File(joinPath(dir.path, spec.filename));
    if (spec.primary) return _modelFileReady(file, m);
    if (!file.existsSync()) return false;
    return m.userAdded ? file.lengthSync() > 0 : file.lengthSync() > 1000;
  }

  Future<void> _downloadModelFiles({
    required SpeechModel m,
    required Directory dir,
    required List<_ModelDownloadFile> pending,
    required int seq,
  }) async {
    final client = HttpClient();
    _activeDownloadSeq = seq;
    _activeDownloadClient = client;
    downloadingModelId.value = m.id;
    modelDownloadProgress.value = 0;
    try {
      for (var index = 0; index < pending.length; index++) {
        if (_disposed || seq != _modelRequestSeq) return;
        final spec = pending[index];
        final target = File(joinPath(dir.path, spec.filename));
        await target.parent.create(recursive: true);
        if (_disposed || seq != _modelRequestSeq) return;
        final uri = Uri.parse(spec.url);
        final response = await (await client.getUrl(uri)).close();
        if (_disposed || seq != _modelRequestSeq) {
          await response.drain<void>();
          return;
        }
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          throw HttpException('HTTP ${response.statusCode}', uri: uri);
        }
        final total = response.contentLength;
        // Download beside the target and rename on completion, so an
        // interrupted download never looks like an installed model.
        final part = File('${target.path}.part');
        try {
          final sink = part.openWrite();
          var received = 0;
          var cancelled = false;
          try {
            Stream<List<int>> stream = response.map((chunk) {
              received += chunk.length;
              if (total > 0 && _activeDownloadSeq == seq) {
                modelDownloadProgress.value =
                    (index + received / total) / pending.length;
              }
              return chunk;
            });
            if (spec.gzip) stream = stream.transform(gzip.decoder);
            await for (final chunk in stream) {
              if (_disposed || seq != _modelRequestSeq) {
                cancelled = true;
                break;
              }
              sink.add(chunk);
            }
          } finally {
            await sink.close();
          }
          if (cancelled || _disposed || seq != _modelRequestSeq) return;
          if (total > 0 && received != total) {
            throw HttpException(
              'incomplete download ($received/$total bytes)',
              uri: uri,
            );
          }
          await part.rename(target.path);
        } finally {
          try {
            if (part.existsSync()) await part.delete();
          } catch (_) {}
        }
      }
    } finally {
      client.close();
      if (_activeDownloadSeq == seq) {
        _activeDownloadSeq = null;
        _activeDownloadClient = null;
        if (!_disposed) {
          modelDownloadProgress.value = null;
          downloadingModelId.value = null;
        }
      }
    }
  }

  /// Downloads [m] if needed, loads it, and makes it the active model.
  Future<void> useModel(SpeechModel m) async {
    if (_disposed) return;
    if (downloadingModelId.value == m.id || switchingModelId.value == m.id) {
      return;
    }
    if (!availableEngines.value.contains(m.engine)) {
      error.value = 'The ${m.engine} engine is not available in this build';
      return;
    }
    final seq = ++_modelRequestSeq;
    _cancelActiveDownload();
    _activeModelOps++;
    error.value = null;
    try {
      final dir = await getApplicationSupportDirectory();
      if (_disposed || seq != _modelRequestSeq) return;
      final file = File(joinPath(dir.path, m.filename));
      if (!_modelReadyInDir(dir, m)) {
        final pending = _modelDownloadFiles(m)
            .where((spec) => !_downloadFileReady(dir, m, spec))
            .toList(growable: false);
        if (pending.isNotEmpty) {
          await _downloadModelFiles(m: m, dir: dir, pending: pending, seq: seq);
          if (_disposed || seq != _modelRequestSeq) return;
          await refreshInstalledModels();
          if (_disposed || seq != _modelRequestSeq) return;
        }
      }
      switchingModelId.value = m.id;
      switchingModelLabel.value = '${m.label} · ${m.detail}';
      final loaded = await _runSerializedNativeLoad(
        seq,
        file.path,
        engine: m.engine,
      );
      _unloadIfDisposed(loaded);
      if (_disposed || seq != _modelRequestSeq) return;
      modelLoaded.value = loaded;
      modelKind.value = '${m.label} · ${m.detail}';
      activeModelId.value = m.id;
      activeEngine.value = _vani.speech.activeEngine;
      customModelPath.value = null;
      await _saveModelPref();
    } catch (e) {
      if (_disposed || seq != _modelRequestSeq) return;
      error.value = 'Model “${m.label}” failed: $e';
    } finally {
      _activeModelOps--;
      if (_activeDownloadSeq == seq) {
        _activeDownloadSeq = null;
        _activeDownloadClient = null;
        if (!_disposed) {
          modelDownloadProgress.value = null;
          downloadingModelId.value = null;
        }
      }
      if (!_disposed && seq == _modelRequestSeq) {
        switchingModelId.value = null;
        switchingModelLabel.value = null;
      }
    }
  }

  /// Downloads and registers a model from any HTTP(S) URL. If [engine] is
  /// omitted, the native engine registry picks it from the URL's file
  /// extension via [VaniSpeech.engineForPath] (e.g. `.gguf` → transcribe when
  /// the plug-in is registered). The model is persisted for next launch.
  Future<SpeechModel?> addModelFromUrl({
    required String url,
    String? label,
    String? engine,
    String? id,
  }) async {
    if (_disposed) return null;
    error.value = null;
    final trimmed = url.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
      error.value = 'Model URL must start with http:// or https://';
      return null;
    }
    final rawName = fileName(uri.path);
    if (rawName.isEmpty) {
      error.value = 'Model URL must end with a file name';
      return null;
    }
    final engineName = (engine != null && engine.trim().isNotEmpty)
        ? engine.trim()
        : _vani.speech.engineForPath(rawName);
    if (!availableEngines.value.contains(engineName)) {
      error.value = 'Engine “$engineName” is not available in this build';
      return null;
    }
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final modelId = (id != null && id.trim().isNotEmpty)
        ? id.trim()
        : 'user-$stamp';
    if (_catalog.contains(modelId)) {
      error.value = 'A model with id “$modelId” already exists';
      return null;
    }
    final safeName = rawName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final model = SpeechModel(
      id: modelId,
      label: (label != null && label.trim().isNotEmpty)
          ? label.trim()
          : rawName,
      detail: 'Downloaded · $engineName',
      filename: 'user-$stamp-$safeName',
      approxMb: 0,
      engine: engineName,
      urlOverride: uri.toString(),
      userAdded: true,
    );
    registerModel(model);
    await useModel(model);
    if (_disposed) return null;
    final failed =
        error.value != null ||
        !modelLoaded.value ||
        activeModelId.value != model.id;
    if (failed) {
      _catalog.remove(model.id);
      models.value = _catalog.models;
      await _saveUserModels();
      final file = await _modelFile(model);
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      if (_disposed) return null;
      error.value ??= 'Model “${model.label}” was not loaded';
      return null;
    }
    return model;
  }

  /// Loads a user-provided model from any path. When [engine] is omitted the
  /// native plugin picks a registered engine by file extension
  /// (e.g. whisper for `.bin`, transcribe for `.gguf`), else the default.
  Future<void> loadCustomModel(String path, {String? engine}) async {
    if (_disposed) return;
    final seq = ++_modelRequestSeq;
    _cancelActiveDownload();
    _activeModelOps++;
    error.value = null;
    try {
      switchingModelId.value = 'custom';
      switchingModelLabel.value = 'Custom · ${fileName(path)}';
      final loaded = await _runSerializedNativeLoad(seq, path, engine: engine);
      _unloadIfDisposed(loaded);
      if (_disposed || seq != _modelRequestSeq) return;
      modelLoaded.value = loaded;
      final active = _vani.speech.activeEngine;
      modelKind.value =
          'Custom · ${fileName(path)}${active.isEmpty ? '' : ' · $active'}';
      activeModelId.value = 'custom';
      activeEngine.value = active;
      customModelPath.value = path;
      await _saveModelPref();
    } catch (e) {
      if (!_disposed && seq == _modelRequestSeq) {
        error.value = 'Custom model failed to load: $e';
      }
    } finally {
      _activeModelOps--;
      if (!_disposed && seq == _modelRequestSeq) {
        switchingModelId.value = null;
        switchingModelLabel.value = null;
      }
    }
  }

  /// Deletes a downloaded catalog model. If it was active, unloads it.
  /// User-added models are also removed from the persisted catalog.
  Future<void> deleteModel(SpeechModel m) async {
    if (_disposed) return;
    if (_modelOperation) return;
    if (isCapturing.value) {
      error.value = 'Stop recording before deleting models';
      return;
    }
    final dir = await getApplicationSupportDirectory();
    for (final spec in _modelDownloadFiles(m)) {
      final file = File(joinPath(dir.path, spec.filename));
      try {
        if (file.existsSync()) file.deleteSync();
      } catch (_) {}
      try {
        final parent = file.parent;
        if (parent.path != dir.path &&
            parent.existsSync() &&
            parent.listSync().isEmpty) {
          parent.deleteSync();
        }
      } catch (_) {}
    }
    if (_disposed) return;
    if (m.userAdded) {
      _catalog.remove(m.id);
      models.value = _catalog.models;
      await _saveUserModels();
      if (_disposed) return;
    }
    await refreshInstalledModels();
    if (_disposed) return;
    if (activeModelId.value == m.id) {
      await _waitForLiveSessionToStop();
      if (_disposed) return;
      _vani.speech.unloadModel();
      modelLoaded.value = false;
      modelKind.value = 'None';
      activeModelId.value = null;
      activeEngine.value = '';
      await _saveModelPref();
    }
  }

  /// Back-compat: the old one-tap "Use Whisper tiny" fetches the default model.
  Future<void> downloadAndUseWhisper() => useModel(kSpeechModels.first);

  /// Plays a transcript chunk from the paragraph links. A chunk's timestamps
  /// are ms from the start of [transcriptSourceFile] — the exact recording the
  /// transcript was produced from — so this seeks THAT file to the chunk and
  /// plays it, auto-stopping at the chunk's end ([_chunkStopEffect]). Tapping
  /// another chunk supersedes this one — the playhead moves to the new chunk,
  /// so only one ever plays. No-op while capturing or when the transcript has
  /// no saved source file.
  Future<bool> playChunk(int startMs, int endMs) async {
    if (_disposed || isCapturing.value) return false;
    // Play the EXACT recording this transcript was produced from — not just the
    // newest file — so the audio matches the transcribed words.
    final path = transcriptSourceFile.value;
    if (path == null || !File(path).existsSync()) return false;
    _chunkSeeking = true;
    try {
      if (replayFilePath.value != path) {
        await startReplay(path); // loads + begins playing from 0
        if (_disposed) return false;
      }
      final durationMs = replayDurationMs.value;
      if (durationMs <= 0) return false;
      _playingChunkEndMs = endMs;
      await seekReplayToFraction((startMs / durationMs).clamp(0.0, 1.0));
      if (_disposed) return false;
      if (isReplayPaused.value) resumeReplay();
      // Arm the auto-stop only after the seek settled at the chunk start, so a
      // stale pre-seek position can't stop it immediately.
      replayPositionMs.value = startMs;
      playingChunkStart.value = startMs;
      return true;
    } catch (_) {
      if (!_disposed) playingChunkStart.value = null;
      return false;
    } finally {
      _chunkSeeking = false;
    }
  }

  /// Stops chunk playback started from the transcript links.
  Future<void> stopChunkPlayback() async {
    if (_disposed) return;
    playingChunkStart.value = null;
    await stopReplay();
  }

  // --- Transcript persistence (JSON sidecar next to the WAV) ---

  /// `recording_x.wav` → `recording_x.json`.
  String _sidecarPath(String wavPath) => wavPath.endsWith('.wav')
      ? '${wavPath.substring(0, wavPath.length - 4)}.json'
      : '$wavPath.json';

  /// True if [wavPath] has a stored transcript sidecar.
  /// Writes the current transcript (segments with timing, confidence, and
  /// per-segment engine latency) plus session metadata next to [wavPath].
  Future<void> _saveTranscriptSidecar(String wavPath) async {
    if (_disposed) return;
    try {
      final segs = transcriptSegments.value;
      var durationMs = segs.isEmpty ? 0 : segs.last.endMs;
      try {
        durationMs = _vani.processor.wavInfo(wavPath).durationMs;
      } catch (_) {}
      final data = <String, dynamic>{
        'version': 1,
        'audioFile': wavPath.split(Platform.pathSeparator).last,
        'createdAtMs': DateTime.now().millisecondsSinceEpoch,
        'sampleRate': selectedSampleRate.value,
        'model': modelKind.value,
        'durationMs': durationMs,
        'totalInferenceMs': totalInferenceMs.value,
        'segments': [
          for (final s in segs)
            {
              'text': s.text,
              'startMs': s.startMs,
              'endMs': s.endMs,
              'confidence': s.confidence,
              'isFinal': s.isFinal,
              'inferenceMs': s.inferenceMs,
            },
        ],
      };
      await File(_sidecarPath(wavPath)).writeAsString(
        const JsonEncoder.withIndent('  ').convert(data),
        flush: true,
      );
    } catch (_) {
      // Sidecar is best-effort; a failure doesn't invalidate the recording.
    }
  }

  /// Loads a recording's stored transcript into the workspace and marks it the
  /// playable source (so chunk links play THIS recording). Clears the workspace
  /// when the recording has no transcript. Returns true if one was loaded.
  Future<bool> loadRecordingTranscript(String wavPath) async {
    if (_disposed) return false;
    final file = File(_sidecarPath(wavPath));
    if (!file.existsSync()) {
      _liveSegments.clear();
      transcriptSegments.value = const [];
      partialSegment.value = null;
      totalInferenceMs.value = 0;
      liveTranscript.value = '';
      transcriptSourceFile.value = null;
      playingChunkStart.value = null;
      return false;
    }
    try {
      final data =
          jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (_disposed) return false;
      final raw = (data['segments'] as List?) ?? const [];
      final segs = <plugin.TranscriptSegment>[
        for (final e in raw)
          plugin.TranscriptSegment(
            text: (e['text'] as String?) ?? '',
            startMs: (e['startMs'] as num?)?.toInt() ?? 0,
            endMs: (e['endMs'] as num?)?.toInt() ?? 0,
            confidence: (e['confidence'] as num?)?.toDouble() ?? 0.0,
            isFinal: (e['isFinal'] as bool?) ?? true,
            inferenceMs: (e['inferenceMs'] as num?)?.toInt() ?? 0,
          ),
      ];
      _liveSegments
        ..clear()
        ..addAll(segs);
      transcriptSegments.value = List.unmodifiable(segs);
      partialSegment.value = null;
      totalInferenceMs.value = (data['totalInferenceMs'] as num?)?.toInt() ?? 0;
      liveTranscript.value = segs.map((s) => s.text.trim()).join(' ').trim();
      transcriptSourceFile.value = wavPath;
      playingChunkStart.value = null;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Opens a saved recording: loads its stored transcript into the workspace
  /// and starts playback.
  Future<void> openRecording(String wavPath) async {
    if (_disposed) return;
    await loadRecordingTranscript(wavPath);
    if (_disposed) return;
    await startReplay(wavPath);
  }

  Future<void> loadInputDevices() async {
    if (_disposed) return;
    try {
      final devices = await _vani.audio.getInputDevices();
      if (_disposed) return;
      inputDevices.value = devices;
    } catch (_) {
      if (!_disposed) inputDevices.value = null;
    }
  }

  Future<void> selectInputDevice(String deviceId) async {
    if (_disposed) return;
    try {
      await _vani.audio.setInputDevice(deviceId);
      if (_disposed) return;
      selectedInputDevice.value = deviceId;
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    }
  }

  Future<void> openSettings() async {
    if (_disposed) return;
    try {
      await _vani.permission.openSettings();
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    }
  }

  static const _speedSteps = [1.0, 1.25, 1.5, 2.0, 0.5, 0.75];

  Future<void> cycleReplaySpeed() async {
    if (_disposed) return;
    final index = _speedSteps.indexOf(replaySpeed.value);
    final next = _speedSteps[(index + 1) % _speedSteps.length];
    try {
      await _vani.audio.setReplaySpeed(next);
      if (_disposed) return;
      replaySpeed.value = next;
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    }
  }

  Future<Directory> _getRecordingsDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory(joinPath(base.path, 'recordings'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  Future<void> refreshRecordings() async {
    if (_disposed) return;
    final dir = _recordingsDir;
    if (dir == null) return;
    final list = <Recording>[];
    await for (final e in dir.list()) {
      if (_disposed) return;
      if (e is! File || !e.path.endsWith('.wav')) continue;
      final stat = await e.stat();
      if (_disposed) return;
      list.add((
        file: e,
        bytes: stat.size,
        modified: stat.modified,
        hasTranscript: await File(_sidecarPath(e.path)).exists(),
      ));
    }
    if (_disposed) return;
    list.sort((a, b) => b.modified.compareTo(a.modified));
    recordings.value = list;
  }

  // --- Permission ---

  Future<void> checkPermission() async {
    if (_disposed) return;
    isLoading.value = true;
    error.value = null;
    try {
      final status = await _vani.permission.checkPermission();
      if (_disposed) return;
      permissionStatus.value = status;
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    } finally {
      if (!_disposed) isLoading.value = false;
    }
  }

  Future<void> requestPermission() async {
    if (_disposed) return;
    isLoading.value = true;
    error.value = null;
    try {
      final status = await _vani.permission.requestPermission();
      if (_disposed) return;
      permissionStatus.value = status;
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    } finally {
      if (!_disposed) isLoading.value = false;
    }
  }

  // --- Capture ---

  Future<void> startCapture() async {
    if (_disposed) return;
    // Double-tap / concurrent-operation guard: never start while another
    // model operation, stop flush, or capture setup is in flight.
    if (isCapturing.value ||
        isLoading.value ||
        _modelOperation ||
        _stoppingCapture) {
      return;
    }
    isLoading.value = true;
    error.value = null;
    try {
      // Ensure microphone permission BEFORE any capture/transcription setup —
      // otherwise startCapture throws SecurityException and we'd have to unwind
      // a half-started session. Request it (shows the OS dialog) if needed.
      if (permissionStatus.value != plugin.MicPermissionStatus.granted) {
        final status = await _vani.permission.requestPermission();
        if (_disposed) return;
        permissionStatus.value = status;
        if (status != plugin.MicPermissionStatus.granted) {
          error.value =
              status == plugin.MicPermissionStatus.deniedForever ||
                  status == plugin.MicPermissionStatus.restricted
              ? 'Microphone access is blocked — enable it in Settings.'
              : 'Microphone permission is required to record.';
          return; // the finally below resets isLoading
        }
      }

      // A previous stop-flush can still be draining after stopCapture's UI
      // timeout; wait for it before starting a new live session.
      await _waitForLiveSessionToStop();
      if (_disposed) return;

      // Always write a file when transcribing so the transcript's chunk links
      // can play back exactly the audio that was transcribed (the transcript is
      // useless to replay without its source recording).
      final willTranscribe =
          transcribeWhileRecording.value && modelLoaded.value;
      String? filePath;
      if (saveToFile.value || willTranscribe) {
        final dir = _recordingsDir ?? await _getRecordingsDir();
        if (_disposed) return;
        final ts = DateTime.now().millisecondsSinceEpoch;
        filePath = joinPath(dir.path, 'recording_$ts.wav');
        recordingFilePath.value = filePath;
      }

      pcmChunksReceived.value = 0;
      recordingSeconds.value = 0.0;
      speechSeconds.value = 0.0;
      _levelRing.clear();
      _speechRing.clear();
      _visualTimer
        ..reset()
        ..start();
      levelHistory.value = const [];
      speechHistory.value = const [];
      spectrumBins.value = const [];
      peakHold.value = 0.0;
      var capturedBytes = 0;
      _pcmSub = _vani.audio.pcmStream.listen((chunk) {
        if (_disposed) return;
        pcmChunksReceived.value++;
        capturedBytes += chunk.pcmData.length;
        recordingSeconds.value = capturedBytes / (selectedSampleRate.value * 2);
        _updateVisuals(chunk);
      });

      // Live transcription over the capture stream (feeds pcmStream straight
      // into VaniSpeech via the facade's transcribeStream).
      if (transcribeWhileRecording.value && modelLoaded.value) {
        liveTranscript.value = '';
        _liveSegments.clear();
        transcriptSegments.value = const [];
        partialSegment.value = null;
        totalInferenceMs.value = 0;
        // New transcript — the previous transcript's source no longer applies;
        // it becomes playable again once this recording is finalized on stop.
        transcriptSourceFile.value = null;
        playingChunkStart.value = null;
        _transcriptSub = _vani
            .transcribeStream(
              _vani.audio.pcmStream.map((c) => c.pcmData),
              sampleRate: selectedSampleRate.value,
            )
            .listen(
              (segment) {
                if (_disposed) return;
                // Final segments commit a card; non-final ones update the live tail.
                final text = segment.text.trim();
                if (segment.isFinal) {
                  if (text.isEmpty) {
                    partialSegment.value = null;
                    return;
                  }
                  _liveSegments.add(segment);
                  transcriptSegments.value = List.unmodifiable(_liveSegments);
                  partialSegment.value = null;
                  totalInferenceMs.value += segment.inferenceMs;
                  liveTranscript.value = _liveSegments
                      .map((s) => s.text.trim())
                      .join(' ')
                      .trim();
                } else {
                  partialSegment.value = text.isEmpty ? null : segment;
                }
              },
              onError: (Object e, StackTrace s) {
                if (_disposed) return;
                error.value = 'Live transcription failed: $e';
                partialSegment.value = null;
              },
            );
      }

      final session = await _vani.startRecording(
        sampleRate: selectedSampleRate.value,
        outputFile: filePath,
      );
      if (_disposed) {
        try {
          await session.stop();
        } catch (_) {}
        await _pcmSub?.cancel();
        _pcmSub = null;
        await _cancelLiveTranscription();
        return;
      }
      _session = session;
      isCapturing.value = true;
      isCapturePaused.value = false;
    } catch (e) {
      if (!_disposed) {
        error.value = e.toString();
        recordingFilePath.value = null;
      }
      await _pcmSub?.cancel();
      _pcmSub = null;
      // Ends the live session too, or VaniSpeech stays "transcribing".
      await _cancelLiveTranscription();
    } finally {
      if (!_disposed) isLoading.value = false;
    }
  }

  Future<void> stopCapture() async {
    if (_disposed || _stoppingCapture) return;
    if (!isCapturing.value &&
        _session == null &&
        _pcmSub == null &&
        _transcriptSub == null) {
      return;
    }
    _stoppingCapture = true;
    isLoading.value = true;
    try {
      // Stop the mic and finalize the WAV FIRST so recording halts immediately
      // and the UI updates right away — never blocked behind the (potentially
      // slow) transcription flush, which used to run before this.
      isCapturing.value = false;
      isCapturePaused.value = false;
      _visualTimer.stop();
      var bytesWritten = 0;
      try {
        bytesWritten = await _session?.stop() ?? 0;
      } catch (e) {
        if (!_disposed) error.value = e.toString();
      }
      _session = null;
      await _pcmSub?.cancel();
      _pcmSub = null;
      if (_disposed) {
        await _cancelLiveTranscription();
        return;
      }
      rmsLevel.value = 0.0;
      peakLevel.value = 0.0;
      peakHold.value = 0.0;
      scopeSamples.value = const [];
      spectrumBins.value = const [];
      isSpeechActive.value = false;

      // Tear down live transcription: cancel awaits the native flush of the
      // final segment. Bounded so a slow engine (e.g. whisper on an emulator)
      // can never wedge Stop; the teardown keeps running and model operations
      // await it before swapping engines.
      var teardownCompleted = false;
      final teardown = _cancelLiveTranscription().whenComplete(() {
        teardownCompleted = true;
      });
      try {
        await teardown.timeout(const Duration(seconds: 5), onTimeout: () {});
      } catch (_) {}
      if (_disposed) return;

      // Persist the recording + its transcript sidecar.
      final savedPath = recordingFilePath.value;
      if (savedPath != null) {
        recordingFilePath.value = null;
        if (bytesWritten > 0 && transcriptSegments.value.isNotEmpty) {
          transcriptSourceFile.value = savedPath;
          await _saveTranscriptSidecar(savedPath);
          if (_disposed) return;
        }
        // If native final flush finished after the 5s UI timeout, update the
        // sidecar once it lands (provided no newer session superseded it).
        if (!teardownCompleted && bytesWritten > 0) {
          unawaited(
            teardown.whenComplete(() async {
              if (_disposed) return;
              final activeSource = transcriptSourceFile.value;
              if ((activeSource == null || activeSource == savedPath) &&
                  transcriptSegments.value.isNotEmpty &&
                  File(savedPath).existsSync()) {
                transcriptSourceFile.value = savedPath;
                await _saveTranscriptSidecar(savedPath);
              }
            }),
          );
        }
        await refreshRecordings();
        if (_disposed) return;
        if (bytesWritten == 0 && error.value == null) {
          error.value = 'Recording saved, but no audio data was captured';
        }
      }
    } finally {
      _stoppingCapture = false;
      if (!_disposed) isLoading.value = false;
    }
  }

  /// Feeds the level meter, rolling waveform, oscilloscope, spectrum, and
  /// live VAD from a chunk. All the math runs in the shared C++ processor;
  /// Dart throttles heavy UI visuals (~30 fps) and downsamples for the scope.
  void _updateVisuals(plugin.PcmChunk chunk) {
    if (_disposed) return;
    try {
      final levels = _vani.processor.computeLevels(chunk.pcmData);
      rmsLevel.value = levels.rms;
      peakLevel.value = levels.peak;
      // Peak-hold with gentle decay per chunk.
      peakHold.value = math.max(levels.peak, peakHold.value * 0.95);

      // Energy VAD for the live UI (same threshold as detectSpeech).
      final rmsDb = levels.rms <= 0.0001
          ? -80.0
          : 20 * math.log(levels.rms) / math.ln10;
      final speech = rmsDb > vadThresholdDb;
      isSpeechActive.value = speech;
      if (speech && chunk.sampleRate > 0) {
        speechSeconds.value += chunk.pcmData.length / (2 * chunk.sampleRate);
      }

      const maxBars = 200;
      if (_levelRing.length >= maxBars) _levelRing.removeAt(0);
      if (_speechRing.length >= maxBars) _speechRing.removeAt(0);
      _levelRing.add(levels.rms);
      _speechRing.add(speech);

      if (_visualTimer.isRunning && _visualTimer.elapsedMilliseconds < 33) {
        return;
      }
      _visualTimer
        ..reset()
        ..start();

      levelHistory.value = List<double>.of(_levelRing, growable: false);
      speechHistory.value = List<bool>.of(_speechRing, growable: false);
      scopeSamples.value = _downsample(chunk.pcmData, 128);

      // C++ FFT over the tail of the chunk: 512-point → 256 bins.
      final spectrum = _vani.processor.computeSpectrum(chunk.pcmData, 512);
      spectrumBins.value = List<double>.generate(
        spectrum.length,
        (i) => spectrum[i].toDouble(),
        growable: false,
      );
    } catch (_) {}
  }

  /// Peak-preserving downsample of 16-bit PCM into [buckets] values (-1–1).
  static List<double> _downsample(Uint8List pcm, int buckets) {
    final samples = pcm.buffer.asInt16List(
      pcm.offsetInBytes,
      pcm.lengthInBytes ~/ 2,
    );
    if (samples.isEmpty) return const [];
    final out = List<double>.filled(math.min(buckets, samples.length), 0);
    final step = samples.length / out.length;
    for (var i = 0; i < out.length; i++) {
      final start = (i * step).floor();
      final end = math.min(((i + 1) * step).ceil(), samples.length);
      var extreme = 0;
      for (var j = start; j < end; j++) {
        if (samples[j].abs() > extreme.abs()) extreme = samples[j];
      }
      out[i] = extreme / 32768.0;
    }
    return out;
  }

  void pauseCapture() {
    if (_disposed || !isCapturing.value || isCapturePaused.value) return;
    _vani.audio.pauseCapture();
    isCapturePaused.value = true;
  }

  void resumeCapture() {
    if (_disposed || !isCapturing.value || !isCapturePaused.value) return;
    _vani.audio.resumeCapture();
    isCapturePaused.value = false;
  }

  // --- Replay ---

  Future<void> startReplay(String filePath) async {
    if (_disposed || _startingReplay) return;
    _startingReplay = true;
    // The native startReplay is a no-op while playing: stop first so
    // switching recordings actually switches the audio.
    try {
      if (isReplaying.value) await stopReplay();
      if (_disposed) return;
      isLoading.value = true;
      error.value = null;
      final info = _vani.processor.wavInfo(filePath);
      replayChunksReceived.value = 0;
      replayProgress.value = 0.0;
      replayPositionMs.value = 0;
      replayDurationMs.value = info.durationMs;
      replaySampleRate.value = info.sampleRate;
      replayFileBytes.value = File(filePath).lengthSync();
      _buildWaveformData(filePath);

      _replaySub = _vani.audio.replayStream.listen((chunk) {
        if (!_disposed) replayChunksReceived.value++;
      });

      await _vani.audio.startReplay(filePath);
      if (_disposed) {
        try {
          await _vani.audio.stopReplay();
        } catch (_) {}
        await _replaySub?.cancel();
        _replaySub = null;
        return;
      }
      isReplaying.value = true;
      isReplayPaused.value = false;
      replayFilePath.value = filePath;
    } catch (e) {
      if (!_disposed) {
        error.value = e.toString();
        replayFilePath.value = null;
      }
      await _replaySub?.cancel();
      _replaySub = null;
    } finally {
      _startingReplay = false;
      if (!_disposed) isLoading.value = false;
    }
  }

  Future<void> stopReplay() async {
    if (_disposed) return;
    try {
      await _vani.audio.stopReplay();
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    }
    await _replaySub?.cancel();
    _replaySub = null;
    if (_disposed) return;
    isReplaying.value = false;
    isReplayPaused.value = false;
    replayFilePath.value = null;
    replayProgress.value = 0.0;
    replayPositionMs.value = 0;
    replayDurationMs.value = 0;
    replayEnvelope.value = const [];
    replaySpeechFlags.value = const [];
    replaySpeechFraction.value = 0.0;
    replaySampleRate.value = 0;
    replayFileBytes.value = 0;
  }

  /// Seeks the active replay to [fraction] (0.0–1.0) of the file.
  Future<void> seekReplayToFraction(double fraction) async {
    if (_disposed) return;
    final durationMs = replayDurationMs.value;
    if (durationMs <= 0) return;
    final targetMs = (fraction.clamp(0.0, 1.0) * durationMs).round();
    // Optimistic UI update; the poll timer converges to the native position.
    replayPositionMs.value = targetMs;
    replayProgress.value = targetMs / durationMs;
    try {
      await _vani.audio.seekReplay(targetMs);
    } catch (e) {
      if (!_disposed) error.value = e.toString();
    }
  }

  /// Skips forward/backward by [deltaMs] (e.g. ±5000).
  Future<void> skipReplay(int deltaMs) async {
    if (_disposed) return;
    final durationMs = replayDurationMs.value;
    if (durationMs <= 0) return;
    final target = (replayPositionMs.value + deltaMs).clamp(0, durationMs);
    await seekReplayToFraction(target / durationMs);
  }

  /// Whole-file peak envelope + per-bucket speech flags for the replay
  /// waveform, via the streaming C++ file analyzers (no whole-file load).
  void _buildWaveformData(String filePath, {int buckets = 160}) {
    if (_disposed) return;
    try {
      replayEnvelope.value = _vani.processor
          .computePeaks(filePath, buckets)
          .toList();

      // 20 ms-window VAD, then majority-vote each envelope bucket.
      final flags = _vani.processor.detectSpeechFile(
        filePath,
        20,
        vadThresholdDb,
      );
      if (flags.isEmpty) {
        replaySpeechFlags.value = const [];
        replaySpeechFraction.value = 0.0;
        return;
      }
      replaySpeechFraction.value =
          flags.where((f) => f != 0).length / flags.length;
      final bucketFlags = List<bool>.generate(buckets, (b) {
        final start = b * flags.length ~/ buckets;
        final end = math.max((b + 1) * flags.length ~/ buckets, start + 1);
        var speech = 0;
        for (var i = start; i < end && i < flags.length; i++) {
          if (flags[i] != 0) speech++;
        }
        return speech * 2 >= (end - start);
      });
      replaySpeechFlags.value = bucketFlags;
    } catch (_) {
      replayEnvelope.value = const [];
      replaySpeechFlags.value = const [];
    }
  }

  void pauseReplay() {
    _vani.audio.pauseReplay();
    isReplayPaused.value = true;
  }

  void resumeReplay() {
    _vani.audio.resumeReplay();
    isReplayPaused.value = false;
  }

  Future<void> deleteRecording(File file) async {
    if (_disposed) return;
    if (isReplaying.value && replayFilePath.value == file.path) {
      await stopReplay();
      if (_disposed) return;
    }
    await file.delete();
    if (_disposed) return;
    // Remove the transcript sidecar too, and clear the workspace if it was
    // showing this recording's transcript.
    final sidecar = File(_sidecarPath(file.path));
    if (sidecar.existsSync()) await sidecar.delete();
    if (_disposed) return;
    if (transcriptSourceFile.value == file.path) {
      transcriptSourceFile.value = null;
      transcriptSegments.value = const [];
      _liveSegments.clear();
      partialSegment.value = null;
      playingChunkStart.value = null;
    }
    await refreshRecordings();
  }

  // --- Lifecycle ---

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelActiveDownload();
    _chunkStopEffect?.call();
    _chunkStopEffect = null;
    _replayPollTimer?.cancel();
    _permSub?.cancel();
    _pcmSub?.cancel();
    _replaySub?.cancel();
    _eventsSub?.cancel();
    unawaited(_cancelLiveTranscription());
    permissionStatus.dispose();
    isCapturing.dispose();
    isCapturePaused.dispose();
    saveToFile.dispose();
    recordingFilePath.dispose();
    pcmChunksReceived.dispose();
    rmsLevel.dispose();
    peakLevel.dispose();
    peakHold.dispose();
    levelHistory.dispose();
    speechHistory.dispose();
    spectrumBins.dispose();
    isSpeechActive.dispose();
    scopeSamples.dispose();
    recordingSeconds.dispose();
    isReplaying.dispose();
    isReplayPaused.dispose();
    replayFilePath.dispose();
    replayChunksReceived.dispose();
    replayEnvelope.dispose();
    replaySpeechFlags.dispose();
    replaySpeechFraction.dispose();
    replaySampleRate.dispose();
    replayFileBytes.dispose();
    speechSeconds.dispose();
    replayProgress.dispose();
    replayPositionMs.dispose();
    replayDurationMs.dispose();
    recordings.dispose();
    modelLoaded.dispose();
    models.dispose();
    modelKind.dispose();
    availableEngines.dispose();
    activeEngine.dispose();
    activeModelId.dispose();
    customModelPath.dispose();
    installedModelIds.dispose();
    downloadingModelId.dispose();
    modelDownloadProgress.dispose();
    switchingModelId.dispose();
    switchingModelLabel.dispose();
    liveTranscript.dispose();
    transcriptSourceFile.dispose();
    transcribeWhileRecording.dispose();
    transcriptSegments.dispose();
    partialSegment.dispose();
    totalInferenceMs.dispose();
    playingChunkStart.dispose();
    replaySpeed.dispose();
    inputDevices.dispose();
    selectedInputDevice.dispose();
    selectedSampleRate.dispose();
    isLoading.dispose();
    error.dispose();
  }
}
