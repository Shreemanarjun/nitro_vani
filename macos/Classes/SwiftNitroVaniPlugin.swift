import FlutterMacOS
import AppKit

public class SwiftNitroVaniPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        print("[Plugin] SwiftNitroVaniPlugin.register() called")
        let impl = NitroVaniImpl()
        print("[Plugin] Created NitroVaniImpl: \(impl)")
        NitroVaniRegistry.register(impl)
        print("[Plugin] Registration complete")
    }
}
