import Foundation

public protocol RuleRouteStateStore {
    func load() throws -> [String: [String: ManagedRoute]]
    func save(_ state: [String: [String: ManagedRoute]]) throws
}

public struct FileRuleRouteStateStore: RuleRouteStateStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> [String: [String: ManagedRoute]] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try JSONDecoder().decode([String: [String: ManagedRoute]].self, from: Data(contentsOf: url))
    }
    public func save(_ state: [String: [String: ManagedRoute]]) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}

public enum RouteSync {
    public enum SyncError: LocalizedError {
        case planWarnings([String]), conflictingDesired, recoveryRequired, inconsistentState
        public var errorDescription: String? {
            switch self {
            case .planWarnings(let warnings): return warnings.joined(separator: "; ")
            case .conflictingDesired: return "Conflicting desired routes"
            case .recoveryRequired: return "A prior operation requires recovery"
            case .inconsistentState: return "Rule state and ownership journal differ; reconciliation is required"
            }
        }
    }
    /// The caller must hold one lock for the entire sync and protect both state stores.
    /// DNS results are supplied by the caller; incomplete resolution blocks the sync.
    public static func run(rules: [RouteRule], interfaces: [RouteInterface], resolved: [String: [String]],
                           ruleStore: RuleRouteStateStore, journalStore: RouteJournalStore,
                           backend: RouteBackend) throws -> RoutePlan {
        let old = try ruleStore.load(), journal = try journalStore.load()
        guard journal.pending == nil else { throw SyncError.recoveryRequired }
        let oldIPs = Set(old.values.flatMap { $0.keys })
        // The journal is written route by route and the rule state only at the end of a sync, so an interrupted
        // sync leaves the journal ahead of the rule state. Extra journal-owned routes are ours: the delete loop
        // below removes them unless a rule wants them. The reverse (rule state claims a route the journal does
        // not own) and a missing rule state are not explainable that way and still require reconciliation.
        let journalIPs = Set(journal.owned.keys)
        guard oldIPs.isSubset(of: journalIPs), oldIPs == journalIPs || !oldIPs.isEmpty else { throw SyncError.inconsistentState }
        for routes in old.values {
            for (ip, route) in routes where journal.owned[ip] != route { throw SyncError.inconsistentState }
        }
        let plan = RoutePlanner.plan(rules: rules, interfaces: interfaces, resolved: resolved, previous: old)
        guard plan.warnings.isEmpty else { throw SyncError.planWarnings(plan.warnings) }
        var desired: [String: ManagedRoute] = [:]
        for routes in plan.desiredByTarget.values {
            for (ip, route) in routes {
                if let existing = desired[ip], existing != route { throw SyncError.conflictingDesired }
                desired[ip] = route
            }
        }
        // Always verify desired routes, including routes that disappeared after reboot.
        // Delete only journal-owned routes after all additions have succeeded.
        for ip in desired.keys.sorted() {
            guard let route = desired[ip] else { continue }
            try JournaledRouteExecutor.execute(.set(ip: ip, route: route), store: journalStore, backend: backend)
        }
        for ip in journal.owned.keys.sorted() where desired[ip] == nil {
            guard let route = journal.owned[ip] else { continue }
            try JournaledRouteExecutor.execute(.delete(ip: ip, route: route), store: journalStore, backend: backend)
        }
        try ruleStore.save(plan.desiredByTarget)
        return plan
    }
}
