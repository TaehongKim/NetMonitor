import XCTest
import SystemConfiguration
@testable import NetMonitorCore

final class NetworkChangesTests: XCTestCase {
    func testDynamicStoreNotification() throws {
        let key = "State:/NetMonitorTests/" + UUID().uuidString
        let notified = expectation(description: "dynamic store notification")
        let observer = try NetworkChanges(keys: [key], patterns: []) { keys in
            if keys.contains(key) { notified.fulfill() }
        }
        defer { observer.stop() }
        guard let store = SCDynamicStoreCreate(nil, "NetMonitor test" as CFString, nil, nil) else { return XCTFail("Could not open dynamic store") }
        guard SCDynamicStoreNotifyValue(store, key as CFString) else { throw XCTSkip("Dynamic store notification is unavailable in this test environment") }
        wait(for: [notified], timeout: 3)
    }
}
