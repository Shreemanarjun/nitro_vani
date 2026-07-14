import Flutter
import UIKit

public class SwiftNitroVaniPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        VaniPermissionRegistry.register(VaniPermissionImpl())
        VaniAudioRegistry.register(VaniAudioImpl())
        // VaniProcessor is pure C++ and auto-registers when the binary loads.
    }
}
