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
    /// What a sync did to the kernel routes.
    public struct Counts: Codable, Equatable {
        public var added = 0, changed = 0, removed = 0, restored = 0
        public init(added: Int = 0, changed: Int = 0, removed: Int = 0, restored: Int = 0) {
            self.added = added; self.changed = changed; self.removed = removed; self.restored = restored
        }
    }
    public static func run(rules: [RouteRule], interfaces: [RouteInterface], resolved: [String: [String]],
                           ruleStore: RuleRouteStateStore, journalStore: RouteJournalStore,
                           backend: RouteBackend) throws -> RoutePlan {
        var counts = Counts()
        return try run(rules: rules, interfaces: interfaces, resolved: resolved, ruleStore: ruleStore,
                       journalStore: journalStore, backend: backend, counts: &counts)
    }
    /// The caller must hold one lock for the entire sync and protect both state stores.
    /// DNS results are supplied by the caller; incomplete resolution blocks the sync.
    public static func run(rules: [RouteRule], interfaces: [RouteInterface], resolved: [String: [String]],
                           ruleStore: RuleRouteStateStore, journalStore: RouteJournalStore,
                           backend: RouteBackend, counts: inout Counts) throws -> RoutePlan {
        // Settle a pending entry left by an interrupted or failed operation when the kernel state makes the outcome
        // clear; a route that is neither the recorded one nor ours still needs reconciliation.
        guard try JournaledRouteExecutor.reconcileStalePending(store: journalStore, backend: backend) else {
            throw SyncError.recoveryRequired
        }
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
        // Per-rule problems (a name that does not resolve, no connected adapter) keep that rule's previous routes and
        // are only reported; anything else (conflicts, invalid state) still blocks the whole sync.
        let perRule = ["Resolution failed: ", "Resolution incomplete: ", "No connected interface: "]
        let blocking = plan.warnings.filter { warning in !perRule.contains { warning.hasPrefix($0) } }
        guard blocking.isEmpty else { throw SyncError.planWarnings(blocking) }
        var desired: [String: ManagedRoute] = [:]
        for routes in plan.desiredByTarget.values {
            for (ip, route) in routes {
                if let existing = desired[ip], existing != route { throw SyncError.conflictingDesired }
                desired[ip] = route
            }
        }
        // Always verify desired routes, including routes that disappeared after reboot.
        // Delete only journal-owned routes after all additions have succeeded.
        // planned = the rules ask for something different from last time; any other change re-adds a lost route
        let planned = Set(plan.actions.compactMap { action -> String? in
            if case .set(let ip, _) = action { return ip } else { return nil }
        })
        for ip in desired.keys.sorted() {
            guard let route = desired[ip] else { continue }
            let hadRoute = journal.owned[ip] != nil
            guard try JournaledRouteExecutor.execute(.set(ip: ip, route: route), store: journalStore, backend: backend) else { continue }
            if !planned.contains(ip) { counts.restored += 1 } else if hadRoute { counts.changed += 1 } else { counts.added += 1 }
        }
        for ip in journal.owned.keys.sorted() where desired[ip] == nil {
            guard let route = journal.owned[ip] else { continue }
            if try JournaledRouteExecutor.execute(.delete(ip: ip, route: route), store: journalStore, backend: backend) { counts.removed += 1 }
        }
        try ruleStore.save(plan.desiredByTarget)
        return plan
    }
}
