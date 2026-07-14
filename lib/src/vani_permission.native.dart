import 'package:nitro/nitro.dart';

part 'vani_permission.g.dart';

/// Microphone permission handling.
///
/// Android: RECORD_AUDIO runtime permission (Activity-based request flow).
/// iOS/macOS: AVCaptureDevice authorization for `.audio` (prompt via OS dialog).
/// Windows/Linux: no user-facing permission model at this layer — always
/// reports [MicPermissionStatus.granted]; an OS-level privacy block surfaces
/// as an error when opening the capture device instead.
@NitroModule(
  ios: NativeImpl.swift,
  android: NativeImpl.kotlin,
  macos: NativeImpl.swift,
  windows: NativeImpl.cpp,
  linux: NativeImpl.cpp,
)
abstract class VaniPermission extends HybridObject {
  static final VaniPermission instance = _VaniPermissionImpl();

  /// Current status without prompting the user.
  @nitroNativeAsync
  Future<MicPermissionStatus> checkPermission();

  /// Shows the OS permission prompt when the status is
  /// [MicPermissionStatus.notDetermined]; resolves with the final status.
  @nitroNativeAsync
  Future<MicPermissionStatus> requestPermission();

  /// Synchronous snapshot of the last known status (never prompts).
  MicPermissionStatus get currentPermissionStatus;

  /// Emits whenever the permission status changes mid-session
  /// (prompt results, Settings toggles).
  @NitroStream(backpressure: Backpressure.block)
  Stream<MicPermissionStatus> get permissionStream;

  /// Opens the OS settings page where the user can change the microphone
  /// permission — the only recovery path from [MicPermissionStatus.deniedForever].
  /// Android: app details; iOS: app settings; macOS/Windows: the system
  /// microphone privacy pane; Linux: no-op.
  @nitroNativeAsync
  Future<void> openSettings();
}

@HybridEnum()
enum MicPermissionStatus {
  granted,
  denied,
  deniedForever, // Android "Don't ask again" / Apple denied (no re-prompt)
  restricted, // Apple parental controls / MDM
  notDetermined,
}
