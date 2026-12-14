// Example-app UI checks against the real plugin:
//   flutter test integration_test/app_test.dart -d <macos|windows|linux>

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nitro_vani_example/main.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:nitro_vani/nitro_vani.dart';
import 'package:nitro_vani_example/vani_controller.dart';

const _referenceMsg =
    'The bundled reference model is only finding audio chunks.';
const _whisperMsg = 'Markdown will appear here as words are recognized.';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('fileName handles both path separators', () {
    expect(fileName('/a/b/rec.wav'), 'rec.wav');
    expect(fileName(r'C:\Users\me\rec.wav'), 'rec.wav');
    expect(fileName(r'C:\mixed/dir\rec.wav'), 'rec.wav');
    expect(fileName('rec.wav'), 'rec.wav');
  });

  test('fileName / joinPath handle platform separators', () {
    expect(joinPath('dir', 'a.wav'), 'dir${Platform.pathSeparator}a.wav');
    expect(fileName(joinPath(joinPath('x', 'y'), 'z.wav')), 'z.wav');
  });

  test(
    'switching recordings restarts native playback on the new file',
    () async {
      final vani = NitroVani.instance;
      Future<String> wav(String name, int ms) async {
        final path = joinPath(Directory.systemTemp.path, name);
        final h = vani.processor.wavWriterOpen(path, 16000, 1);
        vani.processor.wavWriterAppend(h, Uint8List(32 * ms)); // silence
        await vani.processor.wavWriterFinalize(h);
        return path;
      }

      final a = await wav('switch_a.wav', 3000);
      final b = await wav('switch_b.wav', 2000);
      final ctrl = VaniController();
      try {
        await ctrl.startReplay(a);
        if (!vani.audio.isReplaying) {
          // Headless CI without an output device: nothing to switch.
          expect(
            const bool.fromEnvironment('CI'),
            isTrue,
            reason: '${ctrl.error.value}',
          );
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 900));
        expect(vani.audio.replayPositionMs, greaterThan(400));

        await ctrl.startReplay(b);
        expect(ctrl.replayFilePath.value, b);
        expect(ctrl.replayDurationMs.value, 2000);
        expect(vani.audio.isReplaying, isTrue);
        expect(
          vani.audio.replayPositionMs,
          lessThan(400),
          reason: 'the new file must start from 0, not continue the old one',
        );

        await ctrl.stopReplay();
        expect(vani.audio.isReplaying, isFalse);
        expect(ctrl.replayFilePath.value, isNull);
      } finally {
        ctrl.dispose();
        for (final path in [a, b]) {
          final f = File(path);
          if (f.existsSync()) f.deleteSync();
        }
      }
    },
  );

  testWidgets('transcript empty state matches the loaded model', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900)); // wide layout
    await tester.pumpWidget(const MyApp());

    // Model init is async (reference copy, whisper load, or first-run fetch).
    // The reference hint is only correct while the reference engine is the
    // active model; with a whisper model loaded it must never show.
    bool settled() =>
        find.text(_whisperMsg).evaluate().isNotEmpty ||
        (find.text(_referenceMsg).evaluate().isNotEmpty &&
            find.textContaining('Reference (bundled)').evaluate().isNotEmpty);
    for (var i = 0; i < 240 && !settled(); i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(
      settled(),
      isTrue,
      reason: 'reference hint shown without the reference model active',
    );
    expect(
      find.text(_whisperMsg).evaluate().length +
          find.text(_referenceMsg).evaluate().length,
      1,
      reason: 'exactly one empty-state message',
    );
    // The fake navigation rail entries are gone (they had no handlers).
    for (final tip in ['Capture', 'Transcript', 'Recordings']) {
      expect(
        find.byWidgetPredicate((w) => w is Tooltip && w.message == tip),
        findsNothing,
      );
    }
    await tester.pumpWidget(const SizedBox()); // dispose the controller
    await tester.binding.setSurfaceSize(null);
  });
}
