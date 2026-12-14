import XCTest
@testable import NetMonitorCore

final class NetMonitorCoreTests: XCTestCase {
    func testApplicationName() {
        XCTAssertEqual(NetMonitorCore.name, "NetMonitor")
    }
}
