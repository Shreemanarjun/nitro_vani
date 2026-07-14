import 'dart:async';

import 'vani_audio.native.dart';
import 'vani_permission.native.dart';
import 'vani_processor.native.dart';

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
