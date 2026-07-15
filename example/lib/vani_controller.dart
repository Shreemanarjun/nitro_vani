import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:path_provider/path_provider.dart';
import 'package:signals_flutter/signals_flutter.dart';

class VaniController {
  VaniController() {
    _init();
  }

  final _vani = plugin.NitroVani.instance;

  // --- Permission ---
  final permissionStatus = signal<plugin.MicPermissionStatus>(
    plugin.MicPermissionStatus.notDetermined,
  );

  // --- Capture ---
  final isCapturing = signal(false);
  final isCapturepaused = signal(false);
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

  // --- Transcription ---
  final modelLoaded = signal(false);

  /// Which model is active: the bundled reference segmenter or whisper tiny.
  final modelKind = signal('Reference (bundled)');

  /// Model download progress (0.0–1.0), or null when not downloading.
  final modelDownloadProgress = signal<double?>(null);

  /// Whisper tiny.en, quantized (~31 MB) — real on-device speech-to-text.
  static const _whisperModelUrl =
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-tiny.en-q5_1.bin';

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

  /// Start-ms of the transcript chunk currently being played back from the
  /// paragraph links, or null. Playing another chunk supersedes this one.
  final playingChunkStart = signal<int?>(null);
  int _playingChunkEndMs = 0;
  // True while a chunk is being (re)seeked. The auto-stop watcher ignores
  // transient positions during this window so a stale pre-seek position (from
  // the 100ms poll timer) can't instantly stop the newly-selected chunk.
  bool _chunkSeeking = false;
  void Function()? _chunkStopEffect;

  StreamSubscription<plugin.TranscriptSegment>? _transcriptSub;
  final _liveSegments = <plugin.TranscriptSegment>[];

  // --- Replay ---
  final isReplaying = signal(false);
  final isReplayPaused = signal(false);
  final replayFilePath = signal<String?>(null);
  final replayChunksReceived = signal(0);
  final recordings = signal<List<File>>([]);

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
  plugin.RecordingSession? _session;
  StreamSubscription<plugin.MicPermissionStatus>? _permSub;
  StreamSubscription<plugin.PcmChunk>? _pcmSub;
  StreamSubscription<plugin.PcmChunk>? _replaySub;
  StreamSubscription<plugin.AudioSessionEvent>? _eventsSub;
  Timer? _replayPollTimer;
  Directory? _recordingsDir;

  void _init() async {
    try {
      permissionStatus.value = await _vani.permission.checkPermission();
    } catch (_) {}
    _permSub = _vani.permission.permissionStream.listen((s) {
      permissionStatus.value = s;
    });
    // Drives the player position from the native getter and detects natural
    // end-of-file completion.
    _replayPollTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!isReplaying.value) return;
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
      final disruptive = event == plugin.AudioSessionEvent.interruptionBegan ||
          event == plugin.AudioSessionEvent.deviceDisconnected;
      if (disruptive && isCapturing.value && !isCapturepaused.value) {
        pauseCapture();
        error.value = 'Recording paused — audio session was interrupted';
      }
      if (disruptive && isReplaying.value && !isReplayPaused.value) {
        pauseReplay();
      }
    });
    await loadInputDevices();
    await _loadInitialModel();
    _recordingsDir = await _getRecordingsDir();
    await refreshRecordings();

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

  /// Picks the best available model at startup:
  ///  1. a previously-downloaded whisper model (real words on a whisper build);
  ///  2. otherwise the bundled reference segmenter.
  /// On a whisper-enabled native build the reference placeholder is not a valid
  /// whisper model, so `loadModel` fails there — that's expected. Instead of
  /// dead-ending, the whisper tiny model is auto-fetched in the background so
  /// the app works on first launch (progress shows in the UI).
  Future<void> _loadInitialModel() async {
    final dir = await getApplicationSupportDirectory();
    final whisper = File('${dir.path}/ggml-tiny.en-q5_1.bin');
    if (whisper.existsSync() && whisper.lengthSync() > 1000000) {
      try {
        modelLoaded.value = await _vani.speech.loadModel(whisper.path);
        modelKind.value = 'Whisper tiny.en';
        return;
      } catch (_) {
        // fall through to the bundled reference
      }
    }
    try {
      final bytes = await rootBundle.load('assets/models/vani_reference.model');
      final file = File('${dir.path}/vani_reference.model');
      await file.writeAsBytes(bytes.buffer.asUint8List(), flush: true);
      modelLoaded.value = await _vani.speech.loadModel(file.path);
      modelKind.value = 'Reference (bundled)';
    } catch (_) {
      // Whisper-enabled build: the 5 KB placeholder isn't a real GGML model, so
      // whisper rejects it. Auto-download the real tiny model in the background
      // (the UI shows progress; if it fails, the user can retry via the button).
      modelLoaded.value = false;
      modelKind.value = 'Fetching Whisper tiny…';
      unawaited(downloadAndUseWhisper());
    }
  }

  /// Downloads whisper tiny.en (once) and loads it for real speech-to-text.
  /// Note: real recognized text also requires the native library to be built
  /// with `-DVANI_WITH_WHISPER=ON` (see README); otherwise the reference
  /// segmenter runs regardless of which model file is loaded.
  Future<void> downloadAndUseWhisper() async {
    if (modelDownloadProgress.value != null) return;
    error.value = null;
    try {
      final dir = await getApplicationSupportDirectory();
      final file = File('${dir.path}/ggml-tiny.en-q5_1.bin');
      if (!file.existsSync() || file.lengthSync() < 1000000) {
        modelDownloadProgress.value = 0;
        final client = HttpClient();
        final request = await client.getUrl(Uri.parse(_whisperModelUrl));
        final response = await request.close();
        final total = response.contentLength;
        final sink = file.openWrite();
        var received = 0;
        await for (final chunk in response) {
          received += chunk.length;
          sink.add(chunk);
          if (total > 0) modelDownloadProgress.value = received / total;
        }
        await sink.close();
        client.close();
      }
      modelDownloadProgress.value = null;
      modelLoaded.value = await _vani.speech.loadModel(file.path);
      modelKind.value = 'Whisper tiny.en';
    } catch (e) {
      error.value = 'Whisper model download failed: $e';
      modelDownloadProgress.value = null;
      if (!modelLoaded.value) modelKind.value = 'None — tap "Use Whisper tiny"';
    }
  }

  /// Plays a transcript chunk from the paragraph links. A chunk's timestamps
  /// are ms from the start of [transcriptSourceFile] — the exact recording the
  /// transcript was produced from — so this seeks THAT file to the chunk and
  /// plays it, auto-stopping at the chunk's end ([_chunkStopEffect]). Tapping
  /// another chunk supersedes this one — the playhead moves to the new chunk,
  /// so only one ever plays. No-op while capturing or when the transcript has
  /// no saved source file.
  Future<bool> playChunk(int startMs, int endMs) async {
    if (isCapturing.value) return false;
    // Play the EXACT recording this transcript was produced from — not just the
    // newest file — so the audio matches the transcribed words.
    final path = transcriptSourceFile.value;
    if (path == null || !File(path).existsSync()) return false;
    _chunkSeeking = true;
    try {
      if (replayFilePath.value != path) {
        await startReplay(path); // loads + begins playing from 0
      }
      final durationMs = replayDurationMs.value;
      if (durationMs <= 0) return false;
      _playingChunkEndMs = endMs;
      await seekReplayToFraction((startMs / durationMs).clamp(0.0, 1.0));
      if (isReplayPaused.value) resumeReplay();
      // Arm the auto-stop only after the seek settled at the chunk start, so a
      // stale pre-seek position can't stop it immediately.
      replayPositionMs.value = startMs;
      playingChunkStart.value = startMs;
      return true;
    } catch (_) {
      playingChunkStart.value = null;
      return false;
    } finally {
      _chunkSeeking = false;
    }
  }

  /// Stops chunk playback started from the transcript links.
  Future<void> stopChunkPlayback() async {
    playingChunkStart.value = null;
    await stopReplay();
  }

  // --- Transcript persistence (JSON sidecar next to the WAV) ---

  /// `recording_x.wav` → `recording_x.json`.
  String _sidecarPath(String wavPath) => wavPath.endsWith('.wav')
      ? '${wavPath.substring(0, wavPath.length - 4)}.json'
      : '$wavPath.json';

  /// True if [wavPath] has a stored transcript sidecar.
  bool hasStoredTranscript(String wavPath) =>
      File(_sidecarPath(wavPath)).existsSync();

  /// Writes the current transcript (segments with timing, confidence, and
  /// per-segment engine latency) plus session metadata next to [wavPath].
  Future<void> _saveTranscriptSidecar(String wavPath) async {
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
      final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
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
    await loadRecordingTranscript(wavPath);
    await startReplay(wavPath);
  }

  Future<void> loadInputDevices() async {
    try {
      inputDevices.value = await _vani.audio.getInputDevices();
    } catch (_) {
      inputDevices.value = null;
    }
  }

  Future<void> selectInputDevice(String deviceId) async {
    try {
      await _vani.audio.setInputDevice(deviceId);
      selectedInputDevice.value = deviceId;
    } catch (e) {
      error.value = e.toString();
    }
  }

  Future<void> openSettings() async {
    try {
      await _vani.permission.openSettings();
    } catch (e) {
      error.value = e.toString();
    }
  }

  static const _speedSteps = [1.0, 1.25, 1.5, 2.0, 0.5, 0.75];

  Future<void> cycleReplaySpeed() async {
    final index = _speedSteps.indexOf(replaySpeed.value);
    final next = _speedSteps[(index + 1) % _speedSteps.length];
    try {
      await _vani.audio.setReplaySpeed(next);
      replaySpeed.value = next;
    } catch (e) {
      error.value = e.toString();
    }
  }

  Future<Directory> _getRecordingsDir() async {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/recordings');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  Future<void> refreshRecordings() async {
    final dir = _recordingsDir;
    if (dir == null) return;
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.wav'))
        .toList()
      ..sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    recordings.value = files;
  }

  // --- Permission ---

  Future<void> checkPermission() async {
    isLoading.value = true;
    error.value = null;
    try {
      permissionStatus.value = await _vani.permission.checkPermission();
    } catch (e) {
      error.value = e.toString();
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> requestPermission() async {
    isLoading.value = true;
    error.value = null;
    try {
      permissionStatus.value = await _vani.permission.requestPermission();
    } catch (e) {
      error.value = e.toString();
    } finally {
      isLoading.value = false;
    }
  }

  // --- Capture ---

  Future<void> startCapture() async {
    isLoading.value = true;
    error.value = null;
    try {
      // Always write a file when transcribing so the transcript's chunk links
      // can play back exactly the audio that was transcribed (the transcript is
      // useless to replay without its source recording).
      final willTranscribe =
          transcribeWhileRecording.value && modelLoaded.value;
      String? filePath;
      if (saveToFile.value || willTranscribe) {
        final dir = _recordingsDir ?? await _getRecordingsDir();
        final ts = DateTime.now().millisecondsSinceEpoch;
        filePath = '${dir.path}/recording_$ts.wav';
        recordingFilePath.value = filePath;
      }

      pcmChunksReceived.value = 0;
      recordingSeconds.value = 0.0;
      speechSeconds.value = 0.0;
      levelHistory.value = const [];
      speechHistory.value = const [];
      spectrumBins.value = const [];
      peakHold.value = 0.0;
      var capturedBytes = 0;
      _pcmSub = _vani.audio.pcmStream.listen((chunk) {
        pcmChunksReceived.value++;
        capturedBytes += chunk.pcmData.length;
        recordingSeconds.value =
            capturedBytes / (selectedSampleRate.value * 2);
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
            .listen((segment) {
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
            liveTranscript.value =
                _liveSegments.map((s) => s.text.trim()).join(' ').trim();
          } else {
            partialSegment.value = text.isEmpty ? null : segment;
          }
        });
      }

      _session = await _vani.startRecording(
        sampleRate: selectedSampleRate.value,
        outputFile: filePath,
      );
      isCapturing.value = true;
      isCapturepaused.value = false;
    } catch (e) {
      error.value = e.toString();
      recordingFilePath.value = null;
      await _pcmSub?.cancel();
      _pcmSub = null;
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> stopCapture() async {
    isLoading.value = true;
    // Tear down live transcription first so the source stream ends cleanly.
    await _transcriptSub?.cancel();
    _transcriptSub = null;
    try {
      final bytesWritten = await _session?.stop() ?? 0;
      _session = null;
      final savedPath = recordingFilePath.value;
      if (savedPath != null) {
        error.value = null;
        recordingFilePath.value = null;
        // This finalized WAV is exactly the audio that was transcribed — make
        // the transcript's chunk links play it, and persist the transcript as a
        // JSON sidecar next to the WAV so it can be reopened later.
        if (bytesWritten > 0 && transcriptSegments.value.isNotEmpty) {
          transcriptSourceFile.value = savedPath;
          await _saveTranscriptSidecar(savedPath);
        }
        await refreshRecordings();
        if (bytesWritten == 0) {
          error.value = 'Recording saved, but no audio data was captured';
        }
      }
    } catch (e) {
      error.value = e.toString();
    } finally {
      await _pcmSub?.cancel();
      _pcmSub = null;
      isCapturing.value = false;
      isCapturepaused.value = false;
      rmsLevel.value = 0.0;
      peakLevel.value = 0.0;
      peakHold.value = 0.0;
      scopeSamples.value = const [];
      spectrumBins.value = const [];
      isSpeechActive.value = false;
      isLoading.value = false;
    }
  }

  /// Feeds the level meter, rolling waveform, oscilloscope, spectrum, and
  /// live VAD from a chunk. All the math runs in the shared C++ processor;
  /// Dart only downsamples for the scope path.
  void _updateVisuals(plugin.PcmChunk chunk) {
    try {
      final levels = _vani.processor.computeLevels(chunk.pcmData);
      rmsLevel.value = levels.rms;
      peakLevel.value = levels.peak;
      // Peak-hold with gentle decay per chunk.
      peakHold.value = math.max(levels.peak, peakHold.value * 0.95);

      // Energy VAD for the live UI (same threshold as detectSpeech).
      final rmsDb =
          levels.rms <= 0.0001 ? -80.0 : 20 * math.log(levels.rms) / math.ln10;
      final speech = rmsDb > vadThresholdDb;
      isSpeechActive.value = speech;
      if (speech && chunk.sampleRate > 0) {
        speechSeconds.value +=
            chunk.pcmData.length / (2 * chunk.sampleRate);
      }

      const maxBars = 200;
      final history = [...levelHistory.value, levels.rms];
      final flags = [...speechHistory.value, speech];
      final overflow = history.length - maxBars;
      levelHistory.value =
          overflow > 0 ? history.sublist(overflow) : history;
      speechHistory.value = overflow > 0 ? flags.sublist(overflow) : flags;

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
    _vani.audio.pauseCapture();
    isCapturepaused.value = true;
  }

  void resumeCapture() {
    _vani.audio.resumeCapture();
    isCapturepaused.value = false;
  }

  // --- Replay ---

  Future<void> startReplay(String filePath) async {
    isLoading.value = true;
    error.value = null;
    try {
      final info = _vani.processor.wavInfo(filePath);
      replayChunksReceived.value = 0;
      replayProgress.value = 0.0;
      replayPositionMs.value = 0;
      replayDurationMs.value = info.durationMs;
      replaySampleRate.value = info.sampleRate;
      replayFileBytes.value = File(filePath).lengthSync();
      _buildWaveformData(filePath, info.sampleRate);

      _replaySub = _vani.audio.replayStream.listen((chunk) {
        replayChunksReceived.value++;
      });

      await _vani.audio.startReplay(filePath);
      isReplaying.value = true;
      isReplayPaused.value = false;
      replayFilePath.value = filePath;
      error.value =
          'Playing ${filePath.split('/').last} — ${info.durationMs} ms @ ${info.sampleRate} Hz';
    } catch (e) {
      error.value = e.toString();
      replayFilePath.value = null;
      await _replaySub?.cancel();
      _replaySub = null;
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> stopReplay() async {
    try {
      await _vani.audio.stopReplay();
    } catch (e) {
      error.value = e.toString();
    }
    await _replaySub?.cancel();
    _replaySub = null;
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
    final durationMs = replayDurationMs.value;
    if (durationMs <= 0) return;
    final targetMs = (fraction.clamp(0.0, 1.0) * durationMs).round();
    // Optimistic UI update; the poll timer converges to the native position.
    replayPositionMs.value = targetMs;
    replayProgress.value = targetMs / durationMs;
    try {
      await _vani.audio.seekReplay(targetMs);
    } catch (e) {
      error.value = e.toString();
    }
  }

  /// Skips forward/backward by [deltaMs] (e.g. ±5000).
  Future<void> skipReplay(int deltaMs) async {
    final durationMs = replayDurationMs.value;
    if (durationMs <= 0) return;
    final target =
        (replayPositionMs.value + deltaMs).clamp(0, durationMs);
    await seekReplayToFraction(target / durationMs);
  }

  /// Whole-file peak envelope + per-bucket speech flags for the replay
  /// waveform, via the shared C++ WAV reader and energy VAD.
  void _buildWaveformData(String filePath, int sampleRate,
      {int buckets = 160}) {
    try {
      final pcm = _vani.processor.wavReadPcm(filePath);
      replayEnvelope.value =
          _downsample(pcm, buckets).map((v) => v.abs()).toList();

      // 20 ms-window VAD, then majority-vote each envelope bucket.
      final flags = _vani.processor
          .detectSpeech(pcm, sampleRate, 20, vadThresholdDb);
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
    if (isReplaying.value && replayFilePath.value == file.path) {
      await stopReplay();
    }
    await file.delete();
    // Remove the transcript sidecar too, and clear the workspace if it was
    // showing this recording's transcript.
    final sidecar = File(_sidecarPath(file.path));
    if (sidecar.existsSync()) await sidecar.delete();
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
    _chunkStopEffect?.call();
    _replayPollTimer?.cancel();
    _permSub?.cancel();
    _pcmSub?.cancel();
    _replaySub?.cancel();
    _eventsSub?.cancel();
    _transcriptSub?.cancel();
    permissionStatus.dispose();
    isCapturing.dispose();
    isCapturepaused.dispose();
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
    modelKind.dispose();
    modelDownloadProgress.dispose();
    liveTranscript.dispose();
    transcriptSourceFile.dispose();
    transcribeWhileRecording.dispose();
    replaySpeed.dispose();
    inputDevices.dispose();
    selectedInputDevice.dispose();
    selectedSampleRate.dispose();
    isLoading.dispose();
    error.dispose();
  }
}
