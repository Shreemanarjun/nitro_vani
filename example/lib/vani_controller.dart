import 'dart:async';
import 'dart:io';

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

  // --- Replay ---
  final isReplaying = signal(false);
  final isReplayPaused = signal(false);
  final replayFilePath = signal<String?>(null);
  final replayChunksReceived = signal(0);
  final recordings = signal<List<File>>([]);

  // --- Shared ---
  final selectedSampleRate = signal(16000);
  final isLoading = signal(false);
  final error = signal<String?>(null);

  // --- Internals ---
  plugin.RecordingSession? _session;
  StreamSubscription<plugin.MicPermissionStatus>? _permSub;
  StreamSubscription<plugin.PcmChunk>? _pcmSub;
  StreamSubscription<plugin.PcmChunk>? _replaySub;
  Timer? _replayPollTimer;
  Directory? _recordingsDir;

  void _init() async {
    try {
      permissionStatus.value = await _vani.permission.checkPermission();
    } catch (_) {}
    _permSub = _vani.permission.permissionStream.listen((s) {
      permissionStatus.value = s;
    });
    // Poll for natural replay completion (end of file).
    _replayPollTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (isReplaying.value && !_vani.audio.isReplaying) {
        isReplaying.value = false;
        isReplayPaused.value = false;
        replayFilePath.value = null;
      }
    });
    _recordingsDir = await _getRecordingsDir();
    await refreshRecordings();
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
      String? filePath;
      if (saveToFile.value) {
        final dir = _recordingsDir ?? await _getRecordingsDir();
        final ts = DateTime.now().millisecondsSinceEpoch;
        filePath = '${dir.path}/recording_$ts.wav';
        recordingFilePath.value = filePath;
      }

      pcmChunksReceived.value = 0;
      _pcmSub = _vani.audio.pcmStream.listen((chunk) {
        pcmChunksReceived.value++;
        // Shared C++ level metering drives the UI meter.
        try {
          final levels = _vani.processor.computeLevels(chunk.pcmData);
          rmsLevel.value = levels.rms;
          peakLevel.value = levels.peak;
        } catch (_) {}
      });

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
    try {
      final bytesWritten = await _session?.stop() ?? 0;
      _session = null;
      if (recordingFilePath.value != null) {
        error.value = null;
        recordingFilePath.value = null;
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
      isLoading.value = false;
    }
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
    await refreshRecordings();
  }

  // --- Lifecycle ---

  void dispose() {
    _replayPollTimer?.cancel();
    _permSub?.cancel();
    _pcmSub?.cancel();
    _replaySub?.cancel();
    permissionStatus.dispose();
    isCapturing.dispose();
    isCapturepaused.dispose();
    saveToFile.dispose();
    recordingFilePath.dispose();
    pcmChunksReceived.dispose();
    rmsLevel.dispose();
    peakLevel.dispose();
    isReplaying.dispose();
    isReplayPaused.dispose();
    replayFilePath.dispose();
    replayChunksReceived.dispose();
    recordings.dispose();
    selectedSampleRate.dispose();
    isLoading.dispose();
    error.dispose();
  }
}
