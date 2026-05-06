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
  StreamSubscription<plugin.MicPermissionStatus>? _permSub;
  StreamSubscription<plugin.PcmChunk>? _pcmSub;
  StreamSubscription<plugin.PcmChunk>? _replaySub;
  Directory? _recordingsDir;

  void _init() async {
    try {
      permissionStatus.value = await _vani.checkPermission();
    } catch (_) {}
    _permSub = _vani.permissionStream.listen((s) {
      permissionStatus.value = s;
    });
    // Poll for replay completion
    _startReplayPolling();
    _recordingsDir = await _getRecordingsDir();
    await refreshRecordings();
  }

  void _startReplayPolling() {
    Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (isReplaying.value && !_vani.isReplaying) {
        isReplaying.value = false;
        isReplayPaused.value = false;
        replayFilePath.value = null;
        print('[VaniController] replay completed (polled)');
      }
    });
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
      permissionStatus.value = await _vani.checkPermission();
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
      permissionStatus.value = await _vani.requestPermission();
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

      await _vani.startCapture(
        selectedSampleRate.value,
        outputFile: filePath,
      );
      isCapturing.value = true;
      isCapturepaused.value = false;
      pcmChunksReceived.value = 0;

      _pcmSub = _vani.pcmStream.listen((chunk) {
        pcmChunksReceived.value++;
      });
    } catch (e) {
      error.value = e.toString();
      recordingFilePath.value = null;
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> stopCapture() async {
    _vani.stopCapture();
    _pcmSub?.cancel();
    _pcmSub = null;
    isCapturing.value = false;
    isCapturepaused.value = false;
    if (saveToFile.value && recordingFilePath.value != null) {
      recordingFilePath.value = null;
      await refreshRecordings();
    }
  }

  void pauseCapture() {
    _vani.pauseCapture();
    isCapturepaused.value = true;
  }

  void resumeCapture() {
    _vani.resumeCapture();
    isCapturepaused.value = false;
  }

  // --- Replay ---

  Future<void> startReplay(String filePath) async {
    isLoading.value = true;
    error.value = null;
    try {
      final file = File(filePath);
      if (!file.existsSync()) {
        throw Exception('File not found: $filePath');
      }
      final size = file.lengthSync();
      error.value = 'Playing: ${file.path.split('/').last} ($size bytes)';
      
      await _vani.startReplay(filePath);
      isReplaying.value = true;
      isReplayPaused.value = false;
      replayFilePath.value = filePath;
    } catch (e) {
      error.value = e.toString();
      replayFilePath.value = null;
    } finally {
      isLoading.value = false;
    }
  }

  void stopReplay() {
    _vani.stopReplay();
    isReplaying.value = false;
    isReplayPaused.value = false;
    replayFilePath.value = null;
  }

  void pauseReplay() {
    _vani.pauseReplay();
    isReplayPaused.value = true;
  }

  void resumeReplay() {
    _vani.resumeReplay();
    isReplayPaused.value = false;
  }

  Future<void> deleteRecording(File file) async {
    if (isReplaying.value && replayFilePath.value == file.path) stopReplay();
    await file.delete();
    await refreshRecordings();
  }

  // --- Lifecycle ---

  void dispose() {
    _permSub?.cancel();
    _pcmSub?.cancel();
    _replaySub?.cancel();
    permissionStatus.dispose();
    isCapturing.dispose();
    isCapturepaused.dispose();
    saveToFile.dispose();
    recordingFilePath.dispose();
    pcmChunksReceived.dispose();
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
