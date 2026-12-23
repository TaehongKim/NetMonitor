import XCTest
@testable import NetMonitorCore

private final class MemoryJournal: RouteJournalStore {
    var journal = RouteJournal()
    var saves = 0
    var failOnSave: Int?
    func load() throws -> RouteJournal { journal }
    func save(_ value: RouteJournal) throws {
        saves += 1
        if saves == failOnSave { throw CocoaError(.fileWriteUnknown) }
        journal = value
    }
}
private final class JournalBackend: RouteBackend {
    var routes: [String: ManagedRoute] = [:]
    var writes = 0
    func exactHostRoute(_ ip: String) throws -> ManagedRoute? { routes[ip] }
    func setHostRoute(_ ip: String, route: ManagedRoute) throws { writes += 1; routes[ip] = route }
    func deleteHostRoute(_ ip: String, route: ManagedRoute) throws { writes += 1; routes.removeValue(forKey: ip) }
}

final class RouteJournalTests: XCTestCase {
    func testJournalBeforeWriteAndAfterVerification() throws {
        let store = MemoryJournal(), backend = JournalBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        try JournaledRouteExecutor.execute(.set(ip: "203.0.113.1", route: route), store: store, backend: backend)
        XCTAssertEqual(store.saves, 2)
        XCTAssertNil(store.journal.pending)
        XCTAssertEqual(store.journal.owned["203.0.113.1"], route)
        try JournaledRouteExecutor.execute(.delete(ip: "203.0.113.1", route: route), store: store, backend: backend)
        XCTAssertTrue(store.journal.owned.isEmpty)
    }
    func testSaveFailuresAndInterruptedOperationStopFurtherWrites() throws {
        let store = MemoryJournal(), backend = JournalBackend()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        store.failOnSave = 1
        XCTAssertThrowsError(try JournaledRouteExecutor.execute(.set(ip: "203.0.113.1", route: route), store: store, backend: backend))
        XCTAssertEqual(backend.writes, 0)
        store.failOnSave = 3
        XCTAssertThrowsError(try JournaledRouteExecutor.execute(.set(ip: "203.0.113.1", route: route), store: store, backend: backend))
        XCTAssertEqual(backend.writes, 1)
        XCTAssertNotNil(store.journal.pending)
        XCTAssertEqual(try JournaledRouteExecutor.assessRecovery(store: store, backend: backend), .changed(current: route))
        XCTAssertThrowsError(try JournaledRouteExecutor.discardUnchangedPending(store: store, backend: backend))
        XCTAssertThrowsError(try JournaledRouteExecutor.execute(.set(ip: "203.0.113.2", route: route), store: store, backend: backend))
        XCTAssertEqual(backend.writes, 1)
    }
    func testUnchangedPendingCanBeClearedWithoutClaimingRoute() throws {
        let store = MemoryJournal(), backend = JournalBackend()
        let external = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        let desired = ManagedRoute(interface: "en1", gateway: "198.51.100.1")
        backend.routes["203.0.113.1"] = external
        XCTAssertThrowsError(try JournaledRouteExecutor.execute(.set(ip: "203.0.113.1", route: desired), store: store, backend: backend))
        // the failed set left the route exactly as it was, so the pending entry is dropped right away
        XCTAssertEqual(try JournaledRouteExecutor.assessRecovery(store: store, backend: backend), .nothingPending)
        XCTAssertNil(store.journal.pending)
        XCTAssertTrue(store.journal.owned.isEmpty)
        XCTAssertEqual(backend.routes["203.0.113.1"], external)
    }
    func testFileStoreRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileRouteJournalStore(url: dir.appendingPathComponent("state.json"))
        var state = RouteJournal(); state.owned["203.0.113.1"] = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        try store.save(state)
        XCTAssertEqual(try store.load(), state)
    }
}
