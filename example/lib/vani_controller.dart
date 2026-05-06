import 'dart:async';

import 'package:nitro_vani/nitro_vani.dart' as plugin;
import 'package:signals_flutter/signals_flutter.dart';

class VaniController {
  VaniController() {
    _init();
  }

  final _vani = plugin.NitroVani.instance;

  // --- Signals (observable state) ---
  final permissionStatus = signal<plugin.MicPermissionStatus>(
    plugin.MicPermissionStatus.notDetermined,
  );
  final isCapturing = signal(false);
  final isPaused = signal(false);
  final isLoading = signal(false);
  final error = signal<String?>(null);
  final pcmChunksReceived = signal(0);
  final lastChunkTimestampMs = signal<int?>(null);
  final selectedSampleRate = signal(16000);

  // --- Stream subscriptions ---
  StreamSubscription<plugin.MicPermissionStatus>? _permSub;
  StreamSubscription<plugin.PcmChunk>? _pcmSub;

  void _init() async {
    try {
      permissionStatus.value = await _vani.checkPermission();
    } catch (_) {}
    _permSub = _vani.permissionStream.listen((s) {
      permissionStatus.value = s;
    });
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
      await _vani.startCapture(selectedSampleRate.value);
      isCapturing.value = true;
      isPaused.value = false;
      pcmChunksReceived.value = 0;
      lastChunkTimestampMs.value = null;

      _pcmSub = _vani.pcmStream.listen((chunk) {
        pcmChunksReceived.value++;
        lastChunkTimestampMs.value = chunk.timestampMs;
      });
    } catch (e) {
      error.value = e.toString();
    } finally {
      isLoading.value = false;
    }
  }

  void stopCapture() {
    _vani.stopCapture();
    _pcmSub?.cancel();
    _pcmSub = null;
    isCapturing.value = false;
    isPaused.value = false;
  }

  void pauseCapture() {
    _vani.pauseCapture();
    isPaused.value = true;
  }

  void resumeCapture() {
    _vani.resumeCapture();
    isPaused.value = false;
  }

  // --- Lifecycle ---

  void dispose() {
    _permSub?.cancel();
    _pcmSub?.cancel();
    permissionStatus.dispose();
    isCapturing.dispose();
    isPaused.dispose();
    isLoading.dispose();
    error.dispose();
    pcmChunksReceived.dispose();
    lastChunkTimestampMs.dispose();
    selectedSampleRate.dispose();
  }
}
