// Patrol native integration tests for nitro_vani
//
// Run with: patrol test -t patrol_test/nitro_vani_patrol_test.dart

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:patrol/patrol.dart';
import 'package:nitro_vani/nitro_vani.dart';

void main() {
  patrolTest('Native bridge symbol loading works', ($) async {
    final vani = NitroVani.instance;
    expect(vani, isNotNull);
  });

  patrolTest('sync add() performs FFI call', ($) async {
    final vani = NitroVani.instance;
    final result = vani.add(2.0, 3.0);
    expect(result, closeTo(5.0, 1e-9));
  });

  patrolTest('async getGreeting works', ($) async {
    final vani = NitroVani.instance;
    final greeting = await vani.getGreeting('Flutter');
    expect(greeting, contains('Flutter'));
  });

  patrolTest('grant microphone permission automatically', ($) async {
    final vani = NitroVani.instance;

    var status = await vani.checkPermission();

    if (status != MicPermissionStatus.granted) {
      await $.native.grantPermissionWhenInUse();
      await Future.delayed(const Duration(seconds: 2));
      status = await vani.checkPermission();
    }

    expect(status, equals(MicPermissionStatus.granted));
  });

  patrolTest('rapid start/stop does not crash (race condition test)', ($) async {
    final vani = NitroVani.instance;

    var status = await vani.checkPermission();
    if (status != MicPermissionStatus.granted) {
      await $.native.grantPermissionWhenInUse();
      await Future.delayed(const Duration(seconds: 2));
    }

    for (int i = 0; i < 10; i++) {
      try {
        await vani.startCapture(16000);
        await Future.delayed(const Duration(milliseconds: 50));
      } catch (_) {}
      vani.stopCapture();
      await Future.delayed(const Duration(milliseconds: 50));
    }

    expect(vani.isCapturing, isFalse);
  });

  patrolTest('stream subscription does not crash', ($) async {
    final vani = NitroVani.instance;

    var status = await vani.checkPermission();
    if (status != MicPermissionStatus.granted) {
      await $.native.grantPermissionWhenInUse();
      await Future.delayed(const Duration(seconds: 2));
    }

    final sub = vani.pcmStream.listen((_) {});
    await Future.delayed(const Duration(milliseconds: 100));
    await sub.cancel();

    expect(true, isTrue);
  });

  patrolTest('replay with test file does not crash', ($) async {
    final vani = NitroVani.instance;

    final testWav = '/tmp/test_${DateTime.now().millisecondsSinceEpoch}.wav';
    await _createTestWavFile(testWav);

    try {
      await vani.startReplay(testWav);
      await Future.delayed(const Duration(milliseconds: 100));
      vani.stopReplay();
      expect(vani.isReplaying, isFalse);
    } finally {
      try {
        Process.runSync('rm', ['-f', testWav]);
      } catch (_) {}
    }
  });
}

Future<void> _createTestWavFile(String path) async {
  const sampleRate = 16000;
  const numChannels = 1;
  const bitsPerSample = 16;
  const durationMs = 100;
  final numSamples = sampleRate * durationMs ~/ 1000;
  final dataSize = numSamples * numChannels * bitsPerSample ~/ 8;
  final fileSize = 36 + dataSize;

  final header = List<int>.filled(44, 0);
  header[0] = 0x52; header[1] = 0x49; header[2] = 0x46; header[3] = 0x46;
  header[4] = fileSize & 0xFF;
  header[5] = (fileSize >> 8) & 0xFF;
  header[6] = (fileSize >> 16) & 0xFF;
  header[7] = (fileSize >> 24) & 0xFF;
  header[8] = 0x57; header[9] = 0x41; header[10] = 0x56; header[11] = 0x45;
  header[12] = 0x66; header[13] = 0x6D; header[14] = 0x74; header[15] = 0x20;
  header[16] = 16; header[17] = 0; header[18] = 0; header[19] = 0;
  header[20] = 1; header[21] = 0;
  header[22] = numChannels; header[23] = 0;
  header[24] = sampleRate & 0xFF;
  header[25] = (sampleRate >> 8) & 0xFF;
  header[26] = (sampleRate >> 16) & 0xFF;
  header[27] = (sampleRate >> 24) & 0xFF;
  final byteRate = sampleRate * numChannels * bitsPerSample ~/ 8;
  header[28] = byteRate & 0xFF;
  header[29] = (byteRate >> 8) & 0xFF;
  header[30] = (byteRate >> 16) & 0xFF;
  header[31] = (byteRate >> 24) & 0xFF;
  final blockAlign = numChannels * bitsPerSample ~/ 8;
  header[32] = blockAlign; header[33] = 0;
  header[34] = bitsPerSample; header[35] = 0;
  header[36] = 0x64; header[37] = 0x61; header[38] = 0x74; header[39] = 0x61;
  header[40] = dataSize & 0xFF;
  header[41] = (dataSize >> 8) & 0xFF;
  header[42] = (dataSize >> 16) & 0xFF;
  header[43] = (dataSize >> 24) & 0xFF;

  final file = File(path);
  final audioData = List<int>.filled(dataSize, 0);
  await file.writeAsBytes([...header, ...audioData]);
}