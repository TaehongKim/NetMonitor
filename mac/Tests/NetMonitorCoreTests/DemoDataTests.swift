import XCTest
@testable import NetMonitorCore

final class DemoDataTests: XCTestCase {
    func testDemoUsesOnlyFictionalData() {
        XCTAssertEqual(DemoData.adapters.count, 2)
        XCTAssertTrue(DemoData.adapters.allSatisfy { $0.macAddress?.hasPrefix("02:00:00:00:") == true })
        XCTAssertTrue(DemoData.connections.allSatisfy { $0.remoteAddress.hasPrefix("203.0.113.") })
        XCTAssertGreaterThan(DemoData.counters(tick: 2)["demo0"]!.received, DemoData.counters(tick: 1)["demo0"]!.received)
    }
}
