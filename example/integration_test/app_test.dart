// Example-app UI checks against the real plugin:
//   flutter test integration_test/app_test.dart -d <macos|windows|linux>

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nitro_vani_example/main.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:nitro_vani/nitro_vani.dart';
import 'package:nitro_vani_example/model_catalog.dart';
import 'package:nitro_vani_example/vani_controller.dart';
import 'package:path_provider/path_provider.dart';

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

  test('ModelCatalog is pluggable and user models round-trip', () {
    final catalog = ModelCatalog.defaults();
    const custom = SpeechModel(
      id: 'my-custom-model',
      label: 'My Model',
      detail: 'Custom engine model',
      filename: 'custom.gguf',
      approxMb: 42,
      engine: 'transcribe',
      urlOverride: 'https://example.com/custom.gguf',
      userAdded: true,
    );
    expect(catalog.register(custom), isTrue);
    expect(catalog.register(custom), isFalse);
    expect(catalog.byId('my-custom-model'), same(custom));
    expect(catalog.userAddedModels, contains(custom));
    final roundTrip = SpeechModel.fromJson(custom.toJson());
    expect(roundTrip.id, custom.id);
    expect(roundTrip.engine, 'transcribe');
    expect(roundTrip.url, 'https://example.com/custom.gguf');
    expect(roundTrip.userAdded, isTrue);
    expect(catalog.remove('my-custom-model'), same(custom));
    expect(catalog.byId('my-custom-model'), isNull);
  });

  test('any model URL can be downloaded, loaded and removed; custom file '
      'supports explicit engine', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      if (request.uri.path.endsWith('/missing.model')) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = 4;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    });
    final ctrl = VaniController();
    final customFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'nitro_vani_custom_${DateTime.now().microsecondsSinceEpoch}.custom',
    );
    try {
      await ctrl.ready;
      expect(ctrl.availableEngines.value, contains('reference'));
      expect(
        await ctrl.addModelFromUrl(url: 'ftp://example.com/x.model'),
        isNull,
      );
      expect(ctrl.error.value, contains('http:// or https://'));
      expect(
        await ctrl.addModelFromUrl(
          url: 'http://127.0.0.1:${server.port}/missing.model',
          engine: 'reference',
          id: 'failed-url-model',
        ),
        isNull,
      );
      expect(ctrl.error.value, contains('failed'));
      expect(ctrl.modelById('failed-url-model'), isNull);
      expect(ctrl.models.value.any((m) => m.id == 'failed-url-model'), isFalse);
      final model = await ctrl.addModelFromUrl(
        url: 'http://127.0.0.1:${server.port}/tiny.model',
        label: 'URL Tiny',
        engine: 'reference',
        id: 'test-url-model',
      );
      expect(model, isNotNull);
      expect(ctrl.models.value.any((m) => m.id == 'test-url-model'), isTrue);
      expect(ctrl.modelLoaded.value, isTrue);
      expect(ctrl.activeModelId.value, 'test-url-model');
      expect(ctrl.activeEngine.value, 'reference');
      expect(ctrl.installedModelIds.value, contains('test-url-model'));

      await ctrl.deleteModel(model!);
      expect(ctrl.modelById('test-url-model'), isNull);
      expect(ctrl.models.value.any((m) => m.id == 'test-url-model'), isFalse);
      expect(ctrl.modelLoaded.value, isFalse);

      customFile.writeAsBytesSync([9, 8, 7]);
      await ctrl.loadCustomModel(customFile.path, engine: 'reference');
      expect(ctrl.modelLoaded.value, isTrue);
      expect(ctrl.activeModelId.value, 'custom');
      expect(ctrl.activeEngine.value, 'reference');
      final pref = File(
        '${(await getApplicationSupportDirectory()).path}'
        '${Platform.pathSeparator}model_pref.json',
      );
      expect(pref.existsSync(), isTrue);
      final prefJson = jsonDecode(pref.readAsStringSync()) as Map;
      expect(prefJson['activeId'], 'custom');
      expect(prefJson['customPath'], customFile.path);
      expect(prefJson['customEngine'], 'reference');
    } finally {
      ctrl.dispose();
      await server.close(force: true);
      if (customFile.existsSync()) customFile.deleteSync();
      final vani = NitroVani.instance;
      if (vani.speech.isModelLoaded) {
        try {
          vani.speech.unloadModel();
        } catch (_) {}
      }
    }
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

  testWidgets('studio layout adapts to medium and narrow viewports', (
    tester,
  ) async {
    for (final size in [const Size(900, 760), const Size(430, 900)]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(const MyApp());
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('Recorder'), findsOneWidget);
      expect(find.text('Transcript'), findsOneWidget);
      expect(find.text('Start Capture'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.binding.setSurfaceSize(null);
  });
}
