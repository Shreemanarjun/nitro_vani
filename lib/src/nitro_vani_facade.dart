import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'vani_audio.native.dart';
import 'vani_permission.native.dart';
import 'vani_processor.native.dart';
import 'vani_speech.native.dart';

/// Convenience facade over the three NitroVani modules.
///
/// Power users can use the spec singletons directly:
/// [VaniPermission.instance], [VaniAudio.instance], [VaniProcessor.instance].
class NitroVani {
  NitroVani._();

  static final NitroVani instance = NitroVani._();

  VaniPermission get permission => VaniPermission.instance;
  VaniAudio get audio => VaniAudio.instance;
  VaniProcessor get processor => VaniProcessor.instance;
  VaniSpeech get speech => VaniSpeech.instance;

  /// Checks the mic permission and prompts when it is still undetermined.
  /// Returns the final status without ever prompting twice.
  Future<MicPermissionStatus> ensurePermission() async {
    final status = await permission.checkPermission();
    if (status == MicPermissionStatus.notDetermined) {
      return permission.requestPermission();
    }
    return status;
  }

  /// Starts mic capture and, when [outputFile] is set, pipes [VaniAudio.pcmStream]
  /// into the shared C++ WAV writer. The returned session's
  /// [RecordingSession.stop] awaits both device shutdown and WAV finalization.
  Future<RecordingSession> startRecording({
    int sampleRate = 16000,
    String? outputFile,
  }) async {
    int? handle;
    StreamSubscription<PcmChunk>? sub;
    if (outputFile != null) {
      handle = processor.wavWriterOpen(outputFile, sampleRate, 1);
      sub = audio.pcmStream.listen(
        (chunk) => processor.wavWriterAppend(handle!, chunk.pcmData),
      );
    }
    try {
      await audio.startCapture(sampleRate);
    } catch (_) {
      await sub?.cancel();
      if (handle != null) processor.wavWriterAbort(handle);
      rethrow;
    }
    return RecordingSession._(this, handle, sub, outputFile);
  }
}

/// A live recording started via [NitroVani.startRecording].
extension NitroVaniStreaming on NitroVani {
  /// Transcribes an audio file of ANY supported format (WAV / MP3 / FLAC).
  /// WAV goes straight to [VaniSpeech.transcribeFile]; other formats are first
  /// decoded to a temporary 16-bit WAV via [VaniProcessor.transcodeToWav], then
  /// transcribed and the temp file removed. Requires a loaded model.
  Future<Transcript> transcribeAudioFile(
    String path, {
    String language = 'auto',
    int sampleRate = 16000,
  }) async {
    if (path.toLowerCase().endsWith('.wav')) {
      return speech.transcribeFile(path, language);
    }
    final tmp = '${Directory.systemTemp.path}'
        '/vani_decode_${DateTime.now().microsecondsSinceEpoch}.wav';
    await processor.transcodeToWav(path, tmp, sampleRate);
    try {
      return await speech.transcribeFile(tmp, language);
    } finally {
      try {
        File(tmp).deleteSync();
      } catch (_) {}
    }
  }

  /// Real-time transcription of an arbitrary PCM stream (e.g.
  /// `vani.audio.pcmStream` during capture, or your own source): feeds each
  /// chunk into [VaniSpeech] and yields recognized segments live.
  ///
  /// Requires a model to be loaded first ([VaniSpeech.loadModel]). The
  /// returned stream completes when [source] is done or its subscription is
  /// cancelled, flushing the final transcript.
  ///
  /// ```dart
  /// await vani.speech.loadModel(modelPath);
  /// final sub = vani.transcribeStream(
  ///   vani.audio.pcmStream.map((c) => c.pcmData),
  ///   sampleRate: 16000,
  /// ).listen((seg) => print('${seg.startMs}ms: ${seg.text}'));
  /// await vani.startRecording(sampleRate: 16000);
  /// ```
  Stream<TranscriptSegment> transcribeStream(
    Stream<Uint8List> source, {
    int sampleRate = 16000,
    String language = 'auto',
  }) {
    late StreamController<TranscriptSegment> controller;
    StreamSubscription<Uint8List>? sourceSub;
    StreamSubscription<TranscriptSegment>? segSub;
    var finishing = false;

    void addSegment(TranscriptSegment segment) {
      if (!controller.isClosed) controller.add(segment);
    }

    // Idempotent teardown: stop feeding, flush the final transcript (its
    // segments still flow through [segSub] into the controller), then close.
    Future<void> finish({required bool closeController}) async {
      if (finishing) return;
      finishing = true;
      await sourceSub?.cancel();
      sourceSub = null;
      if (speech.isTranscribing) {
        await speech.stopLiveTranscription();
      }
      await segSub?.cancel();
      segSub = null;
      if (closeController && !controller.isClosed) {
        await controller.close();
      }
    }

    void start() {
      segSub = speech.liveSegments.listen(addSegment);
      speech.startLiveTranscription(sampleRate, language);
      sourceSub = source.listen(
        speech.feedAudio,
        onDone: () => finish(closeController: true),
        onError: (Object e, StackTrace s) {
          if (!controller.isClosed) controller.addError(e, s);
          finish(closeController: true);
        },
      );
    }

    controller = StreamController<TranscriptSegment>(
      onListen: start,
      onCancel: () => finish(closeController: false),
    );
    return controller.stream;
  }
}

class RecordingSession {
  RecordingSession._(this._vani, this._wavHandle, this._sub, this.outputFile);

  final NitroVani _vani;
  final int? _wavHandle;
  final StreamSubscription<PcmChunk>? _sub;

  /// The WAV file being written, or null for a live-only session.
  final String? outputFile;

  bool _stopped = false;

  /// Stops capture, drains in-flight chunks, and finalizes the WAV file.
  /// Returns the number of PCM data bytes written (0 without [outputFile]).
  Future<int> stop() async {
    if (_stopped) return 0;
    _stopped = true;
    // Native capture thread is joined after this — no further emits.
    await _vani.audio.stopCapture();
    // Let chunks already posted to the Dart port drain into the writer.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    await _sub?.cancel();
    if (_wavHandle != null) {
      return _vani.processor.wavWriterFinalize(_wavHandle);
    }
    return 0;
  }

  /// Stops capture and deletes the partial file instead of finalizing it.
  Future<void> abort() async {
    if (_stopped) return;
    _stopped = true;
    await _vani.audio.stopCapture();
    await _sub?.cancel();
    if (_wavHandle != null) {
      _vani.processor.wavWriterAbort(_wavHandle);
    }
  }
}
