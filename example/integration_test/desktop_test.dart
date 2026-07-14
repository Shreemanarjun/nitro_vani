// Desktop (Windows/Linux/macOS) integration tests for nitro_vani.
//
// Run with: flutter test integration_test/desktop_test.dart -d <windows|linux|macos>
//
// CI machines usually have no audio hardware — set NITRO_VANI_NULL_AUDIO=1 so
// the miniaudio backend falls back to the null device (silent capture,
// swallowed playback). Assertions therefore check cadence and state, never
// amplitude.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nitro_vani/nitro_vani.dart';

Uint8List sinePcm({
  int sampleRate = 16000,
  int ms = 500,
  double amplitude = 0.5,
  double frequency = 440,
}) {
  final sampleCount = sampleRate * ms ~/ 1000;
  final data = Int16List(sampleCount);
  for (var i = 0; i < sampleCount; i++) {
    data[i] =
        (amplitude * 32767 * math.sin(2 * math.pi * frequency * i / sampleRate))
            .round();
  }
  return data.buffer.asUint8List();
}

String tmpPath(String name) =>
    '${Directory.systemTemp.path}${Platform.pathSeparator}nitro_vani_test_$name';

/// With --dart-define=CI=true, capture tests tolerate a clean device-open
/// failure (macOS runners without mic/TCC). Windows/Linux CI uses
/// NITRO_VANI_NULL_AUDIO=1 instead, where capture always succeeds.
const bool isCi = bool.fromEnvironment('CI');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final vani = NitroVani.instance;

  Future<bool> startCaptureOrSkip(int sampleRate) async {
    try {
      await vani.audio.startCapture(sampleRate);
      return true;
    } catch (_) {
      if (!isCi) rethrow;
      expect(vani.audio.isCapturing, isFalse,
          reason: 'a failed startCapture must leave state consistent');
      return false;
    }
  }

  test('all three module bridges load', () async {
    expect(VaniPermission.instance, isNotNull);
    expect(VaniAudio.instance, isNotNull);
    expect(VaniProcessor.instance, isNotNull);
    expect(VaniAudio.instance.isCapturing, isFalse);
    expect(VaniAudio.instance.isReplaying, isFalse);
  });

  test('desktop permission is always granted', () async {
    if (Platform.isMacOS || Platform.isIOS || Platform.isAndroid) {
      // Prompting platforms — only assert the API works here. The Patrol
      // suite covers the full grant flow on Android; CI pre-grants via
      // `adb pm grant` / `simctl privacy`.
      expect(await vani.permission.checkPermission(), isA<MicPermissionStatus>());
      return;
    }
    expect(
      await vani.permission.checkPermission(),
      MicPermissionStatus.granted,
    );
    expect(
      await vani.permission.requestPermission(),
      MicPermissionStatus.granted,
    );
    expect(
      vani.permission.currentPermissionStatus,
      MicPermissionStatus.granted,
    );
  });

  test('capture delivers chunks (null backend delivers silence)', () async {
    final chunks = <PcmChunk>[];
    final sub = vani.audio.pcmStream.listen(chunks.add);

    if (!await startCaptureOrSkip(16000)) {
      await sub.cancel();
      return;
    }
    expect(vani.audio.isCapturing, isTrue);
    await Future<void>.delayed(const Duration(seconds: 3));
    await vani.audio.stopCapture();
    await sub.cancel();

    expect(vani.audio.isCapturing, isFalse);
    expect(chunks.length, greaterThanOrEqualTo(3));
    expect(chunks.first.sampleRate, 16000);
    expect(chunks.first.pcmData, isNotEmpty);
  });

  test('rapid start-stop does not crash or hang', () async {
    for (var i = 0; i < 10; i++) {
      if (!await startCaptureOrSkip(16000)) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await vani.audio.stopCapture();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(vani.audio.isCapturing, isFalse);
  });

  test('pause halts chunk emission, resume restarts it', () async {
    var count = 0;
    final sub = vani.audio.pcmStream.listen((_) => count++);

    if (!await startCaptureOrSkip(16000)) {
      await sub.cancel();
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(count, greaterThan(0));

    vani.audio.pauseCapture();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    final pausedCount = count;
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(count - pausedCount, lessThanOrEqualTo(1));

    vani.audio.resumeCapture();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(count, greaterThan(pausedCount));

    await vani.audio.stopCapture();
    await sub.cancel();
  });

  test('facade records a valid WAV end-to-end', () async {
    final path = tmpPath('recording.wav');
    final RecordingSession session;
    try {
      session = await vani.startRecording(sampleRate: 16000, outputFile: path);
    } catch (_) {
      if (!isCi) rethrow;
      // startRecording aborts the WAV writer on failure — no partial file.
      expect(File(path).existsSync(), isFalse);
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 1));
    final bytesWritten = await session.stop();

    expect(bytesWritten, greaterThan(0));
    final info = vani.processor.wavInfo(path);
    expect(info.sampleRate, 16000);
    expect(info.channels, 1);
    expect(info.bitsPerSample, 16);
    expect(info.dataBytes, bytesWritten);
    File(path).deleteSync();
  });

  test('processor WAV writer-reader round-trips exactly', () async {
    final pcm = sinePcm(amplitude: 0.5);
    final path = tmpPath('roundtrip.wav');

    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, pcm);
    final bytes = await vani.processor.wavWriterFinalize(handle);
    expect(bytes, pcm.length);

    final readBack = vani.processor.wavReadPcm(path);
    expect(readBack, equals(pcm));
    File(path).deleteSync();
  });

  test('computeLevels matches the analytic sine oracle', () async {
    final levels = vani.processor.computeLevels(sinePcm(amplitude: 0.5));
    expect(levels.peak, closeTo(0.5, 0.02));
    expect(levels.rms, closeTo(0.5 / math.sqrt2, 0.02));

    final silent = vani.processor.computeLevels(Uint8List(3200));
    expect(silent.rms, 0.0);
    expect(silent.peak, 0.0);

    final garbage = tmpPath('garbage.bin');
    File(garbage).writeAsBytesSync(List.filled(64, 42));
    expect(() => vani.processor.wavInfo(garbage), throwsA(anything));
    File(garbage).deleteSync();
  });

  test('resamplePcm16 halves and preserves sample counts', () async {
    final pcm = sinePcm(ms: 200);
    final inSamples = pcm.length ~/ 2;

    final half = vani.processor.resamplePcm16(pcm, 16000, 8000);
    expect((half.length ~/ 2 - inSamples ~/ 2).abs(), lessThanOrEqualTo(1));

    final same = vani.processor.resamplePcm16(pcm, 16000, 16000);
    expect(same, equals(pcm));
  });

  test('replay plays a processor-written WAV', () async {
    final path = tmpPath('replay.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 800));
    await vani.processor.wavWriterFinalize(handle);

    final chunks = <PcmChunk>[];
    final sub = vani.audio.replayStream.listen(chunks.add);

    try {
      await vani.audio.startReplay(path);
    } catch (_) {
      // No output device and no null fallback — clean error, consistent state.
      expect(vani.audio.isReplaying, isFalse);
      await sub.cancel();
      File(path).deleteSync();
      return;
    }

    await Future<void>.delayed(const Duration(seconds: 2));
    await vani.audio.stopReplay();
    await sub.cancel();

    expect(vani.audio.isReplaying, isFalse);
    expect(chunks, isNotEmpty);
    File(path).deleteSync();
  });

  test('mid-capture stream unsubscribe is safe', () async {
    if (!await startCaptureOrSkip(16000)) return;
    final sub = vani.audio.pcmStream.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await vani.audio.stopCapture();
    expect(vani.audio.isCapturing, isFalse);
  });
}
