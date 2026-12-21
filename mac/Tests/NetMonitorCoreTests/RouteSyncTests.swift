import XCTest
@testable import NetMonitorCore

private final class SyncRules: RuleRouteStateStore {
    var state: [String: [String: ManagedRoute]] = [:]
    func load() throws -> [String: [String: ManagedRoute]] { state }
    func save(_ state: [String: [String: ManagedRoute]]) throws { self.state = state }
}
private final class SyncJournal: RouteJournalStore {
    var state = RouteJournal()
    func load() throws -> RouteJournal { state }
    func save(_ state: RouteJournal) throws { self.state = state }
}
private final class SyncBackend: RouteBackend {
    var routes: [String: ManagedRoute] = [:]
    var failIP: String?
    func exactHostRoute(_ ip: String) throws -> ManagedRoute? { routes[ip] }
    func setHostRoute(_ ip: String, route: ManagedRoute) throws {
        if failIP == ip { throw CocoaError(.fileWriteUnknown) }
        routes[ip] = route
    }
    func deleteHostRoute(_ ip: String, route: ManagedRoute) throws { routes.removeValue(forKey: ip) }
}

final class RouteSyncTests: XCTestCase {
    func testSyncReappliesAfterRebootAndRemovesOwnedRoute() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let ip = "203.0.113.1", route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        _ = try RouteSync.run(rules: rules, interfaces: interfaces, resolved: ["a.test": [ip]], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertEqual(state.state["a.test"]?[ip], route)
        backend.routes.removeAll() // reboot clears kernel routes, not the journal
        _ = try RouteSync.run(rules: rules, interfaces: interfaces, resolved: ["a.test": [ip]], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertEqual(backend.routes[ip], route)
        _ = try RouteSync.run(rules: [], interfaces: interfaces, resolved: [:], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertNil(backend.routes[ip]); XCTAssertTrue(journal.state.owned.isEmpty)
    }
    func testFailureKeepsPreviousRuleStateAndBlocksFurtherSync() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        backend.failIP = "203.0.113.2"
        XCTAssertThrowsError(try RouteSync.run(rules: rules, interfaces: interfaces, resolved: ["a.test": ["203.0.113.1", "203.0.113.2"]], ruleStore: state, journalStore: journal, backend: backend))
        XCTAssertTrue(state.state.isEmpty)
        XCTAssertNotNil(journal.state.owned["203.0.113.1"])
        XCTAssertNotNil(journal.state.pending)
        XCTAssertThrowsError(try RouteSync.run(rules: [], interfaces: interfaces, resolved: [:], ruleStore: state, journalStore: journal, backend: backend))
    }
    func testDNSFailureDoesNotDeletePreviousRoutes() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        state.state = ["a.test": ["203.0.113.1": route]]
        journal.state.owned = ["203.0.113.1": route]; backend.routes = journal.state.owned
        XCTAssertThrowsError(try RouteSync.run(rules: rules, interfaces: [], resolved: [:], ruleStore: state, journalStore: journal, backend: backend))
        XCTAssertEqual(backend.routes, journal.state.owned)
    }
    func testMissingRuleStateDoesNotDeleteOwnedRoutes() throws {
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        journal.state.owned = ["203.0.113.1": route]; backend.routes = journal.state.owned
        XCTAssertThrowsError(try RouteSync.run(rules: [], interfaces: [], resolved: [:], ruleStore: state, journalStore: journal, backend: backend))
        XCTAssertEqual(backend.routes, journal.state.owned)
    }
    func testJournalAheadOfRuleStateHealsAndRemovesStaleOwnedRoute() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        state.state = ["a.test": ["203.0.113.1": route]]
        journal.state.owned = ["203.0.113.1": route, "203.0.113.9": route] // interrupted sync left an extra route
        backend.routes = journal.state.owned
        _ = try RouteSync.run(rules: rules, interfaces: interfaces, resolved: ["a.test": ["203.0.113.1"]], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertNil(backend.routes["203.0.113.9"]); XCTAssertEqual(Set(journal.state.owned.keys), ["203.0.113.1"])
    }
    func testRuleStateClaimingUnownedRouteStillRequiresReconciliation() throws {
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        state.state = ["a.test": ["203.0.113.1": route]]
        XCTAssertThrowsError(try RouteSync.run(rules: [], interfaces: [], resolved: [:], ruleStore: state, journalStore: journal, backend: backend))
    }
}
