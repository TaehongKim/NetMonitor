import Darwin
import Foundation

public struct RuleAdapter: Equatable {
    public let alias: String
    public let mac: String?
    public init(alias: String, mac: String? = nil) { self.alias = alias; self.mac = mac }
}

public enum RuleEditing {
    public enum Error: LocalizedError, Equatable {
        case invalidTarget, duplicateTarget, invalidAdapters, invalidDNS, invalidMetric, missingTarget
        public var errorDescription: String? {
            switch self {
            case .invalidTarget: return "Invalid destination"
            case .duplicateTarget: return "Destination already exists"
            case .invalidAdapters: return "At least one unique adapter is required"
            case .invalidDNS: return "DNS server must be an IPv4 address"
            case .invalidMetric: return "Metric must be positive"
            case .missingTarget: return "One or more destinations were not found"
            }
        }
    }
    private static func key(_ target: String) -> String { DNSLookup.normalize(target).lowercased() }
    private static func adapterFields(_ adapters: [RuleAdapter]) throws -> (JSONValue, JSONValue?) {
        let names = adapters.map { $0.alias.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard !names.isEmpty, !names.contains(where: \.isEmpty), Set(names.map { $0.lowercased() }).count == names.count else { throw Error.invalidAdapters }
        let macs = adapters.map { ($0.mac ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let aliases: JSONValue = names.count == 1 ? .string(names[0]) : .array(names.map(JSONValue.string))
        let macValue: JSONValue? = macs.allSatisfy(\.isEmpty) ? nil : .array(macs.map(JSONValue.string))
        return (aliases, macValue)
    }
    public static func add(to rules: [RouteRule], target: String, adapters: [RuleAdapter], metric: Int = 1,
                           dns: String? = nil, allRecords: Bool = true) throws -> [RouteRule] {
        let normalized = DNSLookup.normalize(target)
        guard !normalized.isEmpty, normalized != "0.0.0.0" else { throw Error.invalidTarget }
        var ip = in_addr()
        if inet_pton(AF_INET, normalized, &ip) == 1 {
            guard IPv4Policy.isAllowedRouteTarget(normalized) else { throw Error.invalidTarget }
        } else {
            guard (try? DNSLookup.queryPacket(name: normalized, id: 0)) != nil else { throw Error.invalidTarget }
        }
        guard !rules.contains(where: { key($0.target) == key(normalized) }) else { throw Error.duplicateTarget }
        guard metric > 0 else { throw Error.invalidMetric }
        if let dns = dns, !dns.isEmpty {
            var parsed = in_addr()
            guard inet_pton(AF_INET, DNSLookup.normalize(dns), &parsed) == 1 else { throw Error.invalidDNS }
        }
        let (aliases, macs) = try adapterFields(adapters)
        var fields: [String: JSONValue] = ["Target": .string(normalized), "InterfaceAlias": aliases,
                                           "Metric": .number(Double(metric)), "AllRecords": .bool(allRecords)]
        if let macs = macs { fields["InterfaceMacs"] = macs }
        if let dns = dns, !dns.isEmpty { fields["Dns"] = .string(DNSLookup.normalize(dns)) }
        return rules + [RouteRule(fields: fields)]
    }
    /// Replaces the rule at `index` with one built from the given values, keeping its position and metric.
    /// The same checks as `add` apply; the edited rule may keep its own destination.
    public static func replace(in rules: [RouteRule], at index: Int, target: String, adapters: [RuleAdapter],
                               dns: String? = nil, allRecords: Bool = true) throws -> [RouteRule] {
        guard rules.indices.contains(index) else { throw Error.invalidTarget }
        var others = rules
        let old = others.remove(at: index)
        var metric = 1
        if case .number(let value) = old.fields["Metric"], value >= 1, value.rounded() == value { metric = Int(value) }
        guard let edited = try add(to: others, target: target, adapters: adapters, metric: metric, dns: dns, allRecords: allRecords).last else {
            throw Error.invalidTarget
        }
        others.insert(edited, at: index)
        return others
    }
    public static func remove(from rules: [RouteRule], targets: [String]) throws -> [RouteRule] {
        let wanted = Set(targets.map(key))
        guard !wanted.isEmpty, wanted.isSubset(of: Set(rules.map { key($0.target) })) else { throw Error.missingTarget }
        return rules.filter { !wanted.contains(key($0.target)) }
    }
    public static func setAdapters(in rules: [RouteRule], targets: [String], adapters: [RuleAdapter]) throws -> [RouteRule] {
        let wanted = Set(targets.map(key))
        guard !wanted.isEmpty, wanted.isSubset(of: Set(rules.map { key($0.target) })) else { throw Error.missingTarget }
        let (aliases, macs) = try adapterFields(adapters)
        return rules.map { rule in
            guard wanted.contains(key(rule.target)) else { return rule }
            var copy = rule
            copy.fields["InterfaceAlias"] = aliases
            copy.fields["InterfaceMacs"] = macs
            return copy
        }
    }
    public static func moveAll(in rules: [RouteRule], to adapter: RuleAdapter) throws -> [RouteRule] {
        guard !rules.isEmpty else { return [] }
        return try setAdapters(in: rules, targets: rules.map(\.target), adapters: [adapter])
    }
}
