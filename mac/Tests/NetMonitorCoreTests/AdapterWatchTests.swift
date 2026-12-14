import XCTest
@testable import NetMonitorCore

final class AdapterWatchTests: XCTestCase {
    private func adapter(_ name: String, _ mac: String, _ kind: WatchedAdapter.Kind = .wired, virtual: Bool = false) -> WatchedAdapter {
        WatchedAdapter(name: name, mac: mac, description: name, kind: kind, isVirtual: virtual)
    }
    func testSeedAndSingleReplacement() {
        var settings = MonitorSettings(); settings.configured = true
        settings.freeAdapters = [FreeAdapter(name: "Old", mac: "AA:01", kind: "wired")]
        let seed = AdapterWatch.check(settings: settings, adapters: [adapter("Old", "aa:01")])
        XCTAssertTrue(seed.replacements.isEmpty)
        settings.knownMacs = seed.knownMacs
        let result = AdapterWatch.check(settings: settings, adapters: [adapter("New", "bb:02")])
        XCTAssertEqual(result.replacements.first?.new.mac, "bb:02")
        XCTAssertEqual(result.knownMacs, ["AA:01", "BB:02"])
    }
    func testAmbiguousOrPreviouslySeenIsNotReassigned() {
        var settings = MonitorSettings(); settings.configured = true; settings.knownMacs = ["AA:01", "CC:03"]
        settings.freeAdapters = [FreeAdapter(name: "Old", mac: "AA:01", kind: "wired")]
        XCTAssertTrue(AdapterWatch.check(settings: settings, adapters: [adapter("Known", "cc:03")]).replacements.isEmpty)
        XCTAssertTrue(AdapterWatch.check(settings: settings, adapters: [adapter("A", "bb:02"), adapter("B", "dd:04")]).replacements.isEmpty)
        XCTAssertTrue(AdapterWatch.check(settings: settings, adapters: [adapter("VPN", "bb:02", virtual: true)]).replacements.isEmpty)
        XCTAssertTrue(AdapterWatch.check(settings: settings, adapters: [adapter("Wi-Fi", "bb:02", .wireless)]).replacements.isEmpty)
        settings.freeAdapters.append(FreeAdapter(name: "Other missing", mac: "AA:02", kind: "wired"))
        XCTAssertTrue(AdapterWatch.check(settings: settings, adapters: [adapter("A", "bb:02")]).replacements.isEmpty)
    }
}
