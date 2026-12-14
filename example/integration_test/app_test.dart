// Example-app UI checks against the real plugin:
//   flutter test integration_test/app_test.dart -d <macos|windows|linux>

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nitro_vani_example/main.dart';
import 'package:nitro_vani_example/vani_controller.dart' show fileName;

const _referenceMsg = 'The bundled reference model is only finding audio chunks.';
const _whisperMsg = 'Markdown will appear here as words are recognized.';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('fileName handles both path separators', () {
    expect(fileName('/a/b/rec.wav'), 'rec.wav');
    expect(fileName(r'C:\Users\me\rec.wav'), 'rec.wav');
    expect(fileName(r'C:\mixed/dir\rec.wav'), 'rec.wav');
    expect(fileName('rec.wav'), 'rec.wav');
  });

  testWidgets('transcript empty state matches the loaded model', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900)); // wide layout
    await tester.pumpWidget(const MyApp());

    // Model init is async (reference copy, or a whisper load from disk).
    // The reference hint is only correct while the reference engine is the
    // active model; with a whisper model loaded it must never show.
    bool settled() =>
        find.text(_whisperMsg).evaluate().isNotEmpty ||
        (find.text(_referenceMsg).evaluate().isNotEmpty &&
            find.textContaining('Reference (bundled)').evaluate().isNotEmpty);
    for (var i = 0; i < 120 && !settled(); i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(settled(), isTrue,
        reason: 'reference hint shown without the reference model active');
    expect(
      find.text(_whisperMsg).evaluate().length +
          find.text(_referenceMsg).evaluate().length,
      1,
      reason: 'exactly one empty-state message',
    );
    // The fake navigation rail entries are gone (they had no handlers).
    for (final tip in ['Capture', 'Transcript', 'Recordings']) {
      expect(find.byWidgetPredicate((w) => w is Tooltip && w.message == tip),
          findsNothing);
    }
    await tester.pumpWidget(const SizedBox()); // dispose the controller
    await tester.binding.setSurfaceSize(null);
  });
}
