import Flutter
import UIKit
import XCTest
import integration_test

// Wires Flutter integration_test framework into the iOS XCTest runner.
// `flutter test integration_test/ -d <device>` drives this via the
// IntegrationTestIosTest plugin.
class RunnerTests: XCTestCase {
  func testRunner() throws {
    IntegrationTestIosTest.setUp()
    let app = XCUIApplication()
    app.launch()
  }
}
