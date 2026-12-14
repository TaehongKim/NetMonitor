import XCTest
@testable import NetMonitorCore

final class RuleEditingTests: XCTestCase {
    func testAddChangeRemoveAndPreserveUnknownFields() throws {
        let original = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"old","extra":{"keep":true}}]"#.utf8))
        let both = try RuleEditing.add(to: original, target: " １９２。０。２。１ ", adapters: [.init(alias: "Wi-Fi", mac: "aa:bb")])
        XCTAssertEqual(both[1].target, "192.0.2.1")
        XCTAssertThrowsError(try RuleEditing.add(to: both, target: "A.TEST", adapters: [.init(alias: "Wi-Fi")]))
        let changed = try RuleEditing.setAdapters(in: both, targets: ["a.test", "192.0.2.1"], adapters: [.init(alias: "LAN"), .init(alias: "USB", mac: "bb:cc")])
        XCTAssertEqual(changed[0].aliases, ["LAN", "USB"])
        XCTAssertEqual(changed[0].macs, ["", "bb:cc"])
        XCTAssertEqual(changed[0].fields["extra"], original[0].fields["extra"])
        let moved = try RuleEditing.moveAll(in: changed, to: .init(alias: "Wi-Fi"))
        XCTAssertNil(moved[0].fields["InterfaceMacs"])
        XCTAssertEqual(try RuleEditing.remove(from: moved, targets: ["A.TEST"]).count, 1)
        XCTAssertThrowsError(try RuleEditing.remove(from: moved, targets: ["a.test", "missing"]))
    }
    func testInvalidInputsAreRejected() {
        XCTAssertThrowsError(try RuleEditing.add(to: [], target: "a..b", adapters: [.init(alias: "en0")]))
        XCTAssertThrowsError(try RuleEditing.add(to: [], target: "0.0.0.0", adapters: [.init(alias: "en0")]))
        for bad in ["127.0.0.1", "169.254.1.1", "224.0.0.251", "255.255.255.255"] {
            XCTAssertThrowsError(try RuleEditing.add(to: [], target: bad, adapters: [.init(alias: "en0")]), bad)
        }
        XCTAssertThrowsError(try RuleEditing.add(to: [], target: "a.test", adapters: []))
        XCTAssertThrowsError(try RuleEditing.add(to: [], target: "a.test", adapters: [.init(alias: "en0")], dns: "not-an-ip"))
    }
}
