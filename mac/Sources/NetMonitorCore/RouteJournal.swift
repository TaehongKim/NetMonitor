import Darwin
import Foundation

public struct RouteJournal: Codable, Equatable {
    public struct Pending: Codable, Equatable {
        public struct Observation: Codable, Equatable {
            public let route: ManagedRoute?
        }
        public enum Operation: String, Codable { case set, delete }
        public let operation: Operation
        public let ip: String
        public let desired: ManagedRoute
        public let priorOwned: ManagedRoute?
        public let before: Observation?
    }
    public var owned: [String: ManagedRoute] = [:]
    public var pending: Pending?
    public init() {}
}

public protocol RouteJournalStore {
    func load() throws -> RouteJournal
    func save(_ journal: RouteJournal) throws
}

public struct FileRouteJournalStore: RouteJournalStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> RouteJournal {
        guard FileManager.default.fileExists(atPath: url.path) else { return RouteJournal() }
        return try JSONDecoder().decode(RouteJournal.self, from: Data(contentsOf: url))
    }
    public func save(_ journal: RouteJournal) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(journal).write(to: url, options: .atomic)
    }
}

/// Callers must serialize access and protect the journal directory from untrusted writers.
/// A pending entry is intentionally never automatically adopted after an interruption:
/// the route may have been changed by another actor while the process was stopped.
public enum JournaledRouteExecutor {
    public enum JournalError: LocalizedError {
        case recoveryRequired, invalidHost, actionFailed(String)
        public var errorDescription: String? {
            switch self {
            case .recoveryRequired: return "A previous route change requires reconciliation"
            case .invalidHost: return "A valid IPv4 host address is required"
            case .actionFailed(let message): return message
            }
        }
    }
    /// Returns true when the kernel route was actually added, changed or removed (false when it already matched).
    @discardableResult
    public static func execute(_ action: RouteAction, store: RouteJournalStore, backend: RouteBackend) throws -> Bool {
        var journal = try store.load()
        guard journal.pending == nil else { throw JournalError.recoveryRequired }
        let ip: String, route: ManagedRoute, operation: RouteJournal.Pending.Operation
        switch action {
        case .set(let address, let value): ip = address; route = value; operation = .set
        case .delete(let address, let value): ip = address; route = value; operation = .delete
        }
        guard RouteDestination.isValid(ip) else { throw JournalError.invalidHost }
        let before = try backend.exactHostRoute(ip)
        journal.pending = RouteJournal.Pending(operation: operation, ip: ip, desired: route,
                                               priorOwned: journal.owned[ip], before: .init(route: before))
        try store.save(journal)
        let result = RouteExecutor.execute([action], owned: journal.owned, backend: backend)[0]
        guard result.succeeded else {
            // A failed action that left the route exactly as it was changed nothing: drop the pending entry so
            // later syncs are not blocked forever. Any other outcome keeps it for reconciliation.
            if let current = try? Optional(backend.exactHostRoute(ip)), current == before {
                journal.pending = nil
                try? store.save(journal)
            }
            throw JournalError.actionFailed(result.message ?? "Route operation failed")
        }
        switch operation {
        case .set: journal.owned[ip] = route
        case .delete: journal.owned.removeValue(forKey: ip)
        }
        journal.pending = nil
        try store.save(journal)
        switch operation {
        case .set: return before != route
        case .delete: return before != nil
        }
    }

    public enum RecoveryAssessment: Equatable {
        case nothingPending
        case unchanged
        case changed(current: ManagedRoute?)
        case unknownOriginalState
    }
    public static func assessRecovery(store: RouteJournalStore, backend: RouteBackend) throws -> RecoveryAssessment {
        let journal = try store.load()
        guard let pending = journal.pending else { return .nothingPending }
        guard let before = pending.before else { return .unknownOriginalState }
        guard RouteDestination.isValid(pending.ip) else { throw JournalError.invalidHost }
        let current = try backend.exactHostRoute(pending.ip)
        return current == before.route ? .unchanged : .changed(current: current)
    }
    /// Settles a pending entry when the kernel state leaves no doubt about the outcome. Returns false (and changes
    /// nothing) when it is still ambiguous, i.e. a route exists that is neither the recorded one nor ours.
    /// - route as recorded before the operation: nothing happened, drop the entry
    /// - no host route at all (e.g. an interface reset flushed it): nothing to conflict with, drop the entry;
    ///   a pending delete is then complete, so ownership is released
    /// - the route a pending set wanted: the set completed, record it as owned
    public static func reconcileStalePending(store: RouteJournalStore, backend: RouteBackend) throws -> Bool {
        var journal = try store.load()
        guard let pending = journal.pending else { return true }
        guard RouteDestination.isValid(pending.ip) else { throw JournalError.invalidHost }
        let current = try backend.exactHostRoute(pending.ip)
        if let before = pending.before, current == before.route {
            // unchanged
        } else if current == nil {
            if pending.operation == .delete { journal.owned.removeValue(forKey: pending.ip) }
        } else if pending.operation == .set, current == pending.desired {
            journal.owned[pending.ip] = pending.desired
        } else {
            return false
        }
        journal.pending = nil
        try store.save(journal)
        return true
    }
    /// Safe only when the observed route is unchanged; ownership remains untouched.
    public static func discardUnchangedPending(store: RouteJournalStore, backend: RouteBackend) throws {
        guard try assessRecovery(store: store, backend: backend) == .unchanged else { throw JournalError.recoveryRequired }
        var journal = try store.load()
        // The caller must hold its serialization lock across the assessment and save.
        guard journal.pending != nil else { throw JournalError.recoveryRequired }
        journal.pending = nil
        try store.save(journal)
    }
}
