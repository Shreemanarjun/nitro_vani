import Cocoa
import FlutterMacOS
import XCTest
import integration_test

// Wires Flutter integration_test framework into the macOS XCTest runner.
class RunnerTests: XCTestCase {
  func testRunner() throws {
    IntegrationTestMacosTest.setUp()
    let app = XCUIApplication()
    app.launch()
  }
}
