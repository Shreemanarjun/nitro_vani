// Compatibility shim for Swift Package Manager builds.
//
// Generated Swift bridges reference `Dart_CObject_k*` C enum constants from
// their `Vani*Cpp` clang module. Xcode's explicit-module Swift build imports
// the C types but not those enum constants as globals, so define the two the
// generators use once for the whole `nitro_vani` Swift module.
#if canImport(VaniAudioCpp) || canImport(VaniPermissionCpp)
#if canImport(VaniAudioCpp)
import VaniAudioCpp
#else
import VaniPermissionCpp
#endif

let Dart_CObject_kNull = Dart_CObject_Type(rawValue: 0)
let Dart_CObject_kInt64 = Dart_CObject_Type(rawValue: 3)
#endif
