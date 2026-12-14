import Foundation
import SystemConfiguration

/// Not wired to the app or helper. Requires privileged access and caller-side serialization.
public struct MacServiceOrderBackend: ServiceOrderBackend {
    public enum BackendError: LocalizedError {
        case staleOrder, invalidOrder, system(String)
        public var errorDescription: String? {
            switch self {
            case .staleOrder: return "Network service order changed during the operation"
            case .invalidOrder: return "The requested order must contain every service exactly once"
            case .system(let message): return message
            }
        }
    }
    public init() {}
    public func read() throws -> [NetworkService] { try NetworkServiceOrder.read() }
    static func validate(expected: [String], desired: [String]) throws {
        guard !expected.isEmpty, Set(expected).count == expected.count,
              Set(desired).count == desired.count, Set(expected) == Set(desired) else { throw BackendError.invalidOrder }
    }
    public func replace(expected: [String], with desired: [String]) throws {
        try Self.validate(expected: expected, desired: desired)
        guard let prefs = SCPreferencesCreate(nil, "NetMonitor" as CFString, nil) else { throw Self.lastError() }
        guard SCPreferencesLock(prefs, false) else { throw Self.lastError() }
        defer { SCPreferencesUnlock(prefs) }
        SCPreferencesSynchronize(prefs)
        guard let set = SCNetworkSetCopyCurrent(prefs), let current = SCNetworkSetGetServiceOrder(set) as? [String] else { throw Self.lastError() }
        guard current == expected else { throw BackendError.staleOrder }
        guard SCNetworkSetSetServiceOrder(set, desired as CFArray) else { throw Self.lastError() }
        guard SCPreferencesCommitChanges(prefs) else { throw Self.lastError() }
        guard SCPreferencesApplyChanges(prefs) else { throw Self.lastError() }
    }
    private static func lastError() -> BackendError {
        let code = SCError()
        return .system(String(cString: SCErrorString(code)))
    }
}

public struct FileMainInterfaceStateStore: MainInterfaceStateStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func load() throws -> MainInterfaceState? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(MainInterfaceState?.self, from: Data(contentsOf: url))
    }
    public func save(_ state: MainInterfaceState?) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
