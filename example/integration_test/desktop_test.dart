// Runs the shared suite with flutter_test on desktop / iOS simulator:
//   flutter test integration_test/desktop_test.dart -d <macos|windows|linux|udid>
// The OS mic prompt can't be automated here; CI pre-grants where needed.

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'vani_suite.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  vaniSuite(
    // Whisper inference in a debug build outlasts the 30 s default.
    vaniTest: (name, body) => test(name, () async {
      await body();
      // Spread completion events so integration_test's result drain keeps up
      // on fast macOS suites (otherwise the tool undercounts and exits 1).
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }, timeout: const Timeout(Duration(minutes: 5))),
    ensureMic: () async => null,
  );
}
