import Darwin
import CryptoKit
import Foundation

public enum RuleConfiguration {
    public enum ValidationError: LocalizedError {
        case tooLarge, invalidRule(Int, String), duplicateTarget(String)
        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "Rule configuration is too large"
            case .invalidRule(let index, let detail): return "Rule \(index + 1): \(detail)"
            case .duplicateTarget(let value): return "Duplicate destination: \(value)"
            }
        }
    }
    public static func decodeAndValidate(_ data: Data) throws -> [RouteRule] {
        guard data.count <= 1_048_576 else { throw ValidationError.tooLarge }
        var rules = try JSONDecoder().decode([RouteRule].self, from: data)
        guard rules.count <= 1024 else { throw ValidationError.tooLarge }
        var targets = Set<String>()
        for index in rules.indices {
            func invalid(_ detail: String) -> ValidationError { .invalidRule(index, detail) }
            var rule = rules[index]
            guard case .string(let original) = rule.fields["Target"] else { throw invalid("Missing destination") }
            let target = DNSLookup.normalize(original)
            guard !target.isEmpty, target != "0.0.0.0" else { throw invalid("Invalid destination") }
            var address = in_addr()
            if inet_pton(AF_INET, target, &address) == 1 {
                guard IPv4Policy.isAllowedRouteTarget(target) else { throw invalid("Destination address is not routable") }
            } else if (try? DNSLookup.queryPacket(name: target, id: 0)) == nil {
                throw invalid("Invalid destination")
            }
            guard targets.insert(target.lowercased()).inserted else { throw ValidationError.duplicateTarget(target) }
            rule.fields["Target"] = .string(target)
            switch rule.fields["InterfaceAlias"] {
            case .string(let name): guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw invalid("Empty adapter") }
            case .array(let values):
                guard !values.isEmpty, values.count <= 32, values.allSatisfy({ value in
                    if case .string(let name) = value { return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    return false
                }) else { throw invalid("Invalid adapter list") }
            default: throw invalid("Missing adapter list")
            }
            if let raw = rule.fields["InterfaceMacs"], raw != .null {
                let values: [JSONValue]
                switch raw { case .string: values = [raw]; case .array(let array): values = array; default: throw invalid("Invalid MAC list") }
                guard values.count <= rule.aliases.count, values.allSatisfy({ value in
                    guard case .string(let mac) = value else { return false }
                    if mac.isEmpty { return true }
                    let parts = mac.split(separator: ":", omittingEmptySubsequences: false)
                    return parts.count == 6 && parts.allSatisfy { $0.count == 2 && UInt8($0, radix: 16) != nil }
                }) else { throw invalid("Invalid MAC list") }
            }
            if let raw = rule.fields["Dns"], raw != .null {
                guard case .string(let dns) = raw else { throw invalid("Invalid DNS server") }
                let normalized = DNSLookup.normalize(dns)
                if !normalized.isEmpty {
                    var parsed = in_addr()
                    guard inet_pton(AF_INET, normalized, &parsed) == 1 else { throw invalid("Invalid DNS server") }
                    rule.fields["Dns"] = .string(normalized)
                }
            }
            if let raw = rule.fields["AllRecords"], raw != .null {
                guard case .bool = raw else { throw invalid("Invalid AllRecords value") }
            }
            if let raw = rule.fields["Metric"], raw != .null {
                guard case .number(let number) = raw, number >= 0, number <= Double(UInt32.max), number.rounded() == number else { throw invalid("Invalid metric") }
            }
            rules[index] = rule
        }
        return rules
    }
}

public struct ProtectedRulesStore {
    public struct Snapshot: Codable, Equatable {
        public let rules: [RouteRule]
        public let revision: String
    }
    public enum StoreError: LocalizedError {
        case staleRevision, missingConfiguration
        public var errorDescription: String? {
            switch self {
            case .staleRevision: return "Rules changed since they were loaded; reload before saving."
            case .missingConfiguration: return "No saved rule configuration exists."
            }
        }
    }
    private let directory: ProtectedDirectory
    public init(directory: ProtectedDirectory) { self.directory = directory }
    public func load() throws -> [RouteRule] {
        guard let data = try directory.read("rules.json") else { return [] }
        return try RuleConfiguration.decodeAndValidate(data)
    }
    public func replace(_ data: Data) throws {
        let rules = try RuleConfiguration.decodeAndValidate(data)
        try directory.write(Self.encoded(rules), name: "rules.json")
    }
    public func snapshot() throws -> Snapshot {
        let rules = try load()
        let digest = SHA256.hash(data: try Self.encoded(rules)).map { String(format: "%02x", $0) }.joined()
        return Snapshot(rules: rules, revision: digest)
    }
    public func existingSnapshot() throws -> Snapshot {
        guard let data = try directory.read("rules.json") else { throw StoreError.missingConfiguration }
        let rules = try RuleConfiguration.decodeAndValidate(data)
        let digest = SHA256.hash(data: try Self.encoded(rules)).map { String(format: "%02x", $0) }.joined()
        return Snapshot(rules: rules, revision: digest)
    }
    /// The caller holds the protected operations lock across comparison and write.
    public func replace(_ data: Data, expectedRevision: String) throws -> Snapshot {
        let rules = try RuleConfiguration.decodeAndValidate(data)
        guard try snapshot().revision == expectedRevision else { throw StoreError.staleRevision }
        try directory.write(Self.encoded(rules), name: "rules.json")
        return try snapshot()
    }
    private static func encoded(_ rules: [RouteRule]) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(rules)
    }
}
