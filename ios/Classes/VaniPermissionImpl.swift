import AVFoundation
import Combine
import Foundation
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Native implementation of HybridVaniPermissionProtocol (iOS + macOS).
/// Single source: macos/Classes and both SPM Sources dirs symlink here.
///
/// Status is read via AVCaptureDevice (exposes `.restricted`); the prompt is
/// AVCaptureDevice.requestAccess, which shows the mic dialog on both OSes.
/// Apple never re-prompts after a denial, so `.denied` maps to
/// `.deniedForever` — the user must go to Settings.
@objc(VaniPermissionImpl)
public class VaniPermissionImpl: NSObject, HybridVaniPermissionProtocol, VaniPermissionImplementationProvider {

    /// The bridge finds this provider on first use, including under DartNative
    /// where no Flutter plugin registrar runs.
    public static func registerVaniPermissionImplementation() {
        VaniPermissionRegistry.register(VaniPermissionImpl())
    }

    private let _permissionSubject: CurrentValueSubject<MicPermissionStatus, Never>

    public override init() {
        _permissionSubject = CurrentValueSubject(
            Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
        )
        super.init()
    }

    private static func map(_ status: AVAuthorizationStatus) -> MicPermissionStatus {
        switch status {
        case .authorized: return .granted
        case .denied: return .deniedForever
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }

    public var currentPermissionStatus: MicPermissionStatus {
        Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
    }

    public var permissionStream: AnyPublisher<MicPermissionStatus, Never> {
        _permissionSubject.eraseToAnyPublisher()
    }

    public func checkPermission() async throws -> MicPermissionStatus {
        currentPermissionStatus
    }

    public func requestPermission() async throws -> MicPermissionStatus {
        let current = currentPermissionStatus
        guard current == .notDetermined else { return current }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        let status: MicPermissionStatus = granted ? .granted : .deniedForever
        _permissionSubject.send(status)
        return status
    }

    public func openSettings() async throws {
        #if os(iOS)
        await MainActor.run {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
        }
        #elseif os(macOS)
        await MainActor.run {
            let pane = "x-apple.systempreferences:com.apple.preference.security"
                + "?Privacy_Microphone"
            if let url = URL(string: pane) {
                NSWorkspace.shared.open(url)
            }
        }
        #endif
    }
}
