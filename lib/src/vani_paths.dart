import 'dart:io';

/// True when [path] names a WAV file, regardless of extension casing.
bool isWavPath(String path) => path.toLowerCase().endsWith('.wav');

/// Temporary 16-bit WAV path used when decoding non-WAV audio for
/// transcription. Built with the platform separator so it is valid on every
/// desktop/mobile OS.
String decodeTempWavPath({String? directory, DateTime? timestamp}) {
  final base = directory ?? Directory.systemTemp.path;
  final stamp = (timestamp ?? DateTime.now()).microsecondsSinceEpoch;
  return '$base${Platform.pathSeparator}vani_decode_$stamp.wav';
}
