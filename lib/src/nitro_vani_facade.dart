import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'vani_audio.native.dart';
import 'vani_paths.dart';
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
    final handle =
        outputFile == null
            ? null
            : processor.wavWriterOpen(outputFile, sampleRate, 1);
    final session = RecordingSession._(this, handle, outputFile);
    try {
      await audio.startCapture(sampleRate);
    } catch (_) {
      await session._release(finalize: false);
      rethrow;
    }
    return session;
  }
}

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
    if (isWavPath(path)) {
      return speech.transcribeFile(path, language);
    }
    final tmp = decodeTempWavPath();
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
    Future<void>? finishing;
    final emittedFinalKeys = <String>{};

    String segmentKey(TranscriptSegment segment) =>
        '${segment.startMs}:${segment.endMs}:${segment.text}:${segment.isFinal}';

    // Idempotent teardown shared by onDone / onError / onCancel: every caller
    // awaits the same in-flight flush. Stop feeding, flush the final
    // transcript, then forward any final segments whose live-stream event
    // lost the race with cancellation, then close.
    Future<void> finish() =>
        finishing ??= () async {
          await sourceSub?.cancel();
          Transcript? finalTranscript;
          try {
            if (speech.isTranscribing) {
              finalTranscript = await speech.stopLiveTranscription();
            }
          } catch (e, s) {
            if (!controller.isClosed) controller.addError(e, s);
          }
          await segSub?.cancel();
          if (finalTranscript != null) {
            for (final segment in finalTranscript.segments) {
              if (!segment.isFinal) continue;
              if (!emittedFinalKeys.add(segmentKey(segment))) continue;
              if (!controller.isClosed) controller.add(segment);
            }
          }
          if (!controller.isClosed) unawaited(controller.close());
        }();

    void start() {
      segSub = speech.liveSegments.listen((segment) {
        if (segment.isFinal) emittedFinalKeys.add(segmentKey(segment));
        if (!controller.isClosed) controller.add(segment);
      });
      try {
        speech.startLiveTranscription(sampleRate, language);
      } catch (e, s) {
        controller.addError(e, s);
        // Not chained into close(): closing fires onCancel, which returns
        // [finishing] — awaiting close() there would deadlock.
        finishing = segSub!.cancel();
        unawaited(controller.close());
        return;
      }
      sourceSub = source.listen(
        speech.feedAudio,
        onDone: finish,
        onError: (Object e, StackTrace s) {
          if (!controller.isClosed) controller.addError(e, s);
          finish();
        },
      );
    }

    controller = StreamController<TranscriptSegment>(
      onListen: start,
      onCancel: finish,
    );
    return controller.stream;
  }
}

extension VaniSpeechEngines on VaniSpeech {
  /// Names of all registered recognition engines (built-ins + plug-ins), in
  /// registration order.
  List<String> get availableEngines => listEngines();
}

/// A live recording started via [NitroVani.startRecording].
class RecordingSession {
  RecordingSession._(this._vani, this._wavHandle, this.outputFile) {
    final handle = _wavHandle;
    if (handle != null) {
      _sub = _vani.audio.pcmStream.listen((chunk) {
        _chunks++;
        _vani.processor.wavWriterAppend(handle, chunk.pcmData);
      });
    }
  }

  final NitroVani _vani;
  final int? _wavHandle;
  StreamSubscription<PcmChunk>? _sub;
  var _chunks = 0;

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
    return _release(finalize: true);
  }

  /// Stops capture and deletes the partial file instead of finalizing it.
  Future<void> abort() async {
    if (_stopped) return;
    _stopped = true;
    await _vani.audio.stopCapture();
    await _release(finalize: false);
  }

  Future<int> _release({required bool finalize}) async {
    final handle = _wavHandle;
    if (finalize && _sub != null) {
      // Chunks already posted to the Dart port (and coalesced batches flushed
      // on ack) can still be queued: wait until the stream goes quiet.
      for (var i = 0; i < 50; i++) {
        final seen = _chunks;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        if (_chunks == seen) break;
      }
    }
    await _sub?.cancel();
    if (handle == null) return 0;
    if (finalize) return _vani.processor.wavWriterFinalize(handle);
    _vani.processor.wavWriterAbort(handle);
    return 0;
  }
}
