import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nitro_vani/src/vani_paths.dart';

void main() {
  test('isWavPath matches wav extensions case-insensitively', () {
    expect(isWavPath('audio.wav'), isTrue);
    expect(isWavPath('AUDIO.WAV'), isTrue);
    expect(isWavPath('/tmp/mix.WaV'), isTrue);
    expect(isWavPath('audio.mp3'), isFalse);
    expect(isWavPath('audio.wav.part'), isFalse);
    expect(isWavPath(''), isFalse);
  });

  test('decodeTempWavPath joins with the platform separator', () {
    final ts = DateTime.utc(2026, 12, 15, 0, 0, 0, 1, 2);
    final dir = Directory.systemTemp.path;
    final path = decodeTempWavPath(directory: dir, timestamp: ts);
    expect(
      path,
      '$dir${Platform.pathSeparator}vani_decode_${ts.microsecondsSinceEpoch}.wav',
    );
    expect(isWavPath(path), isTrue);
  });

  test('decodeTempWavPath defaults to system temp and current time', () {
    final before = DateTime.now().microsecondsSinceEpoch;
    final path = decodeTempWavPath();
    final after = DateTime.now().microsecondsSinceEpoch;
    expect(
      path,
      startsWith(
        '${Directory.systemTemp.path}${Platform.pathSeparator}vani_decode_',
      ),
    );
    final stamp = int.parse(
      path.substring(
        path.lastIndexOf('vani_decode_') + 'vani_decode_'.length,
        path.length - '.wav'.length,
      ),
    );
    expect(stamp, inInclusiveRange(before, after));
  });
}
