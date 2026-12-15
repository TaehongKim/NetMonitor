import XCTest
@testable import NetMonitorCore

final class IPv4PolicyTests: XCTestCase {
    func testRejectsUnsafeRouteTargets() {
        for bad in ["0.0.0.0", "0.1.2.3", "127.0.0.1", "169.254.10.10", "224.0.0.1", "239.255.255.250", "240.0.0.1", "255.255.255.255", "a.b", "", "1.2.3.4/32"] {
            XCTAssertFalse(IPv4Policy.isAllowedRouteTarget(bad), bad)
        }
    }
    func testAllowsOrdinaryUnicastTargets() {
        for good in ["8.8.8.8", "10.50.0.2", "172.16.8.1", "192.0.2.1", "223.255.255.255"] {
            XCTAssertTrue(IPv4Policy.isAllowedRouteTarget(good), good)
        }
    }
    func testClientRequirementFileMustBeRootOwned() {
        let path = NSTemporaryDirectory() + "req-\(UUID().uuidString)"
        try? "anchor apple".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        // Owned by the current (non-root) user in a test run, so it must be refused.
        if geteuid() != 0 { XCTAssertNil(HelperIdentity.loadClientRequirement(path: path)) }
        XCTAssertNil(HelperIdentity.loadClientRequirement(path: "/nonexistent/requirement"))
    }
}
