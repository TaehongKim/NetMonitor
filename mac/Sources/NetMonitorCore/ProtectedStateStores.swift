import Foundation

public struct ProtectedRouteJournalStore: RouteJournalStore {
    private let directory: ProtectedDirectory
    public init(directory: ProtectedDirectory) { self.directory = directory }
    public func load() throws -> RouteJournal {
        guard let data = try directory.read("route-journal.json") else { return RouteJournal() }
        return try JSONDecoder().decode(RouteJournal.self, from: data)
    }
    public func save(_ journal: RouteJournal) throws {
        try directory.write(JSONEncoder().encode(journal), name: "route-journal.json")
    }
}
public struct ProtectedRuleRouteStateStore: RuleRouteStateStore {
    private let directory: ProtectedDirectory
    public init(directory: ProtectedDirectory) { self.directory = directory }
    public func load() throws -> [String: [String: ManagedRoute]] {
        guard let data = try directory.read("route-state.json") else { return [:] }
        return try JSONDecoder().decode([String: [String: ManagedRoute]].self, from: data)
    }
    public func save(_ state: [String: [String: ManagedRoute]]) throws {
        try directory.write(JSONEncoder().encode(state), name: "route-state.json")
    }
}
/// Recently seen DNS addresses (see IPRetention). Only a cache: a missing or unreadable file means no history.
public struct ProtectedSeenAddressStore {
    private let directory: ProtectedDirectory
    public init(directory: ProtectedDirectory) { self.directory = directory }
    public func load() -> IPRetention.Seen {
        guard let data = try? directory.read("seen-addresses.json") else { return [:] }
        return (try? JSONDecoder().decode(IPRetention.Seen.self, from: data)) ?? [:]
    }
    public func save(_ seen: IPRetention.Seen) throws {
        try directory.write(JSONEncoder().encode(seen), name: "seen-addresses.json")
    }
}
public struct ProtectedMainInterfaceStateStore: MainInterfaceStateStore {
    private let directory: ProtectedDirectory
    public init(directory: ProtectedDirectory) { self.directory = directory }
    public func load() throws -> MainInterfaceState? {
        guard let data = try directory.read("main-interface.json") else { return nil }
        return try JSONDecoder().decode(MainInterfaceState?.self, from: data)
    }
    public func save(_ state: MainInterfaceState?) throws {
        try directory.write(JSONEncoder().encode(state), name: "main-interface.json")
    }
}
