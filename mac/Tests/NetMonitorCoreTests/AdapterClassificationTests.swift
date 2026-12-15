import XCTest
@testable import NetMonitorCore

final class AdapterClassificationTests: XCTestCase {
    func testAmbiguousGatewaysAreNotSelected() {
        XCTAssertEqual(AdapterClassification.unambiguousGateway(["192.0.2.1", "192.0.2.1"]), "192.0.2.1")
        XCTAssertNil(AdapterClassification.unambiguousGateway(["192.0.2.1", "198.51.100.1"]))
        XCTAssertNil(AdapterClassification.unambiguousGateway([]))
    }
    func testVirtualInterfaceClassification() {
        XCTAssertTrue(AdapterClassification.isVirtual(name: "utun3", type: nil, displayName: "utun3"))
        XCTAssertTrue(AdapterClassification.isVirtual(name: "bridge0", type: "Ethernet", displayName: "Thunderbolt Bridge"))
        XCTAssertFalse(AdapterClassification.isVirtual(name: "en7", type: "Ethernet", displayName: "USB LAN"))
    }

    func testInterfaceKinds() {
        XCTAssertEqual(AdapterClassification.kind(type: "IEEE80211", displayName: "Wi-Fi"), .wifi)
        XCTAssertEqual(AdapterClassification.kind(type: "Ethernet", displayName: "USB LAN"), .ethernet)
        XCTAssertEqual(AdapterClassification.kind(type: nil, displayName: "utun0"), .other)
    }
}
