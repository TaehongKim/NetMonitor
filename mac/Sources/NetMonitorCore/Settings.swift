import Foundation

public struct FreeAdapter: Codable, Equatable, Identifiable {
    public var name: String
    public var mac: String
    public var description: String
    public var kind: String
    public var id: String { !mac.isEmpty ? "mac:" + mac.lowercased() : "name:" + name.lowercased() }
    enum CodingKeys: String, CodingKey { case name = "Name", mac = "Mac", description = "Description", kind = "Kind" }

    public init(name: String, mac: String = "", description: String = "", kind: String = "") {
        self.name = name; self.mac = mac; self.description = description; self.kind = kind
    }
    public init(from decoder: Decoder) throws {
        if let single = try? decoder.singleValueContainer(), let legacy = try? single.decode(String.self) {
            self.init(name: legacy, description: legacy); return
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try values.decodeIfPresent(String.self, forKey: .name) ?? "",
                  mac: try values.decodeIfPresent(String.self, forKey: .mac) ?? "",
                  description: try values.decodeIfPresent(String.self, forKey: .description) ?? "",
                  kind: try values.decodeIfPresent(String.self, forKey: .kind) ?? "")
    }
    public func matches(name: String, mac: String?, description: String) -> Bool {
        if !self.mac.isEmpty, let mac = mac, !mac.isEmpty {
            return self.mac.caseInsensitiveCompare(mac) == .orderedSame
        }
        if !self.name.isEmpty && self.name.caseInsensitiveCompare(name) == .orderedSame { return true }
        return !self.description.isEmpty && description.range(of: self.description, options: .caseInsensitive) != nil
    }
    public func matches(_ adapter: AdapterInfo) -> Bool {
        matches(name: adapter.serviceName ?? adapter.displayName, mac: adapter.macAddress, description: adapter.displayName)
    }
}

public struct MonitorSettings: Codable, Equatable {
    public var freeAdapters: [FreeAdapter] = []
    public var paidThresholdKBps: Double = 5
    public var configured: Bool = false
    public var knownMacs: [String]? = nil
    enum CodingKeys: String, CodingKey { case freeAdapters = "FreeAdapters", paidThresholdKBps = "PaidThresholdKBps", configured = "Configured", knownMacs = "KnownMacs" }
    public init() {}
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        freeAdapters = try values.decodeIfPresent([FreeAdapter].self, forKey: .freeAdapters) ?? []
        paidThresholdKBps = try values.decodeIfPresent(Double.self, forKey: .paidThresholdKBps) ?? 5
        configured = try values.decodeIfPresent(Bool.self, forKey: .configured) ?? true
        knownMacs = try values.decodeIfPresent([String].self, forKey: .knownMacs)
    }
    public func isFree(_ adapter: AdapterInfo) -> Bool { freeAdapters.contains { $0.matches(adapter) } }
}

public struct SettingsStore {
    public enum Error: LocalizedError {
        case invalidThreshold
        public var errorDescription: String? { "Threshold must be a finite, non-negative number." }
    }
    public let url: URL
    public init(url: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("NetMonitor", isDirectory: true).appendingPathComponent("settings.json")) { self.url = url }
    public func load() throws -> MonitorSettings {
        guard FileManager.default.fileExists(atPath: url.path) else { return MonitorSettings() }
        return try JSONDecoder().decode(MonitorSettings.self, from: Data(contentsOf: url))
    }
    public func save(_ settings: MonitorSettings) throws {
        guard settings.paidThresholdKBps.isFinite, settings.paidThresholdKBps >= 0 else { throw Error.invalidThreshold }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: url, options: .atomic)
    }
}
