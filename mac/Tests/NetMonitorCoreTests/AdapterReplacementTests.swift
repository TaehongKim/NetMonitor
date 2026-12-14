import XCTest
@testable import NetMonitorCore

final class AdapterReplacementTests: XCTestCase {
    func testReplacementPreservesPriorityAndMainOrder() throws {
        var settings = MonitorSettings(); settings.configured = true
        let old = FreeAdapter(name: "Old", mac: "aa:01", kind: "wired")
        settings.freeAdapters = [old]
        settings.knownMacs = ["AA:01"]
        let new = WatchedAdapter(name: "New", mac: "bb:02", description: "USB LAN", kind: .wired)
        let replacement = AdapterReplacement(old: old, new: new)
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":["Old","Other"],"InterfaceMacs":["aa:01","cc:03"],"Custom":true},{"Target":"b.test","InterfaceAlias":"Old"},{"Target":"c.test","InterfaceAlias":"Old","InterfaceMacs":["dd:04"]}]"#.utf8))
        let main = MainInterfacePreference(mac: "AA:01", serviceID: "old-service", originalServiceOrder: ["one", "two"])
        let plan = try AdapterReplacementPlanner.apply(replacement, settings: settings, rules: rules, main: main, newServiceID: "new-service")
        XCTAssertEqual(plan.updatedRules, 2)
        XCTAssertEqual(plan.rules[0].aliases, ["New", "Other"])
        XCTAssertEqual(plan.rules[0].macs, ["bb:02", "cc:03"])
        XCTAssertEqual(plan.rules[2], rules[2])
        XCTAssertEqual(plan.rules[0].fields["Custom"], .bool(true))
        XCTAssertEqual(plan.main?.originalServiceOrder, ["one", "two"])
        XCTAssertEqual(plan.main?.serviceID, "new-service")
        XCTAssertEqual(plan.settings.freeAdapters[0].mac, "bb:02")
        XCTAssertThrowsError(try AdapterReplacementPlanner.apply(replacement, settings: settings, rules: rules, main: main, newServiceID: nil))
    }
}
