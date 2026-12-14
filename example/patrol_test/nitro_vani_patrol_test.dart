// Runs the shared suite under Patrol (Android / iOS / macOS):
//   patrol test -t patrol_test/nitro_vani_patrol_test.dart
// Patrol's native automation taps "Allow" on the mic-permission dialog.

import 'package:nitro_vani/nitro_vani.dart';
import 'package:patrol/patrol.dart';

import '../integration_test/vani_suite.dart';

void main() {
  late PatrolIntegrationTester current;

  /// Triggers the OS prompt via the plugin API (not awaited — it blocks until
  /// the user acts) and lets Patrol tap "Allow". No-op when already granted
  /// (e.g. CI pre-grants via `adb shell pm grant`).
  Future<MicPermissionStatus> ensureMicGranted() async {
    final vani = NitroVani.instance;
    final status = await vani.permission.checkPermission();
    if (status == MicPermissionStatus.granted) return status;
    final request = vani.permission.requestPermission();
    await Future<void>.delayed(const Duration(seconds: 1));
    try {
      await current.platformAutomator.mobile.grantPermissionWhenInUse();
    } catch (_) {
      // No dialog appeared (auto-granted or unsupported platform).
    }
    return request.timeout(
      const Duration(seconds: 10),
      onTimeout: () => vani.permission.checkPermission(),
    );
  }

  vaniSuite(
    vaniTest: (name, body) => patrolTest(name, ($) async {
      current = $;
      await body();
    }),
    ensureMic: ensureMicGranted,
  );
}
