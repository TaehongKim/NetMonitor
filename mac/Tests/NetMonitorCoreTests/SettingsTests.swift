import XCTest
@testable import NetMonitorCore

final class SettingsTests: XCTestCase {
    func testWindowsLegacyAndMacMatching() throws {
        let json = #"{"FreeAdapters":["Old Wi-Fi",{"Name":"Ethernet","Mac":"AA:BB","Description":"USB"}],"PaidThresholdKBps":12}"#
        let settings = try JSONDecoder().decode(MonitorSettings.self, from: Data(json.utf8))
        XCTAssertTrue(settings.configured)
        XCTAssertEqual(settings.paidThresholdKBps, 12)
        XCTAssertTrue(settings.freeAdapters[0].matches(name: "Old Wi-Fi", mac: nil, description: ""))
        XCTAssertTrue(settings.freeAdapters[1].matches(name: "renamed", mac: "aa:bb", description: ""))
        XCTAssertFalse(settings.freeAdapters[1].matches(name: "Ethernet", mac: "cc:dd", description: "USB"))
    }
    func testSaveAndReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        XCTAssertFalse(try store.load().configured)
        var settings = MonitorSettings(); settings.configured = true
        settings.freeAdapters = [FreeAdapter(name: "Wi-Fi", mac: "aa:bb")]
        try store.save(settings)
        XCTAssertEqual(try store.load(), settings)
    }
}
