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
        XCTAssertNil(journal.state.pending) // the failed set left the route as it was, so nothing needs reconciling
    }
    func testPendingWhoseRouteChangedStillBlocksSync() throws {
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let ip = "203.0.113.3", route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        journal.state.pending = RouteJournal.Pending(operation: .set, ip: ip, desired: route, priorOwned: nil, before: .init(route: nil))
        backend.routes[ip] = ManagedRoute(interface: "en1", gateway: "198.51.100.1") // someone else changed it meanwhile
        XCTAssertThrowsError(try RouteSync.run(rules: [], interfaces: interfaces, resolved: [:], ruleStore: state, journalStore: journal, backend: backend))
        XCTAssertNotNil(journal.state.pending)
        backend.routes.removeValue(forKey: ip) // back to the recorded state: the stale entry is discarded
        _ = try RouteSync.run(rules: [], interfaces: interfaces, resolved: [:], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertNil(journal.state.pending)
    }
    func testPendingSettledWhenRouteVanishedOrAlreadyApplied() throws {
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let ip = "203.0.113.4", old = ManagedRoute(interface: "en1", gateway: "198.51.100.1")
        let desired = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        // recorded with an older route that an interface reset has since flushed
        journal.state.pending = RouteJournal.Pending(operation: .set, ip: ip, desired: desired, priorOwned: old, before: .init(route: old))
        journal.state.owned[ip] = old
        state.state["a.test"] = [ip: old]
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        _ = try RouteSync.run(rules: rules, interfaces: interfaces, resolved: ["a.test": [ip]], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertNil(journal.state.pending)
        XCTAssertEqual(backend.routes[ip], desired)
        // a set that completed but was never recorded is adopted
        journal.state.pending = RouteJournal.Pending(operation: .set, ip: "203.0.113.5", desired: desired, priorOwned: nil, before: .init(route: nil))
        backend.routes["203.0.113.5"] = desired
        XCTAssertTrue(try JournaledRouteExecutor.reconcileStalePending(store: journal, backend: backend))
        XCTAssertEqual(journal.state.owned["203.0.113.5"], desired)
    }
    func testDNSFailureDoesNotDeletePreviousRoutes() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        state.state = ["a.test": ["203.0.113.1": route]]
        journal.state.owned = ["203.0.113.1": route]; backend.routes = journal.state.owned
        // a failed lookup only skips this rule: its previous routes stay and the problem is reported
        let plan = try RouteSync.run(rules: rules, interfaces: [], resolved: [:], ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertFalse(plan.warnings.isEmpty)
        XCTAssertEqual(backend.routes["203.0.113.1"], route)
        XCTAssertEqual(journal.state.owned["203.0.113.1"], route)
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
    func testSyncCountsAddedRestoredChangedRemoved() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"}]"#.utf8))
        let moved = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"B"}]"#.utf8))
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true),
                          RouteInterface(name: "en1", alias: "B", mac: "bb", gateway: "198.51.100.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        func sync(_ rules: [RouteRule], _ ips: [String]) throws -> RouteSync.Counts {
            var counts = RouteSync.Counts()
            _ = try RouteSync.run(rules: rules, interfaces: interfaces, resolved: rules.isEmpty ? [:] : ["a.test": ips],
                                  ruleStore: state, journalStore: journal, backend: backend, counts: &counts)
            return counts
        }
        XCTAssertEqual(try sync(rules, ["203.0.113.1", "203.0.113.2"]), RouteSync.Counts(added: 2))
        XCTAssertEqual(try sync(rules, ["203.0.113.1", "203.0.113.2"]), RouteSync.Counts())
        backend.routes.removeValue(forKey: "203.0.113.1") // lost, e.g. after the interface reconnected
        XCTAssertEqual(try sync(rules, ["203.0.113.1", "203.0.113.2"]), RouteSync.Counts(restored: 1))
        XCTAssertEqual(try sync(moved, ["203.0.113.1", "203.0.113.2"]), RouteSync.Counts(changed: 2))
        XCTAssertEqual(try sync([], []), RouteSync.Counts(removed: 2))
    }
    func testUnresolvableNameSkipsOnlyItsOwnRule() throws {
        let rules = try JSONDecoder().decode([RouteRule].self, from: Data(#"[{"Target":"a.test","InterfaceAlias":"A"},{"Target":"typo.test","InterfaceAlias":"A"}]"#.utf8))
        let interfaces = [RouteInterface(name: "en0", alias: "A", mac: "aa", gateway: "192.0.2.1", connected: true)]
        let state = SyncRules(), journal = SyncJournal(), backend = SyncBackend()
        let plan = try RouteSync.run(rules: rules, interfaces: interfaces, resolved: ["a.test": ["203.0.113.1"]],
                                     ruleStore: state, journalStore: journal, backend: backend)
        XCTAssertNotNil(backend.routes["203.0.113.1"])
        XCTAssertTrue(plan.warnings.contains { $0.contains("typo.test") })
    }
}
