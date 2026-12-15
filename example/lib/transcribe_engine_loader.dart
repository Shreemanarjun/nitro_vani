import 'dart:ffi';
import 'dart:io';

import 'package:nitro_vani/nitro_vani.dart';
import 'package:path_provider/path_provider.dart';

/// Kept alive for the process lifetime: the native engine registry holds
/// function pointers into these libraries.
final List<DynamicLibrary> _loadedEngineLibraries = [];

/// Attempts to register the optional `transcribe` (Moonshine/Nemotron) engine
/// plug-in. It may already be registered natively (statically linked app), or
/// found as `libvani_transcribe_engine.{dylib,so}` / `.dll` next to the
/// executable or in the app support directory.
Future<bool> registerTranscribeEngine() async {
  final speech = NitroVani.instance.speech;
  if (speech.availableEngines.contains('transcribe')) return true;

  Pointer<Void>? findSymbol(DynamicLibrary lib) {
    try {
      final fn = lib
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'vani_transcribe_engine',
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

  // Statically linked plug-in (Android/iOS app or custom native build).
  try {
    final proc = DynamicLibrary.process();
    final symbol = findSymbol(proc);
    if (symbol != null) {
      register(proc, symbol);
      if (speech.availableEngines.contains('transcribe')) return true;
    }
  } catch (_) {}

  final libName = Platform.isMacOS
      ? 'libvani_transcribe_engine.dylib'
      : Platform.isWindows
      ? 'vani_transcribe_engine.dll'
      : 'libvani_transcribe_engine.so';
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
        if (speech.availableEngines.contains('transcribe')) return true;
      }
    } catch (_) {}
  }

  // Bare soname lookup (Android jniLibs, system loader paths).
  try {
    final lib = DynamicLibrary.open(libName);
    final symbol = findSymbol(lib);
    if (symbol != null) register(lib, symbol);
  } catch (_) {}
  return speech.availableEngines.contains('transcribe');
}
