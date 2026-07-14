import Flutter
import UIKit
import XCTest

// Intentionally minimal — the real suites are Dart-side (integration_test/
// and patrol_test/). This keeps the RunnerTests bundle compiling; the old
// IntegrationTestIosTest.setUp() API was removed from integration_test.
class RunnerTests: XCTestCase {
  func testRunnerBundleCompiles() throws {}
}
