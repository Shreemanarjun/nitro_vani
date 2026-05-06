import Flutter
import UIKit

public class SwiftNitroVaniPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        print("[Plugin-iOS] SwiftNitroVaniPlugin.register() called")
        let impl = NitroVaniImpl()
        print("[Plugin-iOS] Created NitroVaniImpl: \(impl)")
        NitroVaniRegistry.register(impl)
        print("[Plugin-iOS] Registration complete")
    }
}
