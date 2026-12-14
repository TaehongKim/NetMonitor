import XCTest
@testable import NetMonitorCore

final class TrafficStatusTests: XCTestCase {
    func testConfiguredThresholdAndPriority() {
        let rates = ["Ethernet": [0.0, 3072, 3072]]
        XCTAssertEqual(TrafficEvaluator.evaluate(configured: false, thresholdKBps: 1, routingIssue: false, rates: rates), .unconfigured)
        XCTAssertEqual(TrafficEvaluator.evaluate(configured: true, thresholdKBps: 2, routingIssue: true, rates: rates), .paid(adapter: "Ethernet", bytesPerSecond: 2048))
        XCTAssertEqual(TrafficEvaluator.evaluate(configured: true, thresholdKBps: 3, routingIssue: true, rates: rates), .routingIssue)
        XCTAssertEqual(TrafficEvaluator.evaluate(configured: true, thresholdKBps: 0, routingIssue: false, rates: ["en0": [0, 0, 0]]), .normal)
        XCTAssertEqual(TrafficEvaluator.evaluate(configured: true, thresholdKBps: 1, routingIssue: false, rates: ["en0": [99999, 99999]]), .normal)
    }
}
