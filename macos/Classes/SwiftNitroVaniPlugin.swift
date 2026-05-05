import FlutterMacOS
import AppKit

public class SwiftNitroVaniPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        NitroVaniRegistry.register(NitroVaniImpl())
    }
}
