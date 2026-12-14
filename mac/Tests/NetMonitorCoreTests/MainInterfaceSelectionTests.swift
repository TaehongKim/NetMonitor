import XCTest
@testable import NetMonitorCore

final class MainInterfaceSelectionTests: XCTestCase {
    private func adapter(_ name: String, mac: String, kind: AdapterInfo.Kind = .wifi) -> AdapterInfo {
        AdapterInfo(bsdName: name, serviceName: name, displayName: name, macAddress: mac, ipv4Addresses: [], gateway: nil,
                    isUp: false, kind: kind, isUSB: false, isVirtual: false)
    }
    func testSelectByHardwareMACAndRejectAmbiguity() throws {
        let wifi = adapter("en0", mac: "84:2f:57:08:f5:f5")
        let services = [NetworkService(id: "lan", name: "LAN", bsdName: "en7", enabled: true),
                        NetworkService(id: "wifi", name: "Wi-Fi", bsdName: "en0", enabled: true)]
        let result = try MainInterfaceSelector.select(mac: "84-2F-57-08-F5-F5", adapters: [wifi], services: services)
        XCTAssertEqual(result.desiredOrder, ["wifi", "lan"])
        XCTAssertThrowsError(try MainInterfaceSelector.select(mac: "84:2f:57:08:f5:f5", adapters: [wifi, wifi], services: services))
        XCTAssertThrowsError(try MainInterfaceSelector.select(mac: "84:2f:57:08:f5:f5", adapters: [wifi], services: services + [services[1]]))
        XCTAssertThrowsError(try MainInterfaceSelector.select(mac: "01:00:00:00:00:01", adapters: [wifi], services: services))
        XCTAssertEqual(try MainInterfaceSelector.select(mac: "84:2f:57:08:f5:f5", adapters: [adapter("en0", mac: "84:2f:57:08:f5:f5", kind: .ethernet)], services: services).desiredOrder, ["wifi", "lan"])
    }
}
