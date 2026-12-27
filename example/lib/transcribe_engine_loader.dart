import 'dart:ffi';
import 'dart:io';

import 'package:nitro_vani/nitro_vani.dart';
import 'package:path_provider/path_provider.dart';

/// Kept alive for the process lifetime: the native engine registry holds
/// function pointers into these libraries.
final List<DynamicLibrary> _loadedEngineLibraries = [];

/// Registers the optional transcribe.cpp (Moonshine/Nemotron) engine plug-in.
Future<bool> registerTranscribeEngine() => _registerEnginePlugin(
  engineName: 'transcribe',
  symbolName: 'vani_transcribe_engine',
  libBaseName: 'vani_transcribe_engine',
);

/// Registers the optional TinyASR engine plug-in.
Future<bool> registerTinyAsrEngine() => _registerEnginePlugin(
  engineName: 'tinyasr',
  symbolName: 'vani_tinyasr_engine',
  libBaseName: 'vani_tinyasr_engine',
);

/// Finds [symbolName] in a statically linked app or a standalone shared
/// library (`lib<libBaseName>.dylib`/`.so` or `<libBaseName>.dll`).
Future<bool> _registerEnginePlugin({
  required String engineName,
  required String symbolName,
  required String libBaseName,
}) async {
  final speech = NitroVani.instance.speech;
  if (speech.availableEngines.contains(engineName)) return true;

  Pointer<Void>? findSymbol(DynamicLibrary lib) {
    try {
      final fn = lib
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            symbolName,
          );
      return fn();
    } catch (_) {
      return null;
    }
  }

  void register(DynamicLibrary lib, Pointer<Void> symbol) {
    if (speech.registerEngine(symbol.address)) {
      _loadedEngineLibraries.add(lib);
    }
  }

  try {
    final proc = DynamicLibrary.process();
    final symbol = findSymbol(proc);
    if (symbol != null) {
      register(proc, symbol);
      if (speech.availableEngines.contains(engineName)) return true;
    }
  } catch (_) {}

  final libName = Platform.isMacOS
      ? 'lib$libBaseName.dylib'
      : Platform.isWindows
      ? '$libBaseName.dll'
      : 'lib$libBaseName.so';
  final candidates = <String>[];
  try {
    final support = await getApplicationSupportDirectory();
    candidates.add('${support.path}${Platform.pathSeparator}$libName');
  } catch (_) {}
  try {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    candidates.add('$exeDir${Platform.pathSeparator}$libName');
    candidates.add(
      '$exeDir${Platform.pathSeparator}..${Platform.pathSeparator}'
      'Frameworks${Platform.pathSeparator}$libName',
    );
  } catch (_) {}

  for (final path in candidates) {
    if (!File(path).existsSync()) continue;
    try {
      final lib = DynamicLibrary.open(path);
      final symbol = findSymbol(lib);
      if (symbol != null) {
        register(lib, symbol);
        if (speech.availableEngines.contains(engineName)) return true;
      }
    } catch (_) {}
  }

  try {
    final lib = DynamicLibrary.open(libName);
    final symbol = findSymbol(lib);
    if (symbol != null) register(lib, symbol);
  } catch (_) {}
  return speech.availableEngines.contains(engineName);
}
