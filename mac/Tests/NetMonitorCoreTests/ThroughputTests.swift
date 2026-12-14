import XCTest
@testable import NetMonitorCore

final class ThroughputTests: XCTestCase {
    func testRatesResetAndRemoval() {
        var tracker = ThroughputTracker(historyLimit: 2)
        let first = InterfaceCounters(received: 100, sent: 200)
        XCTAssertTrue(tracker.update(["en0": first], at: 1).isEmpty)
        let second = InterfaceCounters(received: 300, sent: 260)
        let rate = tracker.update(["en0": second], at: 3)["en0"]
        XCTAssertEqual(rate?.receivedPerSecond, 100)
        XCTAssertEqual(rate?.sentPerSecond, 30)
        let reset = tracker.update(["en0": .init(received: 5, sent: 270)], at: 4)["en0"]
        XCTAssertEqual(reset?.receivedPerSecond, 0)
        XCTAssertEqual(reset?.sentPerSecond, 10)
        _ = tracker.update(["en0": .init(received: 9, sent: 280)], at: 5)
        XCTAssertEqual(tracker.history["en0"]?.count, 2)
        _ = tracker.update([:], at: 6)
        XCTAssertNil(tracker.history["en0"])
        XCTAssertTrue(tracker.update(["en0": first], at: 7).isEmpty)
    }
}
