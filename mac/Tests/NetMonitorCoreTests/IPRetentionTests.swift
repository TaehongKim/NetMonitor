import XCTest
@testable import NetMonitorCore

final class IPRetentionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func rule(_ target: String, _ alias: String = "USB", all: Bool = true) -> RouteRule {
        RouteRule(fields: ["Target": .string(target), "InterfaceAlias": .string(alias), "AllRecords": .bool(all)])
    }

    func testKeepsRecentlySeenAddresses() {
        let first = IPRetention.merge(rules: [rule("a.test")], resolved: ["a.test": ["1.1.1.1"]], seen: [:], now: now)
        let second = IPRetention.merge(rules: [rule("a.test")], resolved: ["a.test": ["2.2.2.2"]], seen: first.seen,
                                       now: now.addingTimeInterval(60))
        XCTAssertEqual(second.resolved["a.test"], ["2.2.2.2", "1.1.1.1"])
    }

    func testDropsExpiredAddresses() {
        let seen: IPRetention.Seen = ["a.test": ["1.1.1.1": now.addingTimeInterval(-13 * 3600)]]
        let result = IPRetention.merge(rules: [rule("a.test")], resolved: ["a.test": ["2.2.2.2"]], seen: seen, now: now)
        XCTAssertEqual(result.resolved["a.test"], ["2.2.2.2"])
        XCTAssertEqual(result.seen["a.test"]?.keys.sorted(), ["2.2.2.2"])
    }

    func testCapsNewestFirst() {
        let seen: IPRetention.Seen = ["a.test": ["1.1.1.1": now.addingTimeInterval(-120), "2.2.2.2": now.addingTimeInterval(-60)]]
        let result = IPRetention.merge(rules: [rule("a.test")], resolved: ["a.test": ["3.3.3.3"]], seen: seen, now: now, limit: 2)
        XCTAssertEqual(result.resolved["a.test"], ["3.3.3.3", "2.2.2.2"])
    }

    func testSkipsAddressClaimedByRuleOnAnotherInterface() {
        let seen: IPRetention.Seen = ["a.test": ["9.9.9.9": now]]
        let result = IPRetention.merge(rules: [rule("a.test"), rule("b.test", "Wi-Fi")],
                                       resolved: ["a.test": ["1.1.1.1"], "b.test": ["9.9.9.9"]], seen: seen, now: now)
        XCTAssertEqual(result.resolved["a.test"], ["1.1.1.1"])
    }

    func testIgnoresFirstRecordOnlyAndAddressRules() {
        let seen: IPRetention.Seen = ["a.test": ["1.1.1.1": now], "8.8.8.8": ["4.4.4.4": now]]
        let result = IPRetention.merge(rules: [rule("a.test", all: false), rule("8.8.8.8")],
                                       resolved: ["a.test": ["2.2.2.2"], "8.8.8.8": ["8.8.8.8"]], seen: seen, now: now)
        XCTAssertEqual(result.resolved["a.test"], ["2.2.2.2"])
        XCTAssertEqual(result.resolved["8.8.8.8"], ["8.8.8.8"])
        XCTAssertTrue(result.seen.isEmpty)
    }

    func testKeepsHistoryWhenLookupIsMissing() {
        let seen: IPRetention.Seen = ["a.test": ["1.1.1.1": now]]
        let result = IPRetention.merge(rules: [rule("a.test")], resolved: [:], seen: seen, now: now)
        XCTAssertNil(result.resolved["a.test"])
        XCTAssertEqual(result.seen, seen)
    }
}
