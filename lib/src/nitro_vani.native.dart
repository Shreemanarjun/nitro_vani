import 'package:nitro/nitro.dart';

part 'nitro_vani.g.dart';

@NitroModule(ios: NativeImpl.swift, android: NativeImpl.kotlin, macos: NativeImpl.swift, windows: NativeImpl.cpp, linux: NativeImpl.cpp)
abstract class NitroVani extends HybridObject {
  static final NitroVani instance = _NitroVaniImpl();

  double add(double a, double b);

  @nitroAsync
  Future<String> getGreeting(String name);
}
