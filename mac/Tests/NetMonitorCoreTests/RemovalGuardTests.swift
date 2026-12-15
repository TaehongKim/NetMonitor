import XCTest
@testable import NetMonitorCore

private struct RemovalMain: MainInterfaceStateStore {
    var state: MainInterfaceState?
    func load() throws -> MainInterfaceState? { state }
    func save(_ state: MainInterfaceState?) throws {}
}
private struct RemovalJournal: RouteJournalStore {
    var value: RouteJournal
    func load() throws -> RouteJournal { value }
    func save(_ value: RouteJournal) throws {}
}
private struct RemovalRules: RuleRouteStateStore {
    var value: [String: [String: ManagedRoute]]
    func load() throws -> [String: [String: ManagedRoute]] { value }
    func save(_ value: [String: [String: ManagedRoute]]) throws {}
}
final class RemovalGuardTests: XCTestCase {
    func testRemovalBlockedUntilManagedStateCleared() throws {
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        let pinned = MainInterfaceState(preference: .init(mac: "aa:bb", serviceID: "wifi", originalServiceOrder: ["wifi"]), phase: .active)
        var journal = RouteJournal()
        XCTAssertThrowsError(try RemovalGuard.check(main: RemovalMain(state: pinned), journal: RemovalJournal(value: journal), rules: RemovalRules(value: [:])))
        journal.owned["203.0.113.1"] = route
        XCTAssertThrowsError(try RemovalGuard.check(main: RemovalMain(state: nil), journal: RemovalJournal(value: journal), rules: RemovalRules(value: [:])))
        journal.owned = [:]
        XCTAssertThrowsError(try RemovalGuard.check(main: RemovalMain(state: nil), journal: RemovalJournal(value: journal), rules: RemovalRules(value: ["a": ["203.0.113.1": route]])))
        XCTAssertNoThrow(try RemovalGuard.check(main: RemovalMain(state: nil), journal: RemovalJournal(value: journal), rules: RemovalRules(value: ["a": [:]])))
    }
}
