import AVFoundation
import Combine
import Foundation

/// Native implementation of HybridVaniPermissionProtocol (iOS + macOS).
/// Keep ios/Classes and macos/Classes copies of this file identical.
///
/// Status is read via AVCaptureDevice (exposes `.restricted`); the prompt is
/// AVCaptureDevice.requestAccess, which shows the mic dialog on both OSes.
/// Apple never re-prompts after a denial, so `.denied` maps to
/// `.deniedForever` — the user must go to Settings.
public class VaniPermissionImpl: NSObject, HybridVaniPermissionProtocol {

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
}
