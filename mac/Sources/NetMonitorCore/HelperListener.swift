import Darwin
import Foundation
import SystemConfiguration

public final class HelperListener: NSObject, NSXPCListenerDelegate {
    private let consoleUID: () -> uid_t?
    /// Which client UIDs may connect, given the console user. Production: HelperIdentity.permits (non-root console user only).
    private let uidPolicy: (uid_t, uid_t?) -> Bool
    private let mainOperations: MainInterfaceOperations
    private let rulesOperations: HelperRulesOperations
    private let wakeHandler: () -> Void
    /// nil: no code-signing check (tests only). Otherwise returns the requirement, or nil to refuse every client.
    private let clientRequirement: (() -> String?)?
    private let operationQueue = DispatchQueue(label: "com.netmonitor.helper.operations")

    public override convenience init() {
        self.init(onWake: {})
    }
    public convenience init(onWake: @escaping () -> Void) {
        self.init(consoleUID: {
            var uid: uid_t = 0, gid: gid_t = 0
            guard let name = SCDynamicStoreCopyConsoleUser(nil, &uid, &gid) as String?, name != "loginwindow" else { return nil }
            return uid
        }, mainOperations: PrivilegedMainOperations(), wakeHandler: onWake,
           clientRequirement: { HelperIdentity.loadClientRequirement() })
    }
    init(consoleUID: @escaping () -> uid_t?, mainOperations: MainInterfaceOperations = PrivilegedMainOperations(), rulesOperations: HelperRulesOperations = PrivilegedRulesOperations(), wakeHandler: @escaping () -> Void = {}, clientRequirement: (() -> String?)? = nil, uidPolicy: @escaping (uid_t, uid_t?) -> Bool = HelperIdentity.permits) {
        self.consoleUID = consoleUID; self.uidPolicy = uidPolicy; self.mainOperations = mainOperations; self.rulesOperations = rulesOperations; self.wakeHandler = wakeHandler
        self.clientRequirement = clientRequirement; super.init()
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let uid = connection.effectiveUserIdentifier
        guard uidPolicy(uid, consoleUID()) else { return false }
        // The same user's arbitrary processes must not be able to drive a root helper: require the installed app's signature.
        if let provider = clientRequirement {
            guard let requirement = provider() else { return false }
            connection.setCodeSigningRequirement(requirement)
        }
        connection.exportedInterface = NSXPCInterface(with: NetMonitorHelperProtocol.self)
        connection.exportedObject = HelperStatusService(isPermitted: { [uidPolicy, consoleUID] in uidPolicy(uid, consoleUID()) }, operations: mainOperations, rules: rulesOperations, wakeHandler: wakeHandler, queue: operationQueue)
        connection.resume()
        return true
    }
}

private final class HelperStatusService: NSObject, NetMonitorHelperProtocol {
    /// Re-checked on every call: the console user may change while a connection stays open.
    private let isPermitted: () -> Bool
    private let operations: MainInterfaceOperations
    private let rules: HelperRulesOperations
    private let wakeHandler: () -> Void
    private let queue: DispatchQueue
    init(isPermitted: @escaping () -> Bool, operations: MainInterfaceOperations, rules: HelperRulesOperations, wakeHandler: @escaping () -> Void, queue: DispatchQueue) {
        self.isPermitted = isPermitted; self.operations = operations; self.rules = rules; self.wakeHandler = wakeHandler; self.queue = queue
    }
    func status(reply: @escaping (Bool, String) -> Void) {
        guard isPermitted() else { reply(false, "Console user changed"); return }
        reply(true, "NetMonitor helper: development build")
    }
    func setMain(_ mac: String, reply: @escaping (Bool, String) -> Void) {
        perform(reply: reply) { try self.operations.pin(mac: mac) }
    }
    func clearMain(reply: @escaping (Bool, String) -> Void) {
        perform(reply: reply) { try self.operations.clear() }
    }
    func mainStatus(reply: @escaping (Bool, String) -> Void) {
        queue.async {
            guard self.isPermitted() else { reply(false, "Console user changed"); return }
            do {
                let data = try JSONEncoder().encode(self.operations.status())
                reply(true, String(decoding: data, as: UTF8.self))
            } catch { reply(false, error.localizedDescription) }
        }
    }
    func loadRules(reply: @escaping (Bool, String) -> Void) {
        performValue(reply: reply) { try self.rules.snapshot() }
    }
    func replaceRules(_ json: Data, expectedRevision: String, reply: @escaping (Bool, String) -> Void) {
        performValue(reply: reply) { try self.rules.replace(json, expectedRevision: expectedRevision) }
    }
    func syncRules(expectedRevision: String, reply: @escaping (Bool, String) -> Void) {
        performValue(reply: reply) { try self.rules.sync(expectedRevision: expectedRevision) }
    }
    func didWake(reply: @escaping (Bool, String) -> Void) {
        perform(reply: reply) { self.wakeHandler() }
    }
    private func performValue<T: Encodable>(reply: @escaping (Bool, String) -> Void, work: @escaping () throws -> T) {
        queue.async {
            guard self.isPermitted() else { reply(false, "Console user changed"); return }
            do { reply(true, String(decoding: try JSONEncoder().encode(work()), as: UTF8.self)) }
            catch { reply(false, error.localizedDescription) }
        }
    }
    private func perform(reply: @escaping (Bool, String) -> Void, work: @escaping () throws -> Void) {
        queue.async {
            guard self.isPermitted() else { reply(false, "Console user changed"); return }
            do { try work(); reply(true, "OK") }
            catch { reply(false, error.localizedDescription) }
        }
    }
}

protocol HelperRulesOperations {
    func snapshot() throws -> ProtectedRulesStore.Snapshot
    func replace(_ data: Data, expectedRevision: String) throws -> ProtectedRulesStore.Snapshot
    func sync(expectedRevision: String) throws -> RuleSyncReport
}
public struct RuleSyncReport: Codable, Equatable {
    public let ruleCount: Int
    public let plannedChanges: Int
    public let warnings: [String]
    /// Kernel route changes this sync made (absent in reports from older helpers).
    public let counts: RouteSync.Counts?
    public init(ruleCount: Int, plannedChanges: Int, warnings: [String] = [], counts: RouteSync.Counts? = nil) {
        self.ruleCount = ruleCount; self.plannedChanges = plannedChanges; self.warnings = warnings; self.counts = counts
    }
}
struct PrivilegedRulesOperations: HelperRulesOperations {
    private func directory() throws -> ProtectedDirectory {
        guard geteuid() == 0 else { throw CocoaError(.fileWriteNoPermission) }
        return try ProtectedDirectory(path: "/Library/Application Support/NetMonitor/state")
    }
    func snapshot() throws -> ProtectedRulesStore.Snapshot {
        let directory = try directory()
        return try directory.withExclusiveLock { try ProtectedRulesStore(directory: directory).snapshot() }
    }
    func replace(_ data: Data, expectedRevision: String) throws -> ProtectedRulesStore.Snapshot {
        let directory = try directory()
        return try directory.withExclusiveLock { try ProtectedRulesStore(directory: directory).replace(data, expectedRevision: expectedRevision) }
    }
    func sync(expectedRevision: String) throws -> RuleSyncReport {
        let directory = try directory()
        return try directory.withExclusiveLock {
            let snapshot = try ProtectedRulesStore(directory: directory).existingSnapshot()
            guard snapshot.revision == expectedRevision else { throw ProtectedRulesStore.StoreError.staleRevision }
            return try syncLocked(snapshot, directory: directory)
        }
    }
    func syncCurrent() throws -> RuleSyncReport {
        let directory = try directory()
        return try directory.withExclusiveLock {
            let mainStore = ProtectedMainInterfaceStateStore(directory: directory)
            var warnings: [String] = []
            do {
                try MainInterfaceCoordinator.reassertIfConfigured(adapters: AdapterDiscovery.list(), backend: MacServiceOrderBackend(), store: mainStore)
            } catch { warnings.append("Main Wi-Fi: \(error.localizedDescription)") }
            let snapshot: ProtectedRulesStore.Snapshot
            do { snapshot = try ProtectedRulesStore(directory: directory).existingSnapshot() }
            catch ProtectedRulesStore.StoreError.missingConfiguration {
                return RuleSyncReport(ruleCount: 0, plannedChanges: 0, warnings: warnings + ["No saved rule configuration; routes unchanged."])
            }
            let result = try syncLocked(snapshot, directory: directory)
            return RuleSyncReport(ruleCount: result.ruleCount, plannedChanges: result.plannedChanges, warnings: warnings + result.warnings, counts: result.counts)
        }
    }
    private func syncLocked(_ snapshot: ProtectedRulesStore.Snapshot, directory: ProtectedDirectory) throws -> RuleSyncReport {
        let adapters = AdapterDiscovery.list()
        var resolved: [String: [String]] = [:]
        for rule in snapshot.rules {
            let key = DNSLookup.normalize(rule.target).lowercased()
            if CloudFrontRanges.isTarget(key) {
                // Ranges containing this Mac's own addresses or gateways are never routed.
                var local: [String] = []
                for adapter in adapters {
                    local.append(contentsOf: adapter.ipv4Addresses)
                    if let gateway = adapter.gateway { local.append(gateway) }
                }
                resolved[key] = try CloudFrontRanges.load(directory: directory, localAddresses: local)
            } else {
                // A name that does not resolve (typo, removed site) only skips its own rule: the planner keeps that
                // rule's previous routes and reports it, while every other rule is still applied.
                resolved[key] = try? DNSLookup.resolve(key, server: rule.dns).addresses
            }
        }
        let interfaces = adapters.map { item in
            RouteInterface(name: item.bsdName, alias: item.serviceName ?? item.displayName,
                mac: item.macAddress ?? "", gateway: item.gateway ?? "", connected: item.isUp && !item.ipv4Addresses.isEmpty)
        }
        let seenStore = ProtectedSeenAddressStore(directory: directory)
        let retained = IPRetention.merge(rules: snapshot.rules, resolved: resolved, seen: seenStore.load())
        var counts = RouteSync.Counts()
        let plan = try RouteSync.run(rules: snapshot.rules, interfaces: interfaces, resolved: retained.resolved,
            ruleStore: ProtectedRuleRouteStateStore(directory: directory),
            journalStore: ProtectedRouteJournalStore(directory: directory), backend: MacRouteBackend(), counts: &counts)
        try seenStore.save(retained.seen)
        return RuleSyncReport(ruleCount: snapshot.rules.count, plannedChanges: plan.actions.count, warnings: plan.warnings, counts: counts)
    }
}

public enum HelperAutomaticSync {
    public static func perform() throws -> RuleSyncReport { try PrivilegedRulesOperations().syncCurrent() }
}

protocol MainInterfaceOperations {
    func pin(mac: String) throws
    func clear() throws
    func status() throws -> MainInterfaceState?
}
private struct PrivilegedMainOperations: MainInterfaceOperations {
    private func directory() throws -> ProtectedDirectory {
        guard geteuid() == 0 else { throw CocoaError(.fileWriteNoPermission) }
        return try ProtectedDirectory(path: "/Library/Application Support/NetMonitor/state")
    }
    func pin(mac: String) throws {
        let directory = try directory()
        try directory.withExclusiveLock {
            try MainInterfaceCoordinator.pin(mac: mac, adapters: AdapterDiscovery.list(), backend: MacServiceOrderBackend(), store: ProtectedMainInterfaceStateStore(directory: directory))
        }
    }
    func clear() throws {
        let directory = try directory()
        try directory.withExclusiveLock {
            try MainInterfaceCoordinator.clear(backend: MacServiceOrderBackend(), store: ProtectedMainInterfaceStateStore(directory: directory))
        }
    }
    func status() throws -> MainInterfaceState? {
        let directory = try directory()
        return try directory.withExclusiveLock { try ProtectedMainInterfaceStateStore(directory: directory).load() }
    }
}
