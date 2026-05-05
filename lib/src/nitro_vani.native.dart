import 'dart:typed_data';

import 'package:nitro/nitro.dart';

part 'nitro_vani.g.dart';

@NitroModule(
  ios: NativeImpl.swift,
  android: NativeImpl.kotlin,
  macos: NativeImpl.swift,
  windows: NativeImpl.cpp,
  linux: NativeImpl.cpp,
)
abstract class NitroVani extends HybridObject {
  static final NitroVani instance = _NitroVaniImpl();

  double add(double a, double b);

  @nitroAsync
  Future<String> getGreeting(String name);

  // --- Permissions ---
  @nitroAsync
  Future<MicPermissionStatus> checkPermission();
  @nitroAsync
  Future<MicPermissionStatus> requestPermission();

  // Emits when user changes permission from Settings mid-session
  @NitroStream(backpressure: Backpressure.block)
  Stream<MicPermissionStatus> get permissionStream;

  // --- Capture ---
  @nitroAsync
  Future<void> startCapture(int sampleRate);
  void stopCapture();
  void pauseCapture();
  void resumeCapture();

  // --- PCM out ---
  @NitroStream(backpressure: Backpressure.dropLatest)
  Stream<PcmChunk> get pcmStream;

  // --- State ---
  bool get isCapturing;
  MicPermissionStatus get currentPermissionStatus;
}

@HybridEnum()
enum MicPermissionStatus {
  granted,
  denied,
  deniedForever, // Android "Don't ask again" / iOS permanently denied
  restricted, // iOS parental controls
  notDetermined,
}

@HybridStruct(zeroCopy: ['pcmData'])
class PcmChunk {
  PcmChunk({
    required this.pcmData,
    required this.timestampMs,
    required this.sampleRate,
  });

  @ZeroCopy()
  final Uint8List pcmData; // raw 16-bit PCM — zero copy
  final int timestampMs; // wall-clock ms
  final int sampleRate; // always 16000
}
