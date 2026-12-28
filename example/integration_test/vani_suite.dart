// Shared nitro_vani end-to-end suite, run by BOTH runners against the real
// native plugin:
//   desktop_test.dart            flutter test integration_test -d <macos|windows|linux>
//   ../patrol_test/...           patrol test (Android / iOS / macOS)
//
// CI machines usually have no audio hardware — Windows/Linux set
// NITRO_VANI_NULL_AUDIO=1 so miniaudio falls back to the null device (silent
// capture, swallowed playback). Assertions check cadence and state, never
// amplitude.
//
// Whisper tests run when a model + speech WAV are provisioned (see
// [whisperAssets]) and skip otherwise.

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nitro_vani/nitro_vani.dart';
import 'package:path_provider/path_provider.dart';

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

/// Minimal 16-bit PCM WAV reader → (mono int16 little-endian bytes, sampleRate).
/// Used by the guarded live-whisper test to feed a real speech file.
(Uint8List, int) readWavPcm(String path) {
  final bytes = File(path).readAsBytesSync();
  final bd = ByteData.sublistView(bytes);
  if (bytes.length < 12 ||
      String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(bytes.sublist(8, 12)) != 'WAVE') {
    throw StateError('Not a WAV file: $path');
  }
  var pos = 12;
  var sampleRate = 16000, channels = 1, bits = 16;
  while (pos + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
    final size = bd.getUint32(pos + 4, Endian.little);
    pos += 8;
    if (id == 'fmt ') {
      channels = bd.getUint16(pos + 2, Endian.little);
      sampleRate = bd.getUint32(pos + 4, Endian.little);
      bits = bd.getUint16(pos + 14, Endian.little);
    } else if (id == 'data') {
      if (bits != 16) throw StateError('Only 16-bit PCM WAV supported: $path');
      final end = math.min(pos + size, bytes.length);
      if (channels == 1) {
        return (Uint8List.sublistView(bytes, pos, end), sampleRate);
      }
      final frames = (end - pos) ~/ (channels * 2);
      final src = Int16List.sublistView(Uint8List.sublistView(bytes, pos, end));
      final mono = Int16List(frames);
      for (var i = 0; i < frames; i++) {
        mono[i] = src[i * channels]; // downmix to first channel
      }
      return (mono.buffer.asUint8List(), sampleRate);
    }
    pos += size + (size & 1);
  }
  throw StateError('No data chunk in WAV: $path');
}

/// With --dart-define=CI=true, capture tests tolerate a clean device-open
/// failure (macOS runners without mic/TCC). Windows/Linux CI uses
/// NITRO_VANI_NULL_AUDIO=1 instead, where capture always succeeds.
const bool isCi = bool.fromEnvironment('CI');

/// Registers one test with the runner (flutter_test `test` or `patrolTest`).
typedef VaniTest = void Function(String name, Future<void> Function() body);

/// Finds a whisper model + 16 kHz speech WAV: `--dart-define=MODEL_PATH=…
/// SPEECH_PATH=…` first, else `ggml-tiny.en-q5_1.bin` + `speech16k.wav` in the
/// app support dir (sandboxed macOS), the external files dir or
/// /data/local/tmp (Android, `adb push`). Null when not provisioned.
Future<(String, String)?> whisperAssets() async {
  const model = String.fromEnvironment('MODEL_PATH');
  const speech = String.fromEnvironment('SPEECH_PATH');
  if (model.isNotEmpty && speech.isNotEmpty) {
    // Provided paths must be readable — surface provisioning problems.
    expect(File(model).existsSync(), isTrue, reason: 'model at $model');
    expect(File(speech).existsSync(), isTrue, reason: 'speech at $speech');
    return (model, speech);
  }
  final bases = <String?>[
    (await getApplicationSupportDirectory()).path,
    if (Platform.isAndroid) (await getExternalStorageDirectory())?.path,
    if (Platform.isAndroid) '/data/local/tmp',
  ];
  for (final base in bases.nonNulls) {
    final m = '$base${Platform.pathSeparator}ggml-tiny.en-q5_1.bin';
    final s = '$base${Platform.pathSeparator}speech16k.wav';
    if (File(m).existsSync() && File(s).existsSync()) return (m, s);
  }
  return null;
}

/// Every transcript invariant: no empty segments (whisper drops non-speech),
/// and [Transcript.fullText] is exactly the segment texts joined by spaces.
void expectCleanTranscript(Transcript t) {
  for (final s in t.segments) {
    expect(s.text.trim(), isNotEmpty, reason: 'empty segment ${s.startMs} ms');
    expect(s.endMs, greaterThanOrEqualTo(s.startMs));
  }
  expect(t.fullText, t.segments.map((s) => s.text).join(' '));
}

/// The suite. [ensureMic] grants the mic permission where the platform
/// prompts (Patrol taps "Allow") and returns the final status, or null when
/// the runner cannot drive the OS prompt.
void vaniSuite({
  required VaniTest vaniTest,
  required Future<MicPermissionStatus?> Function() ensureMic,
}) {
  final vani = NitroVani.instance;

  Future<bool> startCaptureOrSkip(int sampleRate) async {
    await ensureMic();
    try {
      await vani.audio.startCapture(sampleRate);
      return true;
    } catch (_) {
      if (!isCi) rethrow;
      expect(
        vani.audio.isCapturing,
        isFalse,
        reason: 'a failed startCapture must leave state consistent',
      );
      return false;
    }
  }

  vaniTest('all four module bridges load', () async {
    expect(VaniPermission.instance, isNotNull);
    expect(VaniAudio.instance, isNotNull);
    expect(VaniProcessor.instance, isNotNull);
    expect(VaniSpeech.instance, isNotNull);
    // Sync getters prove each library's C ABI is wired.
    expect(VaniAudio.instance.isCapturing, isFalse);
    expect(VaniAudio.instance.isReplaying, isFalse);
    expect(VaniSpeech.instance.isTranscribing, isFalse);
    expect(
      VaniPermission.instance.currentPermissionStatus,
      isA<MicPermissionStatus>(),
    );
  });

  vaniTest('microphone permission', () async {
    final granted = await ensureMic();
    if (granted != null) expect(granted, MicPermissionStatus.granted);
    // The sync snapshot must agree with the async check.
    expect(
      vani.permission.currentPermissionStatus,
      await vani.permission.checkPermission(),
    );
    // Concurrent requests share one in-flight prompt and agree.
    final both = await Future.wait([
      vani.permission.requestPermission(),
      vani.permission.requestPermission(),
    ]).timeout(const Duration(seconds: 15));
    expect(both[0], both[1]);
    if (Platform.isMacOS || Platform.isIOS || Platform.isAndroid) return;
    // Desktop: no OS prompt — always granted.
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

  vaniTest('capture delivers chunks (null backend delivers silence)', () async {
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
    expect(
      chunks.length,
      greaterThanOrEqualTo(3),
      reason: 'expected a steady chunk cadence over 3 s',
    );
    for (final chunk in chunks.take(3)) {
      expect(chunk.sampleRate, 16000);
      expect(chunk.pcmData, isNotEmpty);
    }
  });

  vaniTest('rapid start-stop does not crash or hang', () async {
    for (var i = 0; i < 10; i++) {
      if (!await startCaptureOrSkip(16000)) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await vani.audio.stopCapture();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(vani.audio.isCapturing, isFalse);
  });

  vaniTest('pause halts chunk emission, resume restarts it', () async {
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

  vaniTest('facade records a valid WAV end-to-end', () async {
    await ensureMic();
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
    expect(info.durationMs, greaterThan(0));
    File(path).deleteSync();
  });

  vaniTest('processor WAV writer-reader round-trips exactly', () async {
    final pcm = sinePcm(amplitude: 0.5);
    final path = tmpPath('roundtrip.wav');

    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, pcm);
    final bytes = await vani.processor.wavWriterFinalize(handle);
    expect(bytes, pcm.length);
    final info = vani.processor.wavInfo(path);
    expect(info.sampleRate, 16000);
    expect(info.dataBytes, pcm.length);

    final readBack = vani.processor.wavReadPcm(path);
    expect(readBack, equals(pcm));
    File(path).deleteSync();
  });

  vaniTest('computeLevels matches the analytic sine oracle', () async {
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

  vaniTest('resamplePcm16 halves and preserves sample counts', () async {
    final pcm = sinePcm(ms: 200);
    final inSamples = pcm.length ~/ 2;

    final half = vani.processor.resamplePcm16(pcm, 16000, 8000);
    expect((half.length ~/ 2 - inSamples ~/ 2).abs(), lessThanOrEqualTo(1));

    final same = vani.processor.resamplePcm16(pcm, 16000, 16000);
    expect(same, equals(pcm));
  });

  vaniTest('computeSpectrum peaks at the sine frequency', () async {
    // 440 Hz @ 16 kHz, fftSize 1024 → bin 440*1024/16000 ≈ 28.2.
    final spectrum = vani.processor.computeSpectrum(
      sinePcm(amplitude: 0.5),
      1024,
    );
    expect(spectrum.length, 512);
    var peakBin = 0;
    for (var i = 1; i < spectrum.length; i++) {
      if (spectrum[i] > spectrum[peakBin]) peakBin = i;
    }
    expect(peakBin, inInclusiveRange(27, 30));
    expect(spectrum[peakBin], closeTo(0.5, 0.1));
    expect(
      () => vani.processor.computeSpectrum(sinePcm(), 1000),
      throwsA(anything),
    ); // not a power of two
  });

  vaniTest('detectSpeech separates tone from silence', () async {
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final silence = Uint8List(tone.length);
    final pcm = Uint8List(tone.length * 2)
      ..setRange(0, tone.length, tone)
      ..setRange(tone.length, tone.length * 2, silence);

    final flags = vani.processor.detectSpeech(pcm, 16000, 20, -45.0);
    expect(flags.length, 50); // 1000 ms / 20 ms
    final firstHalfSpeech = flags.sublist(0, 25).where((f) => f != 0).length;
    final secondHalfSpeech = flags.sublist(25).where((f) => f != 0).length;
    expect(firstHalfSpeech, greaterThanOrEqualTo(23));
    expect(secondHalfSpeech, lessThanOrEqualTo(2));
  });

  vaniTest('seekReplay jumps the playback position', () async {
    expect(vani.audio.replayPositionMs, 0);

    final path = tmpPath('seek.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 3000, amplitude: 0.3));
    await vani.processor.wavWriterFinalize(handle);

    try {
      await vani.audio.startReplay(path);
    } catch (_) {
      expect(vani.audio.isReplaying, isFalse);
      File(path).deleteSync();
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 400));
    await vani.audio.seekReplay(2000);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    final position = vani.audio.replayPositionMs;
    expect(
      position,
      greaterThanOrEqualTo(1800),
      reason: 'position must jump forward after seeking to 2000 ms',
    );

    await vani.audio.stopReplay();
    expect(vani.audio.replayPositionMs, 0);
    File(path).deleteSync();
  });

  vaniTest('replay plays a processor-written WAV', () async {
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

  // ── v0.3 API surface ──

  vaniTest('openSettings resolves (Linux no-op)', () async {
    // Other platforms open a real settings window — only exercise the
    // documented no-op here.
    if (!Platform.isLinux) return;
    await vani.permission.openSettings();
  });

  vaniTest('getInputDevices returns a coherent list', () async {
    final devices = await vani.audio.getInputDevices();
    expect(devices.ids.length, devices.names.length);
    if (devices.ids.isNotEmpty) {
      expect(devices.defaultIndex, lessThan(devices.ids.length));
      for (final name in devices.names) {
        expect(name, isNotEmpty);
      }
      // Select the first device, then reset to the system default.
      await vani.audio.setInputDevice(devices.ids.first);
      await vani.audio.setInputDevice('');
    }
  });

  vaniTest(
    'setCaptureProcessing is accepted and capture still works',
    () async {
      await ensureMic();
      vani.audio.setCaptureProcessing(true, true, true);
      try {
        if (await startCaptureOrSkip(16000)) {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          await vani.audio.stopCapture();
        }
      } finally {
        vani.audio.setCaptureProcessing(false, false, false);
      }
      expect(vani.audio.isCapturing, isFalse);
    },
  );

  vaniTest('audioEvents stream subscribes and cancels safely', () async {
    final events = <AudioSessionEvent>[];
    final sub = vani.audio.audioEvents.listen(events.add);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();
  });

  vaniTest('setReplaySpeed doubles position advance', () async {
    final path = tmpPath('speed.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 4000, amplitude: 0.3));
    await vani.processor.wavWriterFinalize(handle);

    await vani.audio.setReplaySpeed(2.0);
    try {
      await vani.audio.startReplay(path);
    } catch (_) {
      await vani.audio.setReplaySpeed(1.0);
      File(path).deleteSync();
      return; // no output device and no null fallback
    }
    final stopwatch = Stopwatch()..start();
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    final position = vani.audio.replayPositionMs;
    final elapsed = stopwatch.elapsedMilliseconds;

    vani.audio.setReplayVolume(0.5); // exercised mid-playback
    await vani.audio.stopReplay();
    await vani.audio.setReplaySpeed(1.0);
    vani.audio.setReplayVolume(1.0);

    expect(
      position,
      greaterThan((elapsed * 1.2).round()),
      reason: '2× speed must consume source audio faster than wall time',
    );
    File(path).deleteSync();
  });

  vaniTest('trimWav extracts the requested range', () async {
    final path = tmpPath('trim_src.wav');
    final outPath = tmpPath('trim_out.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 1000, amplitude: 0.4));
    await vani.processor.wavWriterFinalize(handle);

    final bytes = await vani.processor.trimWav(path, 250, 750, outPath);
    expect(bytes, 16000); // 500 ms @ 16 kHz mono 16-bit
    final info = vani.processor.wavInfo(outPath);
    expect(info.durationMs, 500);
    expect(info.dataBytes, bytes);

    await expectLater(
      vani.processor.trimWav(path, 700, 200, outPath),
      throwsA(anything),
    );
    File(path).deleteSync();
    File(outPath).deleteSync();
  });

  vaniTest('appendWav concatenates matching files', () async {
    final a = tmpPath('append_a.wav');
    final b = tmpPath('append_b.wav');
    for (final entry in {a: 400, b: 600}.entries) {
      final handle = vani.processor.wavWriterOpen(entry.key, 16000, 1);
      vani.processor.wavWriterAppend(
        handle,
        sinePcm(ms: entry.value, amplitude: 0.3),
      );
      await vani.processor.wavWriterFinalize(handle);
    }
    final pcmA = vani.processor.wavReadPcm(a);
    final pcmB = vani.processor.wavReadPcm(b);

    final newBytes = await vani.processor.appendWav(a, b);
    expect(newBytes, pcmA.length + pcmB.length);
    final joined = vani.processor.wavReadPcm(a);
    expect(joined.length, newBytes);
    expect(joined.sublist(0, pcmA.length), equals(pcmA));
    expect(joined.sublist(pcmA.length), equals(pcmB));

    File(a).deleteSync();
    File(b).deleteSync();
  });

  vaniTest('trimSilencePcm strips leading and trailing silence', () async {
    final silence = Uint8List(16000 * 300 ~/ 1000 * 2); // 300 ms
    final tone = sinePcm(ms: 500, amplitude: 0.5); // 16000 bytes
    final pcm = Uint8List(silence.length * 2 + tone.length)
      ..setRange(silence.length, silence.length + tone.length, tone);

    final trimmed = vani.processor.trimSilencePcm(pcm, 16000, 20, -45.0);
    expect(
      (trimmed.length - tone.length).abs(),
      lessThanOrEqualTo(1280),
      reason: 'trimmed audio must be the tone ± one 20 ms window',
    );

    final allSilence = vani.processor.trimSilencePcm(
      Uint8List(8000),
      16000,
      20,
      -45.0,
    );
    expect(allSilence, isEmpty);
  });

  vaniTest('normalizePcm hits the target peak', () async {
    final quiet = sinePcm(ms: 300, amplitude: 0.25);
    final normalized = vani.processor.normalizePcm(quiet, -6.0);
    final levels = vani.processor.computeLevels(normalized);
    expect(levels.peak, closeTo(0.5, 0.02)); // -6 dBFS ≈ 0.501

    final silence = vani.processor.normalizePcm(Uint8List(3200), -6.0);
    expect(vani.processor.computeLevels(silence).peak, 0.0);
  });

  vaniTest('computePeaks reads the file envelope in buckets', () async {
    final path = tmpPath('peaks.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 1000, amplitude: 0.5));
    await vani.processor.wavWriterFinalize(handle);

    final peaks = vani.processor.computePeaks(path, 50);
    expect(peaks.length, 50);
    for (final peak in peaks) {
      expect(peak, closeTo(0.5, 0.05));
    }
    File(path).deleteSync();
  });

  // Any-format decode (miniaudio). Provisioned with real MP3/FLAC files via:
  //   --dart-define=DECODE_MP3=/abs/jfk.mp3 --dart-define=DECODE_FLAC=/abs/jfk.flac
  // Skips per-format when not provided.
  vaniTest('getAudioInfo + transcodeToWav decode non-WAV audio', () async {
    const cases = {
      'mp3': String.fromEnvironment('DECODE_MP3'),
      'flac': String.fromEnvironment('DECODE_FLAC'),
    };
    for (final entry in cases.entries) {
      final path = entry.value;
      if (path.isEmpty || !File(path).existsSync()) continue;

      final info = vani.processor.getAudioInfo(path);
      expect(
        info.sampleRate,
        greaterThan(0),
        reason: '${entry.key} sampleRate',
      );
      expect(info.channels, greaterThanOrEqualTo(1));
      expect(
        info.durationMs,
        greaterThan(500),
        reason: '${entry.key} duration',
      );
      expect(info.format, entry.key);
      expect(info.totalFrames, greaterThan(0));

      final outPath = tmpPath('decoded_${entry.key}.wav');
      final frames = await vani.processor.transcodeToWav(path, outPath, 16000);
      expect(frames, greaterThan(0), reason: '${entry.key} transcode frames');

      final wav = vani.processor.wavInfo(outPath);
      expect(wav.sampleRate, 16000);
      expect(wav.channels, 1);
      expect(wav.bitsPerSample, 16);
      expect(
        wav.durationMs,
        closeTo(info.durationMs, 300),
        reason: '${entry.key}: decoded WAV duration should match the source',
      );
      File(outPath).deleteSync();
    }
  });

  // End-to-end: transcribe a non-WAV file via the facade (decode → transcribe).
  // Provisioned with MODEL_PATH + DECODE_MP3.
  vaniTest('transcribeAudioFile transcribes non-WAV audio', () async {
    const modelPath = String.fromEnvironment('MODEL_PATH');
    const mp3 = String.fromEnvironment('DECODE_MP3');
    if (modelPath.isEmpty || mp3.isEmpty || !File(mp3).existsSync()) return;
    bool loaded;
    try {
      loaded = await vani.speech.loadModel(modelPath);
    } catch (_) {
      return; // non-whisper build
    }
    expect(loaded, isTrue);
    final transcript = await vani.transcribeAudioFile(mp3, language: 'en');
    expect(
      transcript.fullText.trim(),
      isNotEmpty,
      reason: 'decoded MP3 should transcribe to real words',
    );
    expect(RegExp(r'[a-zA-Z]').hasMatch(transcript.fullText), isTrue);
    vani.speech.unloadModel();
  });

  vaniTest('detectSpeechFile matches the buffer variant', () async {
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final pcm = Uint8List(tone.length * 2)..setRange(0, tone.length, tone);

    final path = tmpPath('vad_file.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, pcm);
    await vani.processor.wavWriterFinalize(handle);

    final fromBuffer = vani.processor.detectSpeech(pcm, 16000, 20, -45.0);
    final fromFile = vani.processor.detectSpeechFile(path, 20, -45.0);
    expect(fromFile, equals(fromBuffer));
    File(path).deleteSync();
  });

  vaniTest('computeMelSpectrogram concentrates a sine into one band', () async {
    final pcm = sinePcm(ms: 500, amplitude: 0.5); // 8000 samples
    const fftSize = 512, hopSize = 256, bands = 40;
    final mel = vani.processor.computeMelSpectrogram(
      pcm,
      16000,
      fftSize,
      hopSize,
      bands,
    );
    final frames = 1 + (8000 - fftSize) ~/ hopSize;
    expect(mel.length, frames * bands);

    // Average the band energies across frames; 440 Hz lands around band 7.
    final avg = List<double>.filled(bands, 0);
    for (var f = 0; f < frames; f++) {
      for (var b = 0; b < bands; b++) {
        avg[b] += mel[f * bands + b];
      }
    }
    var peakBand = 0;
    for (var b = 1; b < bands; b++) {
      if (avg[b] > avg[peakBand]) peakBand = b;
    }
    expect(peakBand, inInclusiveRange(5, 10));
  });

  // ── Crash-safe recording ──

  vaniTest('wavWriterCheckpoint leaves a playable file mid-write', () async {
    final path = tmpPath('checkpoint.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 500, amplitude: 0.3));
    final checkpointed = vani.processor.wavWriterCheckpoint(handle);
    expect(checkpointed, 16000);

    // The file is valid and reports the checkpointed data even before close.
    final info = vani.processor.wavInfo(path);
    expect(info.dataBytes, 16000);
    expect(info.durationMs, 500);

    // Writing continues afterward.
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 500, amplitude: 0.3));
    final total = await vani.processor.wavWriterFinalize(handle);
    expect(total, 32000);
    File(path).deleteSync();
  });

  // ── Transcription (VaniSpeech) ──

  Future<String> makeModelFile() async {
    final path = tmpPath('model.bin');
    File(path).writeAsBytesSync(List.filled(1024, 7));
    return path;
  }

  // Loads the built-in reference engine explicitly, which works on every
  // native build (including whisper-enabled ones). Returns true when the
  // reference engine is active and assertions can run.
  Future<bool> loadReferenceEngine() async {
    try {
      if (!vani.speech.availableEngines.contains('reference')) return false;
      return await vani.speech.loadModelWithEngine(
        'reference',
        await makeModelFile(),
      );
    } catch (_) {
      return false;
    }
  }

  // Compiles example/engines/vani_mock_engine.c into a host shared library so
  // a test can prove the public vani_speech_engine.h plug-in ABI end to end.
  // Returns null on mobile/Windows (no Unix host compiler path) or when no C
  // compiler is found.
  Future<(DynamicLibrary, String)?> buildMockEngine() async {
    if (!Platform.isMacOS && !Platform.isLinux) return null;
    Directory? root;
    var dir = Directory.current;
    for (var i = 0; i < 5; i++) {
      final header = File(
        '${dir.path}${Platform.pathSeparator}src'
        '${Platform.pathSeparator}vani_speech_engine.h',
      );
      if (header.existsSync()) {
        root = dir;
        break;
      }
      dir = dir.parent;
    }
    if (root == null) return null;
    final src = File(
      '${root.path}${Platform.pathSeparator}example${Platform.pathSeparator}'
      'engines${Platform.pathSeparator}vani_mock_engine.c',
    );
    if (!src.existsSync()) return null;
    final includeDir = '${root.path}${Platform.pathSeparator}src';
    final ext = Platform.isMacOS ? 'dylib' : 'so';
    final out = tmpPath('libvani_mock_engine.$ext');
    final outFile = File(out);
    if (outFile.existsSync()) outFile.deleteSync();
    try {
      final result = await Process.run('cc', [
        if (Platform.isMacOS) '-dynamiclib' else '-shared',
        '-fPIC',
        '-I',
        includeDir,
        '-o',
        out,
        src.path,
      ]);
      if (result.exitCode != 0 || !outFile.existsSync()) return null;
    } on ProcessException {
      return null;
    }
    return (DynamicLibrary.open(out), out);
  }

  vaniTest(
    'built-in engines list, select explicitly, and cannot unregister',
    () async {
      if (vani.speech.isModelLoaded) vani.speech.unloadModel();
      final engines = vani.speech.availableEngines;
      expect(engines, contains('reference'));
      expect(engines.toSet().length, engines.length, reason: 'unique names');
      expect(vani.speech.activeEngine, '');
      expect(vani.speech.unregisterEngine('reference'), isFalse);
      expect(
        engines,
        contains(vani.speech.engineForPath('model.unknown-extension')),
      );

      expect(
        await vani.speech.loadModelWithEngine(
          'reference',
          await makeModelFile(),
        ),
        isTrue,
      );
      expect(vani.speech.activeEngine, 'reference');
      expect(vani.speech.isModelLoaded, isTrue);

      // Explicit selection rejects unknown engines without disturbing state.
      await expectLater(
        vani.speech.loadModelWithEngine(
          'no-such-engine',
          await makeModelFile(),
        ),
        throwsA(anything),
      );
      expect(vani.speech.activeEngine, 'reference');

      vani.speech.unloadModel();
      expect(vani.speech.activeEngine, '');
      expect(vani.speech.isModelLoaded, isFalse);
    },
  );

  vaniTest(
    'external engine plug-in loads, transcribes and live-streams',
    () async {
      if (vani.speech.isModelLoaded) vani.speech.unloadModel();
      final built = await buildMockEngine();
      if (built == null) {
        return; // mobile / no host compiler: covered on desktop
      }
      final (lib, libPath) = built;
      final lookup = lib
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'vani_mock_engine',
          );
      final address = lookup().address;
      expect(vani.speech.registerEngine(0), isFalse);
      expect(vani.speech.registerEngine(address), isTrue);
      expect(vani.speech.registerEngine(address), isTrue, reason: 'replace');
      expect(
        vani.speech.availableEngines.where((e) => e == 'mock').length,
        1,
        reason: 're-registering replaces instead of duplicating',
      );
      expect(vani.speech.engineForPath('/models/anything.mock'), 'mock');
      expect(vani.speech.engineForPath('/models/anything.fake'), 'mock');
      final modelDir = tmpPath('engine_dir.mock');
      try {
        final modelPath = tmpPath('engine_model.mock');
        File(modelPath).writeAsBytesSync([1, 2, 3, 4]);

        // loadModel() picks the mock engine from the registered extension.
        expect(await vani.speech.loadModel(modelPath), isTrue);
        expect(vani.speech.activeEngine, 'mock');
        expect(vani.speech.isModelLoaded, isTrue);

        final transcript = await vani.speech.transcribePcm(
          sinePcm(ms: 300, amplitude: 0.5),
          16000,
          'en',
        );
        expectCleanTranscript(transcript);
        expect(transcript.fullText, 'plugin says hi');
        expect(transcript.segments, isNotEmpty);
        expect(transcript.segments.every((s) => s.inferenceMs >= 0), isTrue);

        // loadModelWithEngine() forces the engine even for another extension.
        final plain = tmpPath('engine_plain.bin');
        File(plain).writeAsBytesSync([5, 6, 7, 8]);
        expect(await vani.speech.loadModelWithEngine('mock', plain), isTrue);
        expect(vani.speech.activeEngine, 'mock');

        // External engines own their path contract: a model directory (Vosk-
        // style) or cloud URI must reach the engine without a pre-load file
        // existence check rejecting it.
        Directory(modelDir).createSync();
        expect(await vani.speech.loadModelWithEngine('mock', modelDir), isTrue);
        expect(vani.speech.activeEngine, 'mock');
        expect(
          await vani.speech.loadModelWithEngine(
            'mock',
            'cloud://models/vosk-small',
          ),
          isTrue,
        );
        expect(vani.speech.activeEngine, 'mock');

        // Live path uses the ABI-2 streaming callbacks: partial token updates
        // arrive while feeding, before the stream is stopped.
        final streamed = <TranscriptSegment>[];
        final liveSub = vani.speech.liveSegments.listen(streamed.add);
        vani.speech.startLiveTranscription(16000, 'en');
        vani.speech.feedAudio(sinePcm(ms: 300, amplitude: 0.5));
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(
          streamed.where((s) => !s.isFinal),
          isNotEmpty,
          reason: 'streaming engine must emit partial text before stop',
        );
        expect(streamed.where((s) => s.isFinal), isEmpty);
        vani.speech.feedAudio(Uint8List(16000));
        final live = await vani.speech.stopLiveTranscription();
        // liveSegments events arrive on their own Dart port, so the final
        // event can land after the stop response; drain it before cancelling.
        for (var i = 0; i < 200 && !streamed.any((s) => s.isFinal); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        await liveSub.cancel();
        expectCleanTranscript(live);
        expect(live.segments, isNotEmpty);
        expect(live.fullText, 'live token final');
        expect(streamed.any((s) => s.isFinal), isTrue);
        expect(live.durationMs, greaterThan(0));

        // Unregistering the active engine's model is refused until unloaded.
        expect(vani.speech.unregisterEngine('mock'), isFalse);
        vani.speech.unloadModel();
        expect(vani.speech.activeEngine, '');

        // A plugin load failure surfaces the engine's error and loads nothing.
        final failPath = tmpPath('engine_fail.mock');
        File(failPath).writeAsBytesSync([1]);
        await expectLater(
          vani.speech.loadModelWithEngine('mock', failPath),
          throwsA(anything),
        );
        expect(vani.speech.isModelLoaded, isFalse);
        expect(vani.speech.activeEngine, '');

        expect(vani.speech.unregisterEngine('mock'), isTrue);
        expect(vani.speech.availableEngines, isNot(contains('mock')));
        expect(
          vani.speech.engineForPath('/models/anything.mock'),
          isNot('mock'),
        );
        await expectLater(
          vani.speech.loadModelWithEngine('mock', modelPath),
          throwsA(anything),
        );
        File(modelPath).deleteSync();
        File(plain).deleteSync();
        File(failPath).deleteSync();
      } finally {
        if (vani.speech.isModelLoaded) vani.speech.unloadModel();
        if (vani.speech.availableEngines.contains('mock')) {
          vani.speech.unregisterEngine('mock');
        }
        try {
          lib.close();
        } catch (_) {}
        for (final p in [libPath, modelDir]) {
          final f = FileSystemEntity.isDirectorySync(p)
              ? Directory(p)
              : File(p);
          try {
            if (f.existsSync()) f.deleteSync(recursive: true);
          } on FileSystemException {
            // The OS may keep a mapped shared library locked until exit.
          }
        }
      }
    },
  );

  // Real transcribe.cpp streaming engine (Moonshine Small / Nemotron 3.5).
  // Skips unless the example's app-support dir has the optional engine library
  // (built by scripts/build_transcribe_plugin.sh) and at least one model GGUF.
  vaniTest(
    'transcribe.cpp engine streams partial text (Moonshine or Nemotron)',
    () async {
      final support = (await getApplicationSupportDirectory()).path;
      final libName = Platform.isMacOS
          ? 'libvani_transcribe_engine.dylib'
          : Platform.isWindows
          ? 'vani_transcribe_engine.dll'
          : 'libvani_transcribe_engine.so';
      final libFile = File('$support${Platform.pathSeparator}$libName');
      final speechFile = File('$support${Platform.pathSeparator}speech16k.wav');
      if (!libFile.existsSync() || !speechFile.existsSync()) return;
      final models = <String>[];
      for (final name in [
        'moonshine-streaming-small-Q8_0.gguf',
        'moonshine-streaming-medium-Q8_0.gguf',
        'nemotron-3.5-asr-streaming-0.6b-Q4_K_M.gguf',
      ]) {
        final f = File('$support${Platform.pathSeparator}$name');
        if (f.existsSync()) models.add(f.path);
      }
      if (models.isEmpty) return;

      final lib = DynamicLibrary.open(libFile.path);
      final lookup = lib
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'vani_transcribe_engine',
          );
      final already = vani.speech.availableEngines.contains('transcribe');
      if (!already) {
        expect(vani.speech.registerEngine(lookup().address), isTrue);
      }
      try {
        if (vani.speech.isModelLoaded) vani.speech.unloadModel();
        final (pcm, rate) = readWavPcm(speechFile.path);
        for (final model in models) {
          expect(vani.speech.engineForPath(model), 'transcribe');
          expect(await vani.speech.loadModel(model), isTrue);
          expect(vani.speech.activeEngine, 'transcribe');
          final segments = <TranscriptSegment>[];
          final sub = vani.speech.liveSegments.listen(segments.add);
          vani.speech.startLiveTranscription(rate, 'en');
          final step = rate * 100 ~/ 1000 * 2; // 100 ms int16
          for (var i = 0; i < pcm.length; i += step) {
            vani.speech.feedAudio(
              Uint8List.sublistView(pcm, i, math.min(i + step, pcm.length)),
            );
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          for (
            var i = 0;
            i < 40 && segments.where((s) => !s.isFinal).isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          final partialBeforeStop = segments.where((s) => !s.isFinal).toList();
          final transcript = await vani.speech.stopLiveTranscription();
          await sub.cancel();
          expect(
            partialBeforeStop,
            isNotEmpty,
            reason:
                '$model must emit non-final partial updates while feeding '
                '(segments: ${segments.map((s) => '${s.isFinal}:${s.text}').toList()})',
          );
          expectCleanTranscript(transcript);
          final text = transcript.fullText.toLowerCase();
          expect(text, contains('quick'), reason: '$model → "$text"');
          expect(text, contains('fox'), reason: '$model → "$text"');
          expect(segments.where((s) => s.isFinal), isNotEmpty);
          expect(transcript.durationMs, greaterThan(0));
          vani.speech.unloadModel();
        }

        // Capture path at a non-16 kHz rate (the app offers 8/16/44.1/48 kHz):
        // the streaming worker must resample capture-rate PCM to 16 kHz before
        // calling stream_feed, otherwise audio is stretched and updates stop.
        if (models.isNotEmpty) {
          final model = models.first;
          expect(await vani.speech.loadModel(model), isTrue);
          expect(vani.speech.activeEngine, 'transcribe');
          final pcm48 = Uint8List(pcm.length * 3);
          final src = Int16List.sublistView(pcm);
          final dst = Int16List.sublistView(pcm48);
          for (var i = 0; i < src.length; i++) {
            dst[i * 3] = src[i];
            dst[i * 3 + 1] = src[i];
            dst[i * 3 + 2] = src[i];
          }
          final segments48 = <TranscriptSegment>[];
          final sub48 = vani.speech.liveSegments.listen(segments48.add);
          vani.speech.startLiveTranscription(48000, 'en');
          final step48 = 48000 * 100 ~/ 1000 * 2; // 100 ms int16 at 48 kHz
          for (var i = 0; i < pcm48.length; i += step48) {
            vani.speech.feedAudio(
              Uint8List.sublistView(
                pcm48,
                i,
                math.min(i + step48, pcm48.length),
              ),
            );
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
          for (
            var i = 0;
            i < 40 && segments48.where((s) => !s.isFinal).isEmpty;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          final partial48 = segments48.where((s) => !s.isFinal).toList();
          final transcript48 = await vani.speech.stopLiveTranscription();
          await sub48.cancel();
          expect(
            partial48,
            isNotEmpty,
            reason:
                '48 kHz streaming must emit live partials '
                '(segments: ${segments48.map((s) => '${s.isFinal}:${s.text}').toList()})',
          );
          expectCleanTranscript(transcript48);
          final text48 = transcript48.fullText.toLowerCase();
          expect(text48, contains('quick'), reason: '$model 48k → "$text48"');
          expect(text48, contains('fox'), reason: '$model 48k → "$text48"');
          vani.speech.unloadModel();
        }
      } finally {
        if (vani.speech.isTranscribing) {
          try {
            await vani.speech.stopLiveTranscription();
          } catch (_) {}
        }
        if (vani.speech.isModelLoaded) {
          try {
            vani.speech.unloadModel();
          } catch (_) {}
        }
        if (!already && vani.speech.availableEngines.contains('transcribe')) {
          vani.speech.unregisterEngine('transcribe');
        }
        if (!already) lib.close();
      }
    },
  );

  // Optional TinyASR engine plug-in: a .tzf model + silero_vad.onnx and
  // speech16k.wav in app support, plus libvani_tinyasr_engine.* (or a
  // statically linked build). Skips otherwise.
  vaniTest('tinyasr engine transcribes and streams', () async {
    final support = (await getApplicationSupportDirectory()).path;
    final sep = Platform.pathSeparator;
    final speechFile = File('$support${sep}speech16k.wav');
    final vadFile = File('$support${sep}silero_vad.onnx');
    File? modelFile;
    if (Directory(support).existsSync()) {
      final files = Directory(support).listSync().whereType<File>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      for (final file in files) {
        if (file.path.toLowerCase().endsWith('.tzf')) {
          modelFile = file;
          break;
        }
      }
    }
    if (!speechFile.existsSync() ||
        !vadFile.existsSync() ||
        modelFile == null) {
      return;
    }

    final already = vani.speech.availableEngines.contains('tinyasr');
    DynamicLibrary? lib;
    if (!already) {
      final libName = Platform.isMacOS
          ? 'libvani_tinyasr_engine.dylib'
          : Platform.isWindows
          ? 'vani_tinyasr_engine.dll'
          : 'libvani_tinyasr_engine.so';
      final libFile = File('$support$sep$libName');
      if (!libFile.existsSync()) return;
      lib = DynamicLibrary.open(libFile.path);
      final lookup = lib
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'vani_tinyasr_engine',
          );
      expect(vani.speech.registerEngine(lookup().address), isTrue);
    }

    try {
      if (vani.speech.isModelLoaded) vani.speech.unloadModel();
      expect(
        await vani.speech.loadModelWithEngine('tinyasr', modelFile.path),
        isTrue,
      );
      expect(vani.speech.activeEngine, 'tinyasr');
      expect(vani.speech.engineForPath(modelFile.path), 'tinyasr');

      final language = File('$support${sep}tinylid.bin').existsSync()
          ? 'auto'
          : 'en';
      final transcript = await vani.speech.transcribeFile(
        speechFile.path,
        language,
      );
      expectCleanTranscript(transcript);
      final text = transcript.fullText.toLowerCase();
      expect(text, contains('hello'));
      expect(text, contains('test'));

      final (pcm, rate) = readWavPcm(speechFile.path);
      final segments = <TranscriptSegment>[];
      final sub = vani.speech.liveSegments.listen(segments.add);
      vani.speech.startLiveTranscription(rate, language);
      const step = 3200;
      for (var i = 0; i < pcm.length; i += step) {
        vani.speech.feedAudio(
          Uint8List.sublistView(pcm, i, math.min(i + step, pcm.length)),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final live = await vani.speech.stopLiveTranscription();
      for (var i = 0; i < 200 && !segments.any((s) => s.isFinal); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await sub.cancel();
      expectCleanTranscript(live);
      final liveText = live.fullText.toLowerCase();
      expect(liveText, contains('hello'));
      expect(segments.any((s) => !s.isFinal), isTrue);
      expect(segments.any((s) => s.isFinal), isTrue);
      vani.speech.unloadModel();
    } finally {
      if (vani.speech.isTranscribing) {
        try {
          await vani.speech.stopLiveTranscription();
        } catch (_) {}
      }
      if (vani.speech.isModelLoaded) {
        try {
          vani.speech.unloadModel();
        } catch (_) {}
      }
      if (!already) {
        if (vani.speech.availableEngines.contains('tinyasr')) {
          vani.speech.unregisterEngine('tinyasr');
        }
        lib?.close();
      }
    }
  });

  // Real end-to-end whisper transcription (provisioned via [whisperAssets]).
  // Skips otherwise, and skips cleanly on a non-whisper build (which rejects a
  // real model gracefully). Proves the whisper-enabled build produces real
  // words from real speech.
  vaniTest('whisper transcribes real speech (when provisioned)', () async {
    final assets = await whisperAssets();
    if (assets == null) return;
    final (modelPath, speechPath) = assets;

    bool loaded;
    try {
      loaded = await vani.speech.loadModel(modelPath);
    } catch (_) {
      return; // non-whisper build rejects the real model — nothing to assert
    }
    expect(loaded, isTrue);
    final transcript = await vani.speech.transcribeFile(speechPath, 'en');
    final text = transcript.fullText.toLowerCase();
    expect(text, contains('fox'));
    expect(text, contains('quick'));
    expect(transcript.segments, isNotEmpty);
    vani.speech.unloadModel();
  });

  // whisper_full bails on audio < 1 s ("input is too short … consider padding
  // the input audio with silence"), so short live-VAD utterances used to come
  // back empty. transcribeSamples now silence-pads to ≥1 s. This feeds a sub-
  // second speech clip and asserts real words still come out.
  vaniTest('whisper transcribes a sub-second clip (silence padding)', () async {
    final assets = await whisperAssets();
    if (assets == null) return;
    final (modelPath, speechPath) = assets;
    bool loaded;
    try {
      loaded = await vani.speech.loadModel(modelPath);
    } catch (_) {
      return; // non-whisper build
    }
    expect(loaded, isTrue);

    final (pcm, rate) = readWavPcm(speechPath);
    // First 900 ms — deliberately under whisper's 1 s floor.
    final clipSamples = (rate * 0.9).round();
    final clip = Uint8List.sublistView(
      pcm,
      0,
      math.min(clipSamples * 2, pcm.length),
    );
    final transcript = await vani.speech.transcribePcm(clip, rate, 'en');

    expect(
      transcript.fullText.trim(),
      isNotEmpty,
      reason: 'a <1s clip must still transcribe once padded to ≥1s',
    );
    // The whisper build is real: it must produce actual letters, not a marker.
    expect(RegExp(r'[a-zA-Z]').hasMatch(transcript.fullText), isTrue);
    vani.speech.unloadModel();
  });

  // Real end-to-end LIVE whisper + the anti-jank guarantee. Feeds a real speech
  // WAV through the streaming path in 100 ms chunks and asserts:
  //   1. feedAudio() returns promptly on EVERY chunk — inference runs on the
  //      background worker, never on the calling isolate (no main-thread jank).
  //      A tiny-model whisper pass is hundreds of ms; if feedAudio ran it
  //      synchronously (the old bug) the per-feed time would blow past 100 ms.
  //   2. segments stream while feeding and the final transcript has real words.
  // Provisioned via [whisperAssets].
  vaniTest(
    'whisper live transcription streams without blocking the caller',
    () async {
      final assets = await whisperAssets();
      if (assets == null) return;
      final (modelPath, speechPath) = assets;

      bool loaded;
      try {
        loaded = await vani.speech.loadModel(modelPath);
      } catch (_) {
        return; // non-whisper build rejects the real model — nothing to assert
      }
      expect(loaded, isTrue);

      final (pcm, rate) = readWavPcm(speechPath);
      final segments = <TranscriptSegment>[];
      final sub = vani.speech.liveSegments.listen(segments.add);

      vani.speech.startLiveTranscription(rate, 'en');
      final step = (rate ~/ 10) * 2; // 100 ms of int16 mono, in bytes
      var maxFeedMicros = 0;
      for (var i = 0; i < pcm.length; i += step) {
        final chunk = Uint8List.sublistView(
          pcm,
          i,
          math.min(i + step, pcm.length),
        );
        final sw = Stopwatch()..start();
        vani.speech.feedAudio(chunk);
        sw.stop();
        maxFeedMicros = math.max(maxFeedMicros, sw.elapsedMicroseconds);
        // Pace like a real mic; also lets the worker interleave inference.
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final transcript = await vani.speech.stopLiveTranscription();
      await sub.cancel();
      expectCleanTranscript(transcript);

      expect(
        maxFeedMicros,
        lessThan(100000), // 100 ms ceiling (~1000x headroom)
        reason:
            'feedAudio blocked on inference (main-thread jank): '
            '${maxFeedMicros}us on the slowest chunk',
      );
      expect(
        segments,
        isNotEmpty,
        reason: 'segments must stream while feeding',
      );
      expect(
        segments.any((s) => s.isFinal),
        isTrue,
        reason: 'the live stream must emit finalized segments',
      );
      expect(
        transcript.fullText.trim(),
        isNotEmpty,
        reason: 'live whisper must produce real recognized words',
      );
      expect(transcript.segments, isNotEmpty);
      // Per-segment inference timing must round-trip and be real (whisper spends
      // measurable time recognizing each utterance).
      expect(transcript.segments.every((s) => s.inferenceMs >= 0), isTrue);
      expect(
        transcript.segments.any((s) => s.inferenceMs > 0),
        isTrue,
        reason: 'whisper inference time must be recorded per segment',
      );

      vani.speech.unloadModel();
    },
  );

  vaniTest('transcribe requires a loaded model', () async {
    if (vani.speech.isModelLoaded) vani.speech.unloadModel();
    final path = tmpPath('needs_model.wav');
    final h = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(h, sinePcm(ms: 300));
    await vani.processor.wavWriterFinalize(h);

    await expectLater(
      vani.speech.transcribeFile(path, 'auto'),
      throwsA(anything),
    );
    File(path).deleteSync();
  });

  vaniTest(
    'loadModel rejects a missing file; lifecycle flags are consistent',
    () async {
      // A non-existent path must fail on every engine.
      await expectLater(
        vani.speech.loadModel(tmpPath('does_not_exist.bin')),
        throwsA(anything),
      );
      expect(vani.speech.isModelLoaded, isFalse);

      // Reference engine only: a valid file loads and unloads cleanly.
      if (await loadReferenceEngine()) {
        expect(vani.speech.isModelLoaded, isTrue);
        vani.speech.unloadModel();
        expect(vani.speech.isModelLoaded, isFalse);
      }
    },
  );

  vaniTest('transcribeFile segments utterances with accurate timing', () async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    // tone (0–500ms) · silence (500–1000ms) · tone (1000–1500ms)
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final pcm = Uint8List(tone.length * 3)
      ..setRange(0, tone.length, tone)
      ..setRange(tone.length * 2, tone.length * 3, tone);
    final path = tmpPath('utterances.wav');
    final h = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(h, pcm);
    await vani.processor.wavWriterFinalize(h);

    final transcript = await vani.speech.transcribeFile(path, 'auto');
    expectCleanTranscript(transcript);
    expect(
      transcript.segments.length,
      2,
      reason: 'two tones separated by silence → two utterances',
    );
    expect(transcript.durationMs, closeTo(1500, 60));
    final first = transcript.segments[0];
    expect(first.startMs, lessThan(60));
    expect(first.endMs, closeTo(500, 80));
    expect(first.confidence, greaterThan(0.0));
    expect(transcript.segments[1].startMs, closeTo(1000, 80));
    expect(transcript.fullText, isNotEmpty);

    File(path).deleteSync();
    vani.speech.unloadModel();
  });

  vaniTest('live transcription streams segments and flushes on stop', () async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    final segments = <TranscriptSegment>[];
    final sub = vani.speech.liveSegments.listen(segments.add);

    vani.speech.startLiveTranscription(16000, 'auto');
    expect(vani.speech.isTranscribing, isTrue);

    // Feed: tone, silence (closes utterance 1), tone.
    vani.speech.feedAudio(sinePcm(ms: 500, amplitude: 0.5));
    vani.speech.feedAudio(Uint8List(16000)); // 500 ms silence
    await Future<void>.delayed(const Duration(milliseconds: 50));
    vani.speech.feedAudio(sinePcm(ms: 500, amplitude: 0.5));

    final transcript = await vani.speech.stopLiveTranscription();
    await sub.cancel();
    expectCleanTranscript(transcript);

    expect(vani.speech.isTranscribing, isFalse);
    expect(
      segments,
      isNotEmpty,
      reason: 'live segments must stream while feeding',
    );
    expect(segments.any((s) => s.isFinal), isTrue);
    expect(transcript.segments.length, greaterThanOrEqualTo(2));

    vani.speech.unloadModel();
  });

  vaniTest('transcribeStream turns a PCM stream into live segments', () async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    // A source stream: tone, silence, tone — fed in 100 ms chunks.
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final silence = Uint8List(16000); // 500 ms
    final full = Uint8List(tone.length * 2 + silence.length)
      ..setRange(0, tone.length, tone)
      ..setRange(tone.length, tone.length + silence.length, silence)
      ..setRange(
        tone.length + silence.length,
        tone.length * 2 + silence.length,
        tone,
      );

    Stream<Uint8List> chunked() async* {
      const step = 3200; // 100 ms @ 16 kHz
      for (var i = 0; i < full.length; i += step) {
        yield Uint8List.sublistView(full, i, math.min(i + step, full.length));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    final segments = <TranscriptSegment>[];
    await vani
        .transcribeStream(chunked(), sampleRate: 16000)
        .forEach(segments.add);

    expect(
      vani.speech.isTranscribing,
      isFalse,
      reason: 'the stream must stop the live session on completion',
    );
    expect(segments.where((s) => s.isFinal), isNotEmpty);

    vani.speech.unloadModel();
  });

  vaniTest('rapid live start-stop cycles are safe (worker lifecycle)', () async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    // Each session spawns a background inference worker; each stop joins it.
    // Cycling many times exercises the spawn/join machinery the destructor
    // also relies on — a leaked/double-joined thread would hang or crash here.
    for (var i = 0; i < 8; i++) {
      vani.speech.startLiveTranscription(16000, 'auto');
      expect(vani.speech.isTranscribing, isTrue);
      vani.speech.feedAudio(sinePcm(ms: 120, amplitude: 0.4));
      final t = await vani.speech.stopLiveTranscription();
      expect(
        vani.speech.isTranscribing,
        isFalse,
        reason: 'stop must fully tear the session down before resolving',
      );
      expect(t.durationMs, greaterThanOrEqualTo(0));
    }
    vani.speech.unloadModel();
  });

  vaniTest('replay completes a 2 s file in real time (no stalling)', () async {
    final path = tmpPath('gapless.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 2000, amplitude: 0.3));
    await vani.processor.wavWriterFinalize(handle);

    try {
      await vani.audio.startReplay(path);
    } catch (_) {
      File(path).deleteSync();
      return; // no output device and no null fallback
    }
    final stopwatch = Stopwatch()..start();
    while (vani.audio.isReplaying &&
        stopwatch.elapsed < const Duration(seconds: 6)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    stopwatch.stop();

    expect(
      vani.audio.isReplaying,
      isFalse,
      reason: 'playback must complete on its own',
    );
    expect(
      stopwatch.elapsedMilliseconds,
      lessThan(3800),
      reason: 'a stalling buffer pipeline stretches wall-clock playback',
    );
    expect(
      stopwatch.elapsedMilliseconds,
      greaterThan(1500),
      reason: 'teardown must not chop the tail of the file',
    );
    File(path).deleteSync();
  });

  vaniTest('mid-capture stream unsubscribe is safe', () async {
    if (!await startCaptureOrSkip(16000)) return;
    final sub = vani.audio.pcmStream.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await vani.audio.stopCapture();
    expect(vani.audio.isCapturing, isFalse);
  });

  // ── Regression tests for the review fixes ─────────────────────────────────

  /// Loads the reference engine, else a provisioned whisper model.
  Future<String?> loadAnyModel() async {
    if (await loadReferenceEngine()) return 'reference';
    final assets = await whisperAssets();
    if (assets == null) return null;
    return await vani.speech.loadModel(assets.$1) ? 'whisper' : null;
  }

  Future<void> writeWav(String path, Uint8List pcm, {int channels = 1}) async {
    final h = vani.processor.wavWriterOpen(path, 16000, channels);
    vani.processor.wavWriterAppend(h, pcm);
    await vani.processor.wavWriterFinalize(h);
  }

  vaniTest('transcribeStream surfaces a start failure and closes', () async {
    if (vani.speech.isModelLoaded) vani.speech.unloadModel();
    final errors = <Object>[];
    final done = Completer<void>();
    vani
        .transcribeStream(const Stream<Uint8List>.empty())
        .listen(
          (_) => fail('no segments without a model'),
          onError: errors.add,
          onDone: done.complete,
        );
    await done.future.timeout(const Duration(seconds: 5));
    expect(errors, hasLength(1), reason: 'no model → one error, then done');
    expect(vani.speech.isTranscribing, isFalse);

    // The failed start left no stale liveSegments listener: a real session
    // afterwards streams and stops cleanly.
    if (!await loadReferenceEngine()) return;
    final segments = await vani
        .transcribeStream(
          Stream.fromIterable([
            sinePcm(ms: 500, amplitude: 0.5),
            Uint8List(16000),
          ]),
        )
        .toList()
        .timeout(const Duration(seconds: 10));
    expect(segments.where((s) => s.isFinal), isNotEmpty);
    expect(vani.speech.isTranscribing, isFalse);
    vani.speech.unloadModel();
  });

  vaniTest('cancelling transcribeStream awaits the in-flight flush', () async {
    if (!await loadReferenceEngine()) return;
    for (final closeSourceFirst in [false, true]) {
      final source = StreamController<Uint8List>();
      final segments = <TranscriptSegment>[];
      final sub = vani.transcribeStream(source.stream).listen(segments.add);
      expect(
        vani.speech.isTranscribing,
        isTrue,
        reason: 'onListen starts the live session synchronously',
      );
      source
        ..add(sinePcm(ms: 500, amplitude: 0.5))
        ..add(Uint8List(16000))
        ..add(sinePcm(ms: 300, amplitude: 0.5));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      if (closeSourceFirst) {
        // onDone starts the flush; a cancel racing it must still wait.
        unawaited(source.close());
        await Future<void>.delayed(Duration.zero);
      }
      await Future.wait([
        sub.cancel(),
        sub.cancel(),
      ]).timeout(const Duration(seconds: 10));
      expect(
        vani.speech.isTranscribing,
        isFalse,
        reason:
            'cancel resolves only after stopLiveTranscription '
            '(closeSourceFirst=$closeSourceFirst)',
      );
      if (!closeSourceFirst) await source.close();
    }
    vani.speech.unloadModel();
  });

  vaniTest('unloadModel refuses while a live session runs', () async {
    final engine = await loadAnyModel();
    if (engine == null) return;
    vani.speech.startLiveTranscription(16000, 'auto');
    expect(() => vani.speech.unloadModel(), throwsA(anything));
    expect(
      vani.speech.isModelLoaded,
      isTrue,
      reason: 'a refused unload must keep the model',
    );
    expect(vani.speech.isTranscribing, isTrue);
    vani.speech.feedAudio(sinePcm(ms: 500, amplitude: 0.5));
    vani.speech.feedAudio(Uint8List(16000));
    final transcript = await vani.speech.stopLiveTranscription();
    expectCleanTranscript(transcript);
    if (engine == 'reference') expect(transcript.segments, isNotEmpty);

    vani.speech.unloadModel(); // allowed once stopped
    expect(vani.speech.isModelLoaded, isFalse);
    vani.speech.unloadModel(); // idempotent
    expect(vani.speech.isModelLoaded, isFalse);
  });

  vaniTest('transcribePcm validates its input', () async {
    if (await loadAnyModel() == null) return;
    for (final rate in [0, -16000]) {
      await expectLater(
        vani.speech.transcribePcm(sinePcm(), rate, 'auto'),
        throwsA(anything),
        reason: 'sampleRate $rate must be rejected',
      );
    }
    final empty = await vani.speech.transcribePcm(Uint8List(0), 16000, 'auto');
    expect(empty.segments, isEmpty);
    expect(empty.fullText, isEmpty);
    expect(empty.durationMs, 0);
    final silence = await vani.speech.transcribePcm(
      Uint8List(32000),
      16000,
      'auto',
    );
    expect(silence.segments, isEmpty, reason: 'silence has no utterances');
    expect(silence.durationMs, closeTo(1000, 1));
    vani.speech.unloadModel();
  });

  vaniTest(
    'whisper drops non-speech instead of emitting empty segments',
    () async {
      final assets = await whisperAssets();
      if (assets == null) return;
      if (!await vani.speech.loadModel(assets.$1)) return;
      // Loud white noise passes the energy VAD, but whisper recognizes no words
      // ("[BLANK_AUDIO]"-style annotations are filtered to empty text).
      final rng = math.Random(7);
      final noise = Int16List(16000)
        ..setAll(0, List.generate(16000, (_) => rng.nextInt(16000) - 8000));
      final pcm = Uint8List(noise.lengthInBytes + 32000)
        ..setAll(0, noise.buffer.asUint8List());
      expectCleanTranscript(await vani.speech.transcribePcm(pcm, 16000, 'en'));

      // Same invariant through the live path, with real speech after noise.
      final (speech, rate) = readWavPcm(assets.$2);
      vani.speech.startLiveTranscription(rate, 'en');
      vani.speech.feedAudio(pcm);
      vani.speech.feedAudio(speech);
      vani.speech.feedAudio(Uint8List(rate)); // 500 ms silence closes it
      final live = await vani.speech.stopLiveTranscription();
      expectCleanTranscript(live);
      expect(live.fullText, isNot(startsWith(' ')));
      vani.speech.unloadModel();
    },
  );

  vaniTest('wavReadPcm rejects multi-channel files', () async {
    final path = tmpPath('stereo.wav');
    await writeWav(path, sinePcm(ms: 100), channels: 2);
    final info = vani.processor.wavInfo(path);
    expect(info.channels, 2);
    expect(info.dataBytes, sinePcm(ms: 100).length);
    expect(
      () => vani.processor.wavReadPcm(path),
      throwsA(anything),
      reason: 'the DSP functions take mono PCM only',
    );
    File(path).deleteSync();
  });

  vaniTest(
    'interleaved WAV writers stay independent; closed handles reject',
    () async {
      final a = tmpPath('writer_a.wav'), b = tmpPath('writer_b.wav');
      final pa = sinePcm(ms: 200, frequency: 440);
      final pb = sinePcm(ms: 300, frequency: 880, amplitude: 0.3);
      final ha = vani.processor.wavWriterOpen(a, 16000, 1);
      final hb = vani.processor.wavWriterOpen(b, 16000, 1);
      expect(ha, isNot(hb));
      const parts = 10;
      for (var i = 0; i < parts; i++) {
        vani.processor.wavWriterAppend(
          ha,
          Uint8List.sublistView(
            pa,
            i * pa.length ~/ parts,
            (i + 1) * pa.length ~/ parts,
          ),
        );
        vani.processor.wavWriterAppend(
          hb,
          Uint8List.sublistView(
            pb,
            i * pb.length ~/ parts,
            (i + 1) * pb.length ~/ parts,
          ),
        );
        if (i == parts ~/ 2) {
          expect(
            vani.processor.wavWriterCheckpoint(ha),
            (i + 1) * pa.length ~/ parts,
          );
        }
      }
      expect(vani.processor.wavWriterCheckpoint(hb), pb.length);
      final sizes = await Future.wait([
        vani.processor.wavWriterFinalize(ha),
        vani.processor.wavWriterFinalize(hb),
      ]);
      expect(sizes, [pa.length, pb.length]);
      expect(vani.processor.wavReadPcm(a), equals(pa));
      expect(vani.processor.wavReadPcm(b), equals(pb));

      expect(() => vani.processor.wavWriterAppend(ha, pa), throwsA(anything));
      expect(() => vani.processor.wavWriterCheckpoint(hb), throwsA(anything));
      expect(() => vani.processor.wavWriterAbort(ha), throwsA(anything));
      await expectLater(
        vani.processor.wavWriterFinalize(hb),
        throwsA(anything),
      );

      // Abort deletes only its own file.
      final c = tmpPath('writer_c.wav');
      final hc = vani.processor.wavWriterOpen(c, 16000, 1);
      vani.processor.wavWriterAppend(hc, pa);
      vani.processor.wavWriterAbort(hc);
      expect(File(c).existsSync(), isFalse);
      expect(File(a).existsSync(), isTrue);
      File(a).deleteSync();
      File(b).deleteSync();
    },
  );

  vaniTest(
    'failed trimWav and transcodeToWav leave no partial output',
    () async {
      // Header declares 400 ms but only 100 ms of data exists: trimWav opens
      // the output, then hits the truncated input mid-copy.
      final src = tmpPath('truncated_src.wav');
      await writeWav(src, sinePcm(ms: 400));
      final full = File(src).readAsBytesSync();
      File(src).writeAsBytesSync(full.sublist(0, 44 + 3200));
      final out = tmpPath('truncated_out.wav');
      if (File(out).existsSync()) File(out).deleteSync();
      await expectLater(
        vani.processor.trimWav(src, 0, 400, out),
        throwsA(anything),
      );
      expect(
        File(out).existsSync(),
        isFalse,
        reason: 'a failed trim must delete its truncated output',
      );

      // An in-range trim of the same file still works.
      expect(await vani.processor.trimWav(src, 0, 100, out), 3200);
      expect(vani.processor.wavInfo(out).dataBytes, 3200);
      File(out).deleteSync();

      // Undecodable input fails before any output is created.
      final garbage = tmpPath('undecodable.mp3');
      File(garbage).writeAsBytesSync(List.filled(4096, 7));
      await expectLater(
        vani.processor.transcodeToWav(garbage, out, 16000),
        throwsA(anything),
      );
      expect(File(out).existsSync(), isFalse);
      File(garbage).deleteSync();
      File(src).deleteSync();
    },
  );

  vaniTest(
    'startReplay rejects non-WAV and malformed WAV without hanging',
    () async {
      // Not a RIFF/WAVE container — every platform refuses (WAV-only replay).
      final notWav = tmpPath('not_really.wav');
      File(notWav).writeAsBytesSync([
        0x49,
        0x44,
        0x33,
        0x04,
        ...List.filled(2048, 0x55),
      ]); // "ID3…"
      await expectLater(
        vani.audio.startReplay(notWav).timeout(const Duration(seconds: 5)),
        throwsA(isNot(isA<TimeoutException>())),
      );
      expect(vani.audio.isReplaying, isFalse);

      // RIFF with a chunk whose 32-bit size has the high bit set before `data`:
      // a signed read used to skip 0 bytes and loop forever on Android.
      final bad = tmpPath('huge_chunk.wav');
      final bd = ByteData(12 + 24 + 8 + 8 + 3200);
      void tag(int at, String t) {
        for (var i = 0; i < 4; i++) {
          bd.setUint8(at + i, t.codeUnitAt(i));
        }
      }

      tag(0, 'RIFF');
      bd.setUint32(4, bd.lengthInBytes - 8, Endian.little);
      tag(8, 'WAVE');
      tag(12, 'fmt ');
      bd.setUint32(16, 16, Endian.little);
      bd.setUint16(20, 1, Endian.little); // PCM
      bd.setUint16(22, 1, Endian.little); // mono
      bd.setUint32(24, 16000, Endian.little);
      bd.setUint32(28, 32000, Endian.little);
      bd.setUint16(32, 2, Endian.little);
      bd.setUint16(34, 16, Endian.little);
      tag(36, 'junk');
      bd.setUint32(40, 0xFFFFFFF0, Endian.little);
      tag(44, 'data');
      bd.setUint32(48, 3200, Endian.little);
      File(bad).writeAsBytesSync(bd.buffer.asUint8List());
      try {
        await vani.audio.startReplay(bad).timeout(const Duration(seconds: 5));
        await vani.audio.stopReplay(); // a tolerant decoder may play it
      } on TimeoutException {
        fail('malformed chunk size must not hang the WAV parser');
      } catch (_) {
        // Clean rejection is the expected outcome.
      }
      expect(vani.audio.isReplaying, isFalse);
      File(notWav).deleteSync();
      File(bad).deleteSync();
    },
  );

  vaniTest(
    'replay of a 4-channel WAV is rejected on Android, plays elsewhere',
    () async {
      final path = tmpPath('quad.wav');
      await writeWav(path, sinePcm(ms: 400, amplitude: 0.2), channels: 4);
      expect(vani.processor.wavInfo(path).channels, 4);
      if (Platform.isAndroid) {
        await expectLater(
          vani.audio.startReplay(path),
          throwsA(anything),
          reason: 'AudioTrack only handles mono/stereo here',
        );
      } else {
        try {
          await vani.audio.startReplay(path);
          await vani.audio.stopReplay();
        } catch (_) {
          if (!isCi) rethrow; // headless CI: no output device
        }
      }
      expect(vani.audio.isReplaying, isFalse);
      File(path).deleteSync();
    },
  );

  vaniTest('RecordingSession.stop drains every in-flight chunk', () async {
    await ensureMic();
    final path = tmpPath('drain.wav');
    var observed = 0;
    final probe = vani.audio.pcmStream.listen(
      (c) => observed += c.pcmData.length,
    );
    final RecordingSession session;
    try {
      session = await vani.startRecording(sampleRate: 16000, outputFile: path);
    } catch (_) {
      await probe.cancel();
      if (!isCi) rethrow;
      expect(File(path).existsSync(), isFalse);
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    final written = await session.stop();
    await probe.cancel();
    expect(await session.stop(), 0, reason: 'stop is idempotent');
    expect(written, vani.processor.wavInfo(path).dataBytes);
    expect(written, greaterThan(0));
    expect(
      written,
      greaterThanOrEqualTo(observed),
      reason: 'every chunk the app saw must reach the file before finalize',
    );
    expect(vani.audio.isCapturing, isFalse);

    // abort() discards the partial file.
    final path2 = tmpPath('drain_abort.wav');
    final s2 = await vani.startRecording(sampleRate: 16000, outputFile: path2);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await s2.abort();
    expect(File(path2).existsSync(), isFalse);
    expect(vani.audio.isCapturing, isFalse);
    File(path).deleteSync();
  });

  vaniTest(
    'startRecording with an invalid rate leaves no file or capture',
    () async {
      final path = tmpPath('bad_rate.wav');
      for (final rate in [0, -1, 10000000]) {
        await expectLater(
          vani.startRecording(sampleRate: rate, outputFile: path),
          throwsA(anything),
        );
        expect(File(path).existsSync(), isFalse, reason: 'rate $rate');
        expect(vani.audio.isCapturing, isFalse, reason: 'rate $rate');
      }
    },
  );

  vaniTest(
    'startLiveTranscription rejects non-positive sample rates',
    () async {
      if (!await loadReferenceEngine()) return; // whisper build — skip
      try {
        for (final rate in [0, -16000]) {
          expect(
            () => vani.speech.startLiveTranscription(rate, 'auto'),
            throwsA(anything),
            reason: 'rate $rate must be rejected',
          );
          expect(vani.speech.isTranscribing, isFalse, reason: 'rate $rate');
        }
      } finally {
        vani.speech.unloadModel();
      }
    },
  );

  vaniTest('concurrent stopLiveTranscription calls coalesce cleanly', () async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    try {
      vani.speech.startLiveTranscription(16000, 'auto');
      vani.speech.feedAudio(sinePcm(ms: 400, amplitude: 0.5));
      final results = await Future.wait([
        vani.speech.stopLiveTranscription(),
        vani.speech.stopLiveTranscription(),
      ]);
      expect(results.length, 2);
      expect(vani.speech.isTranscribing, isFalse);
      expect(
        results.any((t) => t.segments.isNotEmpty),
        isTrue,
        reason: 'initiating stop caller receives finalized segments',
      );
    } finally {
      vani.speech.unloadModel();
    }
  });

  vaniTest(
    'feedAudio ignores empty, sub-sample, and post-stop chunks safely',
    () async {
      if (!await loadReferenceEngine()) return; // whisper build — skip
      try {
        vani.speech.startLiveTranscription(16000, 'auto');
        vani.speech.feedAudio(Uint8List(0));
        vani.speech.feedAudio(Uint8List(1)); // < 1 int16 sample
        vani.speech.feedAudio(sinePcm(ms: 400, amplitude: 0.5));
        final transcript = await vani.speech.stopLiveTranscription();
        expectCleanTranscript(transcript);
        // Late chunk after stop must be a safe no-op.
        vani.speech.feedAudio(Uint8List(320));
        expect(vani.speech.isTranscribing, isFalse);
      } finally {
        vani.speech.unloadModel();
      }
    },
  );
}
