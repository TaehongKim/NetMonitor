import XCTest
@testable import NetMonitorCore

final class RoutePlanningTests: XCTestCase {
    func testFailoverDnsFailureSharedAddressAndUnknownFields() throws {
        let json = #"[{"Target":"example.com","InterfaceAlias":["A","B"],"Metric":1,"extra":{"hello":true}},{"Target":"other.test","InterfaceAlias":"B"}]"#
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(json.utf8))
        let roundTrip = try JSONDecoder().decode([RouteRule].self, from: JSONEncoder().encode(rules))
        XCTAssertEqual(roundTrip, rules)
        let oldRoute = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        let old = ["example.com": ["203.0.113.1": oldRoute], "other.test": ["203.0.113.1": oldRoute]]
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "a", gateway: "192.0.2.1", connected: false),
                          RouteInterface(name: "en1", alias: "B", mac: "b", gateway: "198.51.100.1", connected: true)]
        let failed = RoutePlanner.plan(rules: rules, interfaces: interfaces, resolved: [:], previous: old)
        XCTAssertTrue(failed.actions.isEmpty)
        let plan = RoutePlanner.plan(rules: rules, interfaces: interfaces,
            resolved: ["example.com": ["203.0.113.2"], "other.test": ["203.0.113.1"]], previous: old)
        let newRoute = ManagedRoute(interface: "en1", gateway: "198.51.100.1")
        XCTAssertEqual(plan.actions, [.set(ip: "203.0.113.1", route: newRoute), .set(ip: "203.0.113.2", route: newRoute)])
        let removed = RoutePlanner.plan(rules: [rules[1]], interfaces: interfaces, resolved: ["other.test": ["203.0.113.1"]], previous: old)
        XCTAssertFalse(removed.actions.contains(.delete(ip: "203.0.113.1", route: oldRoute)))
    }
    func testConflictsAndInvalidPreviousCannotDeleteDefault() throws {
        let json = #"[{"Target":"a.test","InterfaceAlias":"A"},{"Target":"b.test","InterfaceAlias":"B"}]"#
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(json.utf8))
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "a", gateway: "192.0.2.1", connected: true),
                          RouteInterface(name: "en1", alias: "B", mac: "b", gateway: "198.51.100.1", connected: true)]
        let plan = RoutePlanner.plan(rules: rules, interfaces: interfaces,
            resolved: ["a.test": ["203.0.113.1"], "b.test": ["203.0.113.1"]],
            previous: ["removed": ["default": ManagedRoute(interface: "en0", gateway: "192.0.2.1")]])
        XCTAssertTrue(plan.actions.isEmpty)
        XCTAssertEqual(plan.warnings.count, 2)
        XCTAssertEqual(plan.desiredByTarget["removed"]?["default"], ManagedRoute(interface: "en0", gateway: "192.0.2.1"))
        XCTAssertNil(plan.desiredByTarget["a.test"])
    }
    func testPartialInvalidResolutionKeepsPreviousRoute() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        let previous = ["a.test": ["203.0.113.10": route]]
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "a", gateway: "192.0.2.1", connected: true)]
        let plan = RoutePlanner.plan(rules: rules, interfaces: interfaces,
            resolved: ["a.test": ["203.0.113.11", "default"]], previous: previous)
        XCTAssertTrue(plan.actions.isEmpty)
        XCTAssertEqual(plan.desiredByTarget, previous)
    }
    func testInvalidOrDuplicateRuleBlocksDeletes() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"A.test"},{"Target":"a.test"}]"#.utf8))
        let previous = ["removed.test": ["203.0.113.10": ManagedRoute(interface: "en0", gateway: "192.0.2.1")]]
        let plan = RoutePlanner.plan(rules: rules, interfaces: [], resolved: [:], previous: previous)
        XCTAssertTrue(plan.actions.isEmpty)
        XCTAssertEqual(plan.desiredByTarget, previous)
    }
}
