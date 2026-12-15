import XCTest
@testable import NetMonitorCore

final class ServiceOrderTests: XCTestCase {
    func testPrioritizeAndRestoreWhenServicesChange() throws {
        let services = [NetworkService(id: "a", name: "Ethernet", bsdName: "en7", enabled: true),
                        NetworkService(id: "b", name: "Wi-Fi", bsdName: "en0", enabled: true),
                        NetworkService(id: "c", name: "VPN", bsdName: nil, enabled: false)]
        XCTAssertEqual(try NetworkServiceOrder.prioritize("b", in: services), ["b", "a", "c"])
        XCTAssertThrowsError(try NetworkServiceOrder.prioritize("c", in: services))
        XCTAssertThrowsError(try NetworkServiceOrder.prioritize("missing", in: services))
        XCTAssertEqual(try NetworkServiceOrder.restore(saved: ["a", "b", "c"], current: ["b", "new", "a"]), ["a", "b", "new"])
        XCTAssertThrowsError(try NetworkServiceOrder.restore(saved: ["a", "a"], current: ["a"]))
    }
}
