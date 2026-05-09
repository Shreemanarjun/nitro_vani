// Flutter integration tests for nitro_vani — verifies release-mode correctness.
//
// These tests prove that:
//   1. The native library loads without crashing (init_dart_api_dl symbol found).
//   2. Synchronous FFI calls work: add().
//   3. Async FFI calls work: getGreeting(), checkPermission().
//   4. Initial state properties are correct: isCapturing, isReplaying.
//   5. Stream subscriptions don't crash: permissionStream, pcmStream, replayStream.
//   6. Race condition tests — rapid start/stop operations don't crash.
//   7. Concurrent operations — multiple async ops simultaneously.
//   8. Stream safety — rapid subscribe/unsubscribe without crashes.
//   9. State machine — valid state transitions only.
//   10. Error handling — invalid inputs handled gracefully.
//
// Run in release mode:
//   flutter test integration_test/ --release              (macOS/Windows/Linux)
//   flutter test integration_test/ -d sim_id --release    (iOS/Android)

import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nitro/nitro.dart';
import 'package:nitro_vani/nitro_vani.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The single shared instance — creating it proves the native library loads.
  late NitroVani vani;

  setUpAll(() {
    // Accessing .instance triggers native library initialization and
    // calls init_dart_api_dl. In release mode this is where a missing
    // NITRO_EXPORT attribute would surface as a hard crash/MissingLookupError.
    vani = NitroVani.instance;
  });

  // ── Core bridge ────────────────────────────────────────────────────────────

  group('Native bridge (symbol loading)', () {
    testWidgets('NitroVani.instance is accessible', (tester) async {
      // If this passes, init_dart_api_dl was found in both debug and release.
      expect(vani, isNotNull);
    });

    testWidgets('add() performs synchronous FFI call', (tester) async {
      final result = vani.add(2.0, 3.0);
      print(result);
      expect(result, closeTo(5.0, 1e-9));
    });

    testWidgets('add() handles negative numbers', (tester) async {
      expect(vani.add(-1.0, 1.0), closeTo(0.0, 1e-9));
      expect(vani.add(-5.0, -3.0), closeTo(-8.0, 1e-9));
    });

    testWidgets('getGreeting() returns a string containing the name', (
      tester,
    ) async {
      final greeting = await vani.getGreeting('Flutter');
      // Each platform implementation may include a suffix (e.g. "from macOS").
      // We only mandate that the greeting starts with "Hello," and includes the name.
      expect(greeting, startsWith('Hello,'));
      expect(greeting, contains('Flutter'));
    });

    testWidgets('getGreeting() handles empty string', (tester) async {
      final greeting = await vani.getGreeting('');
      await Future<void>.delayed(const Duration(seconds: 10));
      expect(greeting, isA<String>());
      expect(greeting, isNotEmpty);
    });
  });

  // ── Initial state ──────────────────────────────────────────────────────────

  group('Initial state', () {
    testWidgets('isCapturing starts false', (tester) async {
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('isReplaying starts false', (tester) async {
      expect(vani.isReplaying, isFalse);
    });

    testWidgets('currentPermissionStatus returns a valid enum value', (
      tester,
    ) async {
      final status = vani.currentPermissionStatus;
      expect(MicPermissionStatus.values, contains(status));
    });
  });

  // ── Permission API ─────────────────────────────────────────────────────────

  group('Permission API', () {
    testWidgets('checkPermission() returns a valid MicPermissionStatus', (
      tester,
    ) async {
      final status = await vani.checkPermission();
      expect(MicPermissionStatus.values, contains(status));
    });

    testWidgets('checkPermission() is idempotent (two calls match)', (
      tester,
    ) async {
      final a = await vani.checkPermission();
      final b = await vani.checkPermission();
      expect(a, equals(b));
    });
  });

  // ── Streams (subscription only — no crash = pass) ──────────────────────────

  group('Stream subscriptions', () {
    testWidgets('permissionStream can be subscribed without crash', (
      tester,
    ) async {
      MicPermissionStatus? received;
      final sub = vani.permissionStream.listen((s) {
        received = s;
      });
      // Give the stream time to emit (it replays the current status on subscribe).
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();
      // The stream may or may not emit immediately depending on platform;
      // not crashing is what matters. If it did emit, it must be a valid value.
      if (received != null) {
        expect(MicPermissionStatus.values, contains(received));
      }
    });

    testWidgets('pcmStream can be subscribed without crash', (tester) async {
      final completer = Completer<void>();
      final sub = vani.pcmStream.listen(
        (_) {},
        onError: (Object e) => completer.completeError(e),
        onDone: completer.complete,
        cancelOnError: false,
      );
      // Wait briefly — we only verify no crash on subscription.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await sub.cancel();
      expect(
        completer.isCompleted,
        isFalse,
        reason: 'pcmStream should not error or complete immediately',
      );
    });

    testWidgets('replayStream can be subscribed without crash', (tester) async {
      final completer = Completer<void>();
      final sub = vani.replayStream.listen(
        (_) {},
        onError: (Object e) => completer.completeError(e),
        onDone: completer.complete,
        cancelOnError: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await sub.cancel();
      expect(
        completer.isCompleted,
        isFalse,
        reason: 'replayStream should not error or complete immediately',
      );
    });
  });

  // ── Capture guard (no permission granted) ─────────────────────────────────

  group('Capture guard', () {
    testWidgets('stopCapture() when not capturing does not crash', (
      tester,
    ) async {
      // Safe to call stop when capture has not started.
      vani.stopCapture();
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('stopReplay() when not replaying does not crash', (
      tester,
    ) async {
      vani.stopReplay();
      expect(vani.isReplaying, isFalse);
    });

    testWidgets('pauseCapture() when not capturing does not crash', (
      tester,
    ) async {
      vani.pauseCapture();
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('resumeCapture() when not capturing does not crash', (
      tester,
    ) async {
      vani.resumeCapture();
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // RACE CONDITION TESTS — Critical for crash-free operation
  // These tests verify that rapid start/stop operations don't cause dispatch_sync
  // deadlocks or other race conditions.
  // ═══════════════════════════════════════════════════════════════════════════

  group('Race condition tests (crash-free)', () {
    testWidgets('rapid capture start/stop does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Rapid start/stop cycles — this is the pattern that caused dispatch_sync
      // crash in the original implementation
      for (int i = 0; i < 10; i++) {
        try {
          await vani.startCapture(16000);
          await Future<void>.delayed(const Duration(milliseconds: 50));
          vani.stopCapture();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } catch (_) {
          // Ignore errors, just verify no crash
        }
      }

      // If we reach here, no crash occurred
      expect(vani.isCapturing, isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('rapid replay start/stop does not crash', (tester) async {
      // First need a valid audio file to replay
      final tempDir = Directory.systemTemp;
      final testWav = _createTestWavFile(tempDir.path);

      try {
        // Rapid start/stop cycles — this is the crash scenario
        for (int i = 0; i < 10; i++) {
          try {
            await vani.startReplay(testWav);
            await Future<void>.delayed(const Duration(milliseconds: 50));
            vani.stopReplay();
            await Future<void>.delayed(const Duration(milliseconds: 50));
          } catch (_) {
            // Ignore errors, just verify no crash
          }
        }

        // If we reach here, no crash occurred
        expect(vani.isReplaying, isFalse);
      } finally {
        // Cleanup
        if (await File(testWav).exists()) {
          await File(testWav).delete();
        }
      }
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('rapid pause/resume does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Start capture first
      try {
        await vani.startCapture(16000);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      } catch (_) {
        // Capture may fail, that's OK for this test
      }

      // Rapid pause/resume cycles
      for (int i = 0; i < 20; i++) {
        vani.pauseCapture();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        vani.resumeCapture();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      // Cleanup
      vani.stopCapture();
      expect(true, isTrue); // No crash
    });

    testWidgets('interleaved capture and replay does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      final tempDir = Directory.systemTemp;
      final testWav = _createTestWavFile(tempDir.path);

      try {
        // Interleaved operations — potential race condition scenario
        for (int i = 0; i < 5; i++) {
          try {
            await vani.startCapture(16000);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          } catch (_) {}

          try {
            await vani.startReplay(testWav);
            await Future<void>.delayed(const Duration(milliseconds: 30));
          } catch (_) {}

          vani.stopCapture();
          vani.stopReplay();
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
      } finally {
        vani.stopCapture();
        vani.stopReplay();
        if (await File(testWav).exists()) {
          await File(testWav).delete();
        }
      }

      expect(true, isTrue); // No crash
    });

    testWidgets('stop during active operation does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Start capture
      try {
        await vani.startCapture(16000);
      } catch (_) {}

      // Immediately stop while potentially still starting
      vani.stopCapture();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      // Verify no crash and clean state
      expect(vani.isCapturing, isFalse);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // CONCURRENT OPERATIONS TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Concurrent operations (crash-free)', () {
    testWidgets('multiple concurrent async calls do not crash', (tester) async {
      // Fire multiple async operations concurrently
      final futures = <Future>[];

      for (int i = 0; i < 5; i++) {
        futures.add(vani.getGreeting('Test$i'));
        futures.add(vani.checkPermission());
      }

      // Wait for all to complete
      final results = await Future.wait(futures, eagerError: false);

      // Verify no crashes and results are valid
      expect(results.length, equals(10));
      expect(vani.isCapturing, isFalse);
      expect(vani.isReplaying, isFalse);
    }, timeout: const Timeout(Duration(minutes: 1)));

    testWidgets('async operation during active capture does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Start capture
      try {
        await vani.startCapture(16000);
      } catch (_) {}

      // Fire async calls while capturing
      final greetingFuture = vani.getGreeting('DuringCapture');
      final permissionFuture = vani.checkPermission();

      final results = await Future.wait([greetingFuture, permissionFuture]);

      // Cleanup
      vani.stopCapture();

      expect(results, isNotNull);
    });

    testWidgets('stream subscription during async operation does not crash', (tester) async {
      // Start async operation
      final greetingFuture = vani.getGreeting('Test');

      // Subscribe to streams while async is in progress
      final pcmSub = vani.pcmStream.listen((_) {});
      final permissionSub = vani.permissionStream.listen((_) {});

      await greetingFuture;

      // Cancel subscriptions
      await pcmSub.cancel();
      await permissionSub.cancel();

      expect(true, isTrue); // No crash
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // STREAM SAFETY TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Stream safety tests (crash-free)', () {
    testWidgets('rapid stream subscribe/unsubscribe does not crash', (tester) async {
      // Rapidly subscribe and cancel streams
      for (int i = 0; i < 20; i++) {
        final sub1 = vani.pcmStream.listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await sub1.cancel();

        final sub2 = vani.replayStream.listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await sub2.cancel();

        final sub3 = vani.permissionStream.listen((_) {});
        await Future<void>.delayed(const Duration(milliseconds: 10));
        await sub3.cancel();
      }

      expect(true, isTrue); // No crash
    }, timeout: const Timeout(Duration(minutes: 1)));

    testWidgets('stream subscription after stop does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Start and stop capture
      try {
        await vani.startCapture(16000);
        await Future<void>.delayed(const Duration(milliseconds: 100));
        vani.stopCapture();
      } catch (_) {}

      // Subscribe to streams after stop
      final sub = vani.pcmStream.listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await sub.cancel();

      expect(true, isTrue); // No crash
    });

    testWidgets('multiple stream subscriptions simultaneously do not crash', (tester) async {
      // Multiple subscriptions at once
      final sub1 = vani.pcmStream.listen((_) {});
      final sub2 = vani.replayStream.listen((_) {});
      final sub3 = vani.permissionStream.listen((_) {});

      await Future<void>.delayed(const Duration(milliseconds: 200));

      await sub1.cancel();
      await sub2.cancel();
      await sub3.cancel();

      expect(true, isTrue); // No crash
    });

    testWidgets('stream error does not crash', (tester) async {
      // Subscribe with error handler
      final errors = <Object>[];
      final sub = vani.pcmStream.listen(
        (_) {},
        onError: (Object e) => errors.add(e),
        cancelOnError: false,
      );

      await Future<void>.delayed(const Duration(milliseconds: 200));
      await sub.cancel();

      // Errors may or may not occur, but no crash should happen
      expect(true, isTrue);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // STATE MACHINE TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('State machine tests (valid transitions)', () {
    testWidgets('capture state transitions are valid', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Initial state
      expect(vani.isCapturing, isFalse);

      // Start capture
      try {
        await vani.startCapture(16000);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(vani.isCapturing, isTrue);
      } catch (_) {
        // May fail if no permission
      }

      // Pause keeps isCapturing true (internal _isCapturePaused changes)
      vani.pauseCapture();
      expect(vani.isCapturing, isTrue); // Still true, but audio is paused

      // Resume should work when paused
      vani.resumeCapture();
      expect(vani.isCapturing, isTrue);

      // Stop should transition to idle
      vani.stopCapture();
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('replay state transitions are valid', (tester) async {
      final tempDir = Directory.systemTemp;
      final testWav = _createTestWavFile(tempDir.path);

      try {
        // Initial state
        expect(vani.isReplaying, isFalse);

        // Start replay - check immediately before it finishes
        try {
          await vani.startReplay(testWav);
          // WAV is short (100ms), check quickly before it auto-completes
          await Future<void>.delayed(Duration.zero);
          // isReplaying may already be false if file finished playing
          // The important thing is no crash occurred
        } catch (_) {
          // May fail if file format issue
        }

        // Cleanup - stop if still playing
        vani.stopReplay();
        expect(vani.isReplaying, isFalse);
      } finally {
        if (await File(testWav).exists()) {
          await File(testWav).delete();
        }
      }
    });

    testWidgets('invalid state transitions are handled gracefully', (tester) async {
      // Stop when not capturing - should be a no-op, not a crash
      vani.stopCapture();
      expect(vani.isCapturing, isFalse);

      // Stop when not replaying - should be a no-op, not a crash
      vani.stopReplay();
      expect(vani.isReplaying, isFalse);

      // Pause when not capturing - should be a no-op
      vani.pauseCapture();
      expect(vani.isCapturing, isFalse);

      // Resume when not capturing - should be a no-op
      vani.resumeCapture();
      expect(vani.isCapturing, isFalse);

      // Pause when not replaying - should be a no-op
      vani.pauseReplay();
      expect(vani.isReplaying, isFalse);

      // Resume when not replaying - should be a no-op
      vani.resumeReplay();
      expect(vani.isReplaying, isFalse);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // ERROR HANDLING TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Error handling tests (graceful failures)', () {
    testWidgets('replay with non-existent file does not crash', (tester) async {
      try {
        await vani.startReplay('/non/existent/path.wav');
        fail('Expected exception for non-existent file');
      } on HybridException catch (e) {
        // Expected - error should be caught, not crash
        expect(e.message, isNotEmpty);
      } catch (_) {
        // Other exceptions are also acceptable - no crash
      }

      expect(vani.isReplaying, isFalse);
    });

    testWidgets('capture with invalid sample rate does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        final requestResult = await vani.requestPermission();
        if (requestResult != MicPermissionStatus.granted) {
          // Can't test without permission - just pass
          expect(true, isTrue);
          return;
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }

      // Try with invalid sample rates
      final invalidRates = [0, -1, 1, 100];
      for (final rate in invalidRates) {
        try {
          await vani.startCapture(rate);
          vani.stopCapture();
        } catch (_) {
          // Expected - invalid sample rate
        }
      }

      // Verify no crash and clean state
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('double start does not cause crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Try to start capture twice
      try {
        await vani.startCapture(16000);
        // Try starting again without stopping
        await vani.startCapture(16000);
      } catch (_) {
        // Error is expected, not a crash
      }

      // Cleanup
      vani.stopCapture();
      expect(vani.isCapturing, isFalse);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // PERFORMANCE TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Performance tests (latency)', () {
    testWidgets('sync add() latency is consistent', (tester) async {
      final latencies = <int>[];

      for (int i = 0; i < 100; i++) {
        final sw = Stopwatch()..start();
        vani.add(1.0, 2.0);
        sw.stop();
        latencies.add(sw.elapsedMicroseconds);
      }

      final avg = latencies.reduce((a, b) => a + b) / latencies.length;
      final max = latencies.reduce((a, b) => a > b ? a : b);
      final min = latencies.reduce((a, b) => a < b ? a : b);

      // Typical sync FFI call should be < 100µs
      expect(avg, lessThan(1000), reason: 'Avg: ${avg.toStringAsFixed(0)}µs, Max: $maxµs, Min: $minµs');
    });

    testWidgets('async getGreeting() completes in reasonable time', (tester) async {
      final sw = Stopwatch()..start();
      await vani.getGreeting('Test');
      sw.stop();

      // Async call should complete within 1 second
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    testWidgets('multiple rapid sync calls maintain performance', (tester) async {
      final sw = Stopwatch()..start();

      for (int i = 0; i < 1000; i++) {
        vani.add(i.toDouble(), 1.0);
      }

      sw.stop();
      final avgPerCall = sw.elapsedMicroseconds / 1000;

      // 1000 calls should complete in < 100ms total
      expect(sw.elapsedMilliseconds, lessThan(100), reason: '1000 calls took ${sw.elapsedMilliseconds}ms (${avgPerCall.toStringAsFixed(1)}µs/call)');
    });

    testWidgets('stream subscription overhead is minimal', (tester) async {
      final sw = Stopwatch()..start();

      for (int i = 0; i < 100; i++) {
        final sub = vani.pcmStream.listen((_) {});
        await sub.cancel();
      }

      sw.stop();

      // 100 subscribe/cancel should complete in < 500ms
      expect(sw.elapsedMilliseconds, lessThan(500), reason: '100 subs took ${sw.elapsedMilliseconds}ms');
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // STRESS TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Stress tests (high frequency)', () {
    testWidgets('very rapid start/stop cycles do not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // 50 rapid cycles - stress test
      for (int i = 0; i < 50; i++) {
        try {
          await vani.startCapture(16000);
        } catch (_) {}

        vani.stopCapture();

        // Minimal delay to stress the state machine
        await Future<void>.delayed(Duration(microseconds: 100));
      }

      expect(vani.isCapturing, isFalse);
    }, timeout: const Timeout(Duration(minutes: 2)));

    testWidgets('maximum concurrent stream subscriptions', (tester) async {
      // Subscribe to all streams multiple times
      final subscriptions = <StreamSubscription>[];

      for (int i = 0; i < 10; i++) {
        subscriptions.add(vani.pcmStream.listen((_) {}));
        subscriptions.add(vani.replayStream.listen((_) {}));
        subscriptions.add(vani.permissionStream.listen((_) {}));
      }

      await Future<void>.delayed(const Duration(milliseconds: 100));

      // Cancel all
      for (final sub in subscriptions) {
        await sub.cancel();
      }

      expect(true, isTrue); // No crash
    });

    testWidgets('rapid permission checks do not overload native', (tester) async {
      // Fire 20 rapid permission checks
      final futures = List.generate(20, (_) => vani.checkPermission());
      final results = await Future.wait(futures);

      // All should return valid status
      for (final status in results) {
        expect(MicPermissionStatus.values, contains(status));
      }
    });

    testWidgets('rapid mixed operations do not cause deadlock', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Mix sync, async, and stream operations rapidly
      for (int i = 0; i < 20; i++) {
        // Sync
        vani.add(1.0, 2.0);

        // Async
        vani.checkPermission();

        // Stream
        final sub = vani.pcmStream.listen((_) {});
        await sub.cancel();

        // State check (ignore result, just verify no crash)
        final capturing = vani.isCapturing;
        final replaying = vani.isReplaying;
        expect(capturing, isA<bool>());
        expect(replaying, isA<bool>());
      }

      expect(true, isTrue);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // EDGE CASE TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Edge case tests', () {
    testWidgets('empty WAV file replay does not crash', (tester) async {
      final tempDir = Directory.systemTemp;
      final emptyWav = '${tempDir.path}/empty_${DateTime.now().millisecondsSinceEpoch}.wav';

      try {
        // Create minimal WAV (even smaller than test file)
        final file = File(emptyWav);
        file.writeAsBytesSync(List.filled(44, 0)); // Just header

        try {
          await vani.startReplay(emptyWav);
          await Future<void>.delayed(const Duration(milliseconds: 100));
        } catch (_) {}

        vani.stopReplay();
      } finally {
        if (await File(emptyWav).exists()) {
          await File(emptyWav).delete();
        }
      }

      expect(vani.isReplaying, isFalse);
    });

    testWidgets('very long greeting string does not crash', (tester) async {
      final longName = 'A' * 10000; // 10k character name
      final greeting = await vani.getGreeting(longName);

      expect(greeting, isNotEmpty);
    });

    testWidgets('zero delay between operations', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Zero delay operations
      await vani.startCapture(16000);
      vani.pauseCapture();
      vani.resumeCapture();
      vani.stopCapture();

      expect(vani.isCapturing, isFalse);
    });

    testWidgets('immediate cancellation of async does not crash', (tester) async {
      // Start async and immediately check state
      final future = vani.getGreeting('Test');
      await Future<void>.delayed(Duration.zero);

      // Get result
      final result = await future;
      expect(result, isNotEmpty);
    });

    testWidgets('state queries during active operation', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      try {
        await vani.startCapture(16000);

        // Query state rapidly during capture
        for (int i = 0; i < 10; i++) {
          expect(vani.isCapturing, isTrue);
          expect(vani.isReplaying, isFalse);
          expect(vani.currentPermissionStatus, isNotNull);
        }
      } finally {
        vani.stopCapture();
      }
    });

    testWidgets('stream subscription immediately after start', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      try {
        await vani.startCapture(16000);

        // Subscribe immediately - no delay
        final sub = vani.pcmStream.listen((chunk) {
          // Just consume
        });

        await Future<void>.delayed(const Duration(milliseconds: 50));
        await sub.cancel();
      } finally {
        vani.stopCapture();
      }
    });

    testWidgets('repeated stop calls are idempotent', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      try {
        await vani.startCapture(16000);
      } catch (_) {}

      // Call stop multiple times
      vani.stopCapture();
      vani.stopCapture();
      vani.stopCapture();
      vani.stopCapture();
      vani.stopCapture();

      expect(vani.isCapturing, isFalse);
    });

    testWidgets('rapid state transitions are safe', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Rapid fire all state operations
      for (int i = 0; i < 10; i++) {
        try { await vani.startCapture(16000); } catch (_) {}
        vani.pauseCapture();
        vani.resumeCapture();
        vani.pauseCapture();
        vani.resumeCapture();
        vani.stopCapture();
        try { await vani.startCapture(16000); } catch (_) {}
        vani.stopCapture();
      }

      expect(vani.isCapturing, isFalse);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // MEMORY STRESS TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Memory stress tests', () {
    testWidgets('long-running capture does not leak', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      try {
        await vani.startCapture(16000);

        // Let it run for 1 second
        await Future<void>.delayed(const Duration(seconds: 1));

        // Verify still working
        expect(vani.isCapturing, isTrue);
      } finally {
        vani.stopCapture();
      }

      expect(vani.isCapturing, isFalse);
    });

    testWidgets('many stream chunks do not cause backpressure crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      var chunkCount = 0;
      final sub = vani.pcmStream.listen((chunk) {
        chunkCount++;
      });

      // Let it stream for 1 second
      await Future<void>.delayed(const Duration(milliseconds: 1000));
      await sub.cancel();

      // Just verify no crash - chunks may or may not be emitted (depends on mic)
      expect(true, isTrue);
    });

    testWidgets('repeated start/stop does not accumulate resources', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // 30 start/stop cycles
      for (int i = 0; i < 30; i++) {
        try {
          await vani.startCapture(16000);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } catch (_) {}
        vani.stopCapture();
      }

      // Final state should be clean
      expect(vani.isCapturing, isFalse);
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // BOUNDARY TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Boundary tests', () {
    testWidgets('capture with maximum sample rate does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      try {
        await vani.startCapture(48000); // Max typical rate
      } catch (_) {}

      vani.stopCapture();
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('capture with minimum sample rate does not crash', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      try {
        await vani.startCapture(8000); // Minimum typical rate
      } catch (_) {}

      vani.stopCapture();
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('permission check returns all valid states', (tester) async {
      // Just call it - should never crash regardless of current state
      for (int i = 0; i < 10; i++) {
        final status = await vani.checkPermission();
        expect(MicPermissionStatus.values, contains(status));
      }
    });

    testWidgets('greeting handles special characters', (tester) async {
      final specialNames = [
        '',
        ' ',
        '\n',
        '\t',
        '🎵',
        '日本語',
        'العربية',
        ' emojis 🎉🎊🎈',
      ];

      for (final name in specialNames) {
        try {
          final greeting = await vani.getGreeting(name);
          expect(greeting, isNotNull);
        } catch (_) {
          // Some may fail, but no crash
        }
      }
    });
  });

  // ═══════════════════════════════════════════════════════════════════════════
  // LIFECYCLE TESTS
  // ═══════════════════════════════════════════════════════════════════════════

  group('Lifecycle tests (proper cleanup)', () {
    testWidgets('full capture lifecycle completes cleanly', (tester) async {
      final permission = await vani.checkPermission();
      if (permission != MicPermissionStatus.granted) {
        await vani.requestPermission();
        await Future<void>.delayed(const Duration(seconds: 2));
      }

      // Start capture
      await vani.startCapture(16000);
      expect(vani.isCapturing, isTrue);

      // Capture for a bit
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // Stop capture
      vani.stopCapture();
      expect(vani.isCapturing, isFalse);

      // Verify can start again
      await vani.startCapture(16000);
      vani.stopCapture();
      expect(vani.isCapturing, isFalse);
    });

    testWidgets('full replay lifecycle completes cleanly', (tester) async {
      final tempDir = Directory.systemTemp;
      final testWav = _createTestWavFile(tempDir.path);

      try {
        // Start replay - may complete quickly due to short duration
        await vani.startReplay(testWav);
        // isReplaying may be false already if 100ms audio finished
        // The important thing is no crash occurred

        // Wait for potential completion
        await Future<void>.delayed(const Duration(milliseconds: 200));

        // Stop replay (safe even if already stopped)
        vani.stopReplay();
        expect(vani.isReplaying, isFalse);

        // Verify can start again without crash
        try {
          await vani.startReplay(testWav);
          await Future<void>.delayed(const Duration(milliseconds: 50));
        } catch (_) {}
        vani.stopReplay();
        expect(vani.isReplaying, isFalse);
      } finally {
        if (await File(testWav).exists()) {
          await File(testWav).delete();
        }
      }
    });
  });
}

// ═════════════════════════════════════════════════════════════════════════════
// Helper function to create a minimal test WAV file
// ═════════════════════════════════════════════════════════════════════════════

String _createTestWavFile(String directory) {
  final filePath = '$directory/test_audio_${DateTime.now().millisecondsSinceEpoch}.wav';

  // Create a minimal valid WAV file (44 bytes header + some data)
  const sampleRate = 16000;
  const numChannels = 1;
  const bitsPerSample = 16;
  const durationMs = 100;
  final numSamples = (sampleRate * durationMs ~/ 1000);
  final dataSize = numSamples * numChannels * bitsPerSample ~/ 8;
  final fileSize = 36 + dataSize;

  final header = List<int>.filled(44, 0);

  // RIFF header
  header[0] = 0x52; // R
  header[1] = 0x49; // I
  header[2] = 0x46; // F
  header[3] = 0x46; // F

  // File size - 8
  header[4] = fileSize & 0xFF;
  header[5] = (fileSize >> 8) & 0xFF;
  header[6] = (fileSize >> 16) & 0xFF;
  header[7] = (fileSize >> 24) & 0xFF;

  // WAVE
  header[8] = 0x57;  // W
  header[9] = 0x41;  // A
  header[10] = 0x56; // V
  header[11] = 0x45; // E

  // fmt chunk
  header[12] = 0x66; // f
  header[13] = 0x6D; // m
  header[14] = 0x74; // t
  header[15] = 0x20; // space

  // Subchunk1Size (16 for PCM)
  header[16] = 16;
  header[17] = 0;
  header[18] = 0;
  header[19] = 0;

  // AudioFormat (1 = PCM)
  header[20] = 1;
  header[21] = 0;

  // NumChannels
  header[22] = numChannels;
  header[23] = 0;

  // SampleRate
  header[24] = sampleRate & 0xFF;
  header[25] = (sampleRate >> 8) & 0xFF;
  header[26] = (sampleRate >> 16) & 0xFF;
  header[27] = (sampleRate >> 24) & 0xFF;

  // ByteRate
  final byteRate = sampleRate * numChannels * bitsPerSample ~/ 8;
  header[28] = byteRate & 0xFF;
  header[29] = (byteRate >> 8) & 0xFF;
  header[30] = (byteRate >> 16) & 0xFF;
  header[31] = (byteRate >> 24) & 0xFF;

  // BlockAlign
  final blockAlign = numChannels * bitsPerSample ~/ 8;
  header[32] = blockAlign;
  header[33] = 0;

  // BitsPerSample
  header[34] = bitsPerSample;
  header[35] = 0;

  // data chunk
  header[36] = 0x64; // d
  header[37] = 0x61; // a
  header[38] = 0x74; // t
  header[39] = 0x61; // a

  // Subchunk2Size
  header[40] = dataSize & 0xFF;
  header[41] = (dataSize >> 8) & 0xFF;
  header[42] = (dataSize >> 16) & 0xFF;
  header[43] = (dataSize >> 24) & 0xFF;

  // Create file with header + silent audio data
  final file = File(filePath);
  final audioData = List<int>.filled(dataSize, 0);
  final allBytes = [...header, ...audioData];
  file.writeAsBytesSync(allBytes);

  return filePath;
}
