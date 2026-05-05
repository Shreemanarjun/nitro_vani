import Foundation

/// Native implementation of HybridNitroVaniProtocol on macOS.
public class NitroVaniImpl: NSObject, HybridNitroVaniProtocol {

    public func add(a: Double, b: Double) -> Double {
        return a + b
    }

    public func getGreeting(name: String) async throws -> String {
        return "Hello, \(name) from macOS!"
    }
}
