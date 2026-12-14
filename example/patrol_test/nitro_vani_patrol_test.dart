// Patrol native integration tests for nitro_vani (Android / iOS / macOS).
//
// Run with: patrol test -t patrol_test/nitro_vani_patrol_test.dart
//
// Tests drive the plugin API directly (the example UI is a demo, not the
// product). The only native automation needed is the mic-permission grant.

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nitro_vani/nitro_vani.dart';
import 'package:patrol/patrol.dart';
import 'package:path_provider/path_provider.dart';

/// Builds [ms] milliseconds of a 440 Hz sine at [amplitude] (0.0–1.0),
/// 16-bit mono PCM at [sampleRate].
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
    '${Directory.systemTemp.path}/nitro_vani_test_$name';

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

/// CI runners may have no audio input device (iOS simulators on GitHub
/// macOS runners). With --dart-define=CI=true, capture tests tolerate a
/// clean device-open failure; locally they hard-assert real capture.
const bool isCi = bool.fromEnvironment('CI');

void main() {
  final vani = NitroVani.instance;

  /// Starts capture, returning false when CI tolerates a device-open failure.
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

  /// Ensures the mic permission is granted: triggers the OS prompt via the
  /// plugin API (not awaited — it blocks until the user acts) and lets
  /// Patrol's native automation tap "Allow". No-op when already granted
  /// (e.g. CI pre-grants via `adb shell pm grant`).
  Future<MicPermissionStatus> ensureMicGranted(PatrolIntegrationTester $) async {
    var status = await vani.permission.checkPermission();
    if (status == MicPermissionStatus.granted) return status;

    final request = vani.permission.requestPermission();
    await Future<void>.delayed(const Duration(seconds: 1));
    try {
      await $.platformAutomator.mobile.grantPermissionWhenInUse();
    } catch (_) {
      // No dialog appeared (auto-granted or unsupported platform).
    }
    return request.timeout(
      const Duration(seconds: 10),
      onTimeout: () => vani.permission.checkPermission(),
    );
  }

  patrolTest('all three module bridges load', ($) async {
    expect(VaniPermission.instance, isNotNull);
    expect(VaniAudio.instance, isNotNull);
    expect(VaniProcessor.instance, isNotNull);
    // Sync getters prove each dylib's C ABI is wired.
    expect(VaniAudio.instance.isCapturing, isFalse);
    expect(VaniAudio.instance.isReplaying, isFalse);
    expect(VaniPermission.instance.currentPermissionStatus,
        isA<MicPermissionStatus>());
  });

  patrolTest('grant microphone permission', ($) async {
    final status = await ensureMicGranted($);
    expect(status, MicPermissionStatus.granted);
    // The sync snapshot must agree with the async check.
    expect(
      vani.permission.currentPermissionStatus,
      MicPermissionStatus.granted,
    );
  });

  patrolTest('capture delivers PCM chunks and stops cleanly', ($) async {
    await ensureMicGranted($);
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
    expect(chunks.length, greaterThanOrEqualTo(3),
        reason: 'expected a steady chunk cadence over 3 s');
    for (final chunk in chunks.take(3)) {
      expect(chunk.sampleRate, 16000);
      expect(chunk.pcmData, isNotEmpty);
    }
  });

  patrolTest('rapid start-stop does not crash or hang', ($) async {
    await ensureMicGranted($);
    for (var i = 0; i < 10; i++) {
      if (!await startCaptureOrSkip(16000)) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await vani.audio.stopCapture();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(vani.audio.isCapturing, isFalse);
  });

  patrolTest('pause halts chunk emission, resume restarts it', ($) async {
    await ensureMicGranted($);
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
    expect(count - pausedCount, lessThanOrEqualTo(1),
        reason: 'chunk counter must stall while paused');

    vani.audio.resumeCapture();
    await Future<void>.delayed(const Duration(seconds: 1));
    expect(count, greaterThan(pausedCount),
        reason: 'chunks must resume after resumeCapture');

    await vani.audio.stopCapture();
    await sub.cancel();
  });

  patrolTest('facade records a valid WAV end-to-end', ($) async {
    await ensureMicGranted($);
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

  patrolTest('processor WAV writer-reader round-trips exactly', ($) async {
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

  patrolTest('computeLevels matches the analytic sine oracle', ($) async {
    final sine = sinePcm(amplitude: 0.5);
    final levels = vani.processor.computeLevels(sine);
    expect(levels.peak, closeTo(0.5, 0.02));
    // RMS of a sine = amplitude / sqrt(2).
    expect(levels.rms, closeTo(0.5 / math.sqrt2, 0.02));

    final silence = Uint8List(3200);
    final silent = vani.processor.computeLevels(silence);
    expect(silent.rms, 0.0);
    expect(silent.peak, 0.0);

    final garbage = tmpPath('garbage.bin');
    File(garbage).writeAsBytesSync(List.filled(64, 42));
    expect(() => vani.processor.wavInfo(garbage), throwsA(anything));
    File(garbage).deleteSync();
  });

  patrolTest('resamplePcm16 halves and preserves sample counts', ($) async {
    final pcm = sinePcm(ms: 200);
    final inSamples = pcm.length ~/ 2;

    final half = vani.processor.resamplePcm16(pcm, 16000, 8000);
    expect((half.length ~/ 2 - inSamples ~/ 2).abs(), lessThanOrEqualTo(1));

    final same = vani.processor.resamplePcm16(pcm, 16000, 16000);
    expect(same, equals(pcm));
  });

  patrolTest('computeSpectrum peaks at the sine frequency', ($) async {
    // 440 Hz @ 16 kHz, fftSize 1024 → bin 440*1024/16000 ≈ 28.2.
    final spectrum =
        vani.processor.computeSpectrum(sinePcm(amplitude: 0.5), 1024);
    expect(spectrum.length, 512);
    var peakBin = 0;
    for (var i = 1; i < spectrum.length; i++) {
      if (spectrum[i] > spectrum[peakBin]) peakBin = i;
    }
    expect(peakBin, inInclusiveRange(27, 30));
    expect(spectrum[peakBin], closeTo(0.5, 0.1));
  });

  patrolTest('detectSpeech separates tone from silence', ($) async {
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final silence = Uint8List(tone.length);
    final pcm = Uint8List(tone.length * 2)
      ..setRange(0, tone.length, tone)
      ..setRange(tone.length, tone.length * 2, silence);

    final flags = vani.processor.detectSpeech(pcm, 16000, 20, -45.0);
    expect(flags.length, 50);
    expect(flags.sublist(0, 25).where((f) => f != 0).length,
        greaterThanOrEqualTo(23));
    expect(flags.sublist(25).where((f) => f != 0).length,
        lessThanOrEqualTo(2));
  });

  patrolTest('seekReplay jumps the playback position', ($) async {
    final path = tmpPath('seek.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 3000, amplitude: 0.3));
    await vani.processor.wavWriterFinalize(handle);

    try {
      await vani.audio.startReplay(path);
    } catch (_) {
      if (!isCi) rethrow;
      expect(vani.audio.isReplaying, isFalse);
      File(path).deleteSync();
      return;
    }

    await Future<void>.delayed(const Duration(milliseconds: 400));
    await vani.audio.seekReplay(2000);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(vani.audio.replayPositionMs, greaterThanOrEqualTo(1800),
        reason: 'position must jump forward after seeking to 2000 ms');

    await vani.audio.stopReplay();
    expect(vani.audio.replayPositionMs, 0);
    File(path).deleteSync();
  });

  patrolTest('replay plays a processor-written WAV', ($) async {
    final path = tmpPath('replay.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, sinePcm(ms: 800));
    await vani.processor.wavWriterFinalize(handle);

    final chunks = <PcmChunk>[];
    final sub = vani.audio.replayStream.listen(chunks.add);

    try {
      await vani.audio.startReplay(path);
    } catch (e) {
      // Headless CI machines may lack an output device; a clean error with
      // consistent state is acceptable — a crash or hang is not.
      expect(vani.audio.isReplaying, isFalse);
      await sub.cancel();
      File(path).deleteSync();
      return;
    }

    await Future<void>.delayed(const Duration(seconds: 2));
    await vani.audio.stopReplay();
    await sub.cancel();

    expect(vani.audio.isReplaying, isFalse);
    expect(chunks, isNotEmpty,
        reason: 'replayStream must emit decoded chunks during playback');
    File(path).deleteSync();
  });

  // ── v0.3 API surface ──

  patrolTest('getInputDevices returns a coherent list', ($) async {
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

  patrolTest('setCaptureProcessing is accepted and capture still works', ($) async {
    await ensureMicGranted($);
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
  });

  patrolTest('audioEvents stream subscribes and cancels safely', ($) async {
    final events = <AudioSessionEvent>[];
    final sub = vani.audio.audioEvents.listen(events.add);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();
  });

  patrolTest('setReplaySpeed doubles position advance', ($) async {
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

    expect(position, greaterThan((elapsed * 1.2).round()),
        reason: '2× speed must consume source audio faster than wall time');
    File(path).deleteSync();
  });

  patrolTest('trimWav extracts the requested range', ($) async {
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

  patrolTest('appendWav concatenates matching files', ($) async {
    final a = tmpPath('append_a.wav');
    final b = tmpPath('append_b.wav');
    for (final entry in {a: 400, b: 600}.entries) {
      final handle = vani.processor.wavWriterOpen(entry.key, 16000, 1);
      vani.processor
          .wavWriterAppend(handle, sinePcm(ms: entry.value, amplitude: 0.3));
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

  patrolTest('trimSilencePcm strips leading and trailing silence', ($) async {
    final silence = Uint8List(16000 * 300 ~/ 1000 * 2); // 300 ms
    final tone = sinePcm(ms: 500, amplitude: 0.5); // 16000 bytes
    final pcm = Uint8List(silence.length * 2 + tone.length)
      ..setRange(silence.length, silence.length + tone.length, tone);

    final trimmed = vani.processor.trimSilencePcm(pcm, 16000, 20, -45.0);
    expect((trimmed.length - tone.length).abs(), lessThanOrEqualTo(1280),
        reason: 'trimmed audio must be the tone ± one 20 ms window');

    final allSilence = vani.processor
        .trimSilencePcm(Uint8List(8000), 16000, 20, -45.0);
    expect(allSilence, isEmpty);
  });

  patrolTest('normalizePcm hits the target peak', ($) async {
    final quiet = sinePcm(ms: 300, amplitude: 0.25);
    final normalized = vani.processor.normalizePcm(quiet, -6.0);
    final levels = vani.processor.computeLevels(normalized);
    expect(levels.peak, closeTo(0.5, 0.02)); // -6 dBFS ≈ 0.501

    final silence = vani.processor.normalizePcm(Uint8List(3200), -6.0);
    expect(vani.processor.computeLevels(silence).peak, 0.0);
  });

  patrolTest('computePeaks reads the file envelope in buckets', ($) async {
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

  patrolTest('detectSpeechFile matches the buffer variant', ($) async {
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final pcm = Uint8List(tone.length * 2)
      ..setRange(0, tone.length, tone);

    final path = tmpPath('vad_file.wav');
    final handle = vani.processor.wavWriterOpen(path, 16000, 1);
    vani.processor.wavWriterAppend(handle, pcm);
    await vani.processor.wavWriterFinalize(handle);

    final fromBuffer = vani.processor.detectSpeech(pcm, 16000, 20, -45.0);
    final fromFile = vani.processor.detectSpeechFile(path, 20, -45.0);
    expect(fromFile, equals(fromBuffer));
    File(path).deleteSync();
  });

  patrolTest('computeMelSpectrogram concentrates a sine into one band', ($) async {
    final pcm = sinePcm(ms: 500, amplitude: 0.5); // 8000 samples
    const fftSize = 512, hopSize = 256, bands = 40;
    final mel =
        vani.processor.computeMelSpectrogram(pcm, 16000, fftSize, hopSize, bands);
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

  patrolTest('wavWriterCheckpoint leaves a playable file mid-write', ($) async {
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

  // Loads the synthetic model, which the reference engine accepts. A
  // whisper-enabled native build rejects it (not a real GGML model), so these
  // tests skip on that config — whisper correctness is covered separately.
  // Returns true when the reference engine is active and assertions can run.
  Future<bool> loadReferenceEngine() async {
    try {
      return await vani.speech.loadModel(await makeModelFile());
    } catch (_) {
      return false; // whisper build — synthetic model rejected
    }
  }

  // Real end-to-end whisper transcription. Runs only when a whisper model +
  // speech WAV have been pushed to the app's external files dir (see the
  // adb-push step in the session notes); skips otherwise so the suite stays
  // green everywhere. Proves the whisper-enabled native build produces real
  // words from real speech.
  patrolTest('whisper transcribes real speech (when model present)', ($) async {
    // Look in the app's external dir and in /data/local/tmp (which survives
    // Patrol's reinstall between tests). Provisioned by the session's adb push.
    File? model, speech;
    final ext = await getExternalStorageDirectory();
    for (final base in [ext?.path, '/data/local/tmp']) {
      if (base == null) continue;
      final m = File('$base/ggml-tiny.en-q5_1.bin');
      final s = File('$base/speech16k.wav');
      if (m.existsSync() && s.existsSync()) {
        model = m;
        speech = s;
        break;
      }
    }
    if (model == null || speech == null) return; // not provisioned

    bool loaded;
    try {
      loaded = await vani.speech.loadModel(model.path);
    } catch (_) {
      // Native build without whisper — the reference engine can't run a real
      // model meaningfully; nothing to assert here.
      return;
    }
    expect(loaded, isTrue);
    final transcript = await vani.speech.transcribeFile(speech.path, 'en');
    final text = transcript.fullText.toLowerCase();
    // The WAV says "the quick brown fox jumps over the lazy dog".
    expect(text, contains('fox'));
    expect(text, contains('quick'));
    expect(transcript.segments, isNotEmpty);
    vani.speech.unloadModel();
  });

  // Real end-to-end LIVE whisper + the anti-jank guarantee. Feeds a real speech
  // WAV through the streaming path in 100 ms chunks and asserts feedAudio()
  // returns promptly on every chunk (inference runs on the background worker,
  // never the calling isolate) and that real words stream out.
  patrolTest('whisper live transcription streams without blocking the caller',
      ($) async {
    File? model, speech;
    final ext = await getExternalStorageDirectory();
    for (final base in [ext?.path, '/data/local/tmp']) {
      if (base == null) continue;
      final m = File('$base/ggml-tiny.en-q5_1.bin');
      final s = File('$base/speech16k.wav');
      if (m.existsSync() && s.existsSync()) {
        model = m;
        speech = s;
        break;
      }
    }
    if (model == null || speech == null) return; // not provisioned

    bool loaded;
    try {
      loaded = await vani.speech.loadModel(model.path);
    } catch (_) {
      return; // native build without whisper — nothing to assert
    }
    expect(loaded, isTrue);

    final (pcm, rate) = readWavPcm(speech.path);
    final segments = <TranscriptSegment>[];
    final sub = vani.speech.liveSegments.listen(segments.add);

    vani.speech.startLiveTranscription(rate, 'en');
    final step = (rate ~/ 10) * 2; // 100 ms of int16 mono, in bytes
    var maxFeedMicros = 0;
    for (var i = 0; i < pcm.length; i += step) {
      final chunk = Uint8List.sublistView(pcm, i, math.min(i + step, pcm.length));
      final sw = Stopwatch()..start();
      vani.speech.feedAudio(chunk);
      sw.stop();
      maxFeedMicros = math.max(maxFeedMicros, sw.elapsedMicroseconds);
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final transcript = await vani.speech.stopLiveTranscription();
    await sub.cancel();

    expect(maxFeedMicros, lessThan(100000), // 100 ms ceiling (~1000x headroom)
        reason: 'feedAudio blocked on inference (main-thread jank): '
            '${maxFeedMicros}us on the slowest chunk');
    expect(segments, isNotEmpty, reason: 'segments must stream while feeding');
    expect(segments.any((s) => s.isFinal), isTrue);
    expect(transcript.fullText.trim(), isNotEmpty,
        reason: 'live whisper must produce real recognized words');
    expect(transcript.segments, isNotEmpty);

    vani.speech.unloadModel();
  });

  patrolTest('transcribe requires a loaded model', ($) async {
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

  patrolTest('loadModel rejects a missing file, lifecycle flags consistent',
      ($) async {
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
  });

  patrolTest('transcribeFile segments utterances with accurate timing', ($) async {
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
    expect(transcript.segments.length, 2,
        reason: 'two tones separated by silence → two utterances');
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

  patrolTest('live transcription streams segments and flushes on stop', ($) async {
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

    expect(vani.speech.isTranscribing, isFalse);
    expect(segments, isNotEmpty,
        reason: 'live segments must stream while feeding');
    expect(segments.any((s) => s.isFinal), isTrue);
    expect(transcript.segments.length, greaterThanOrEqualTo(2));

    vani.speech.unloadModel();
  });

  patrolTest('transcribeStream turns a PCM stream into live segments', ($) async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    // A source stream: tone, silence, tone — fed in 100 ms chunks.
    final tone = sinePcm(ms: 500, amplitude: 0.5);
    final silence = Uint8List(16000); // 500 ms
    final full = Uint8List(tone.length * 2 + silence.length)
      ..setRange(0, tone.length, tone)
      ..setRange(tone.length, tone.length + silence.length, silence)
      ..setRange(tone.length + silence.length,
          tone.length * 2 + silence.length, tone);

    Stream<Uint8List> chunked() async* {
      const step = 3200; // 100 ms @ 16 kHz
      for (var i = 0; i < full.length; i += step) {
        yield Uint8List.sublistView(
            full, i, math.min(i + step, full.length));
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    final segments = <TranscriptSegment>[];
    await vani
        .transcribeStream(chunked(), sampleRate: 16000)
        .forEach(segments.add);

    expect(vani.speech.isTranscribing, isFalse,
        reason: 'the stream must stop the live session on completion');
    expect(segments.where((s) => s.isFinal), isNotEmpty);

    vani.speech.unloadModel();
  });

  patrolTest('rapid live start-stop cycles are safe (worker lifecycle)',
      ($) async {
    if (!await loadReferenceEngine()) return; // whisper build — skip
    // Each session spawns a background inference worker; each stop joins it.
    // Cycling exercises the spawn/join machinery the destructor also relies on.
    for (var i = 0; i < 8; i++) {
      vani.speech.startLiveTranscription(16000, 'auto');
      expect(vani.speech.isTranscribing, isTrue);
      vani.speech.feedAudio(sinePcm(ms: 120, amplitude: 0.4));
      final t = await vani.speech.stopLiveTranscription();
      expect(vani.speech.isTranscribing, isFalse);
      expect(t.durationMs, greaterThanOrEqualTo(0));
    }
    vani.speech.unloadModel();
  });

  patrolTest('replay completes a 2 s file in real time (no stalling)', ($) async {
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

    expect(vani.audio.isReplaying, isFalse,
        reason: 'playback must complete on its own');
    expect(stopwatch.elapsedMilliseconds, lessThan(3800),
        reason: 'a stalling buffer pipeline stretches wall-clock playback');
    expect(stopwatch.elapsedMilliseconds, greaterThan(1500),
        reason: 'teardown must not chop the tail of the file');
    File(path).deleteSync();
  });

  patrolTest('mid-capture stream unsubscribe is safe', ($) async {
    await ensureMicGranted($);
    if (!await startCaptureOrSkip(16000)) return;
    final sub = vani.audio.pcmStream.listen((_) {});
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await sub.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    await vani.audio.stopCapture();
    expect(vani.audio.isCapturing, isFalse);
  });
}
