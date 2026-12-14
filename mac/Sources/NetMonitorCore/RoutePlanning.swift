import Darwin
import Foundation

public enum JSONValue: Codable, Equatable {
    case string(String), number(Double), bool(Bool), array([JSONValue]), object([String: JSONValue]), null
    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let v = try? value.decode(Bool.self) { self = .bool(v) }
        else if let v = try? value.decode(Double.self) { self = .number(v) }
        else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try value.decode([String: JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .string(let v): try value.encode(v)
        case .number(let v): try value.encode(v)
        case .bool(let v): try value.encode(v)
        case .array(let v): try value.encode(v)
        case .object(let v): try value.encode(v)
        case .null: try value.encodeNil()
        }
    }
}

public struct RouteRule: Codable, Equatable {
    public var fields: [String: JSONValue]
    public init(fields: [String: JSONValue]) { self.fields = fields }
    public init(from decoder: Decoder) throws { fields = try [String: JSONValue](from: decoder) }
    public func encode(to encoder: Encoder) throws { try fields.encode(to: encoder) }
    public var target: String { if case .string(let value) = fields["Target"] { return value }; return "" }
    public var aliases: [String] { strings("InterfaceAlias") }
    public var macs: [String] { strings("InterfaceMacs") }
    public var dns: String? { if case .string(let value) = fields["Dns"], !value.isEmpty { return value }; return nil }
    public var allRecords: Bool { if case .bool(let value) = fields["AllRecords"] { return value }; return true }
    private func strings(_ key: String) -> [String] {
        switch fields[key] {
        case .string(let value): return [value]
        case .array(let values): return values.compactMap { if case .string(let value) = $0 { return value }; return nil }
        default: return []
        }
    }
}

public struct RouteInterface: Equatable {
    public let name: String, alias: String, mac: String, gateway: String
    public let connected: Bool
    public init(name: String, alias: String, mac: String, gateway: String, connected: Bool) {
        self.name = name; self.alias = alias; self.mac = mac; self.gateway = gateway; self.connected = connected
    }
}
public struct ManagedRoute: Codable, Equatable {
    public let interface: String, gateway: String
    public init(interface: String, gateway: String) { self.interface = interface; self.gateway = gateway }
}
public enum RouteAction: Equatable {
    case set(ip: String, route: ManagedRoute)
    case delete(ip: String, route: ManagedRoute)
}
public struct RoutePlan {
    public let actions: [RouteAction]
    public let desiredByTarget: [String: [String: ManagedRoute]]
    public let warnings: [String]
}

public enum RoutePlanner {
    /// The caller supplies successful DNS results; absent targets retain their previous routes.
    public static func plan(rules: [RouteRule], interfaces: [RouteInterface], resolved: [String: [String]],
                            previous: [String: [String: ManagedRoute]]) -> RoutePlan {
        let keys = rules.map { DNSLookup.normalize($0.target).lowercased() }
        guard !keys.contains(where: \.isEmpty), Set(keys).count == keys.count else {
            return RoutePlan(actions: [], desiredByTarget: previous, warnings: ["Invalid or duplicate target; no changes planned"])
        }
        var desired: [String: [String: ManagedRoute]] = [:]
        var warnings: [String] = []
        for rule in rules {
            let key = DNSLookup.normalize(rule.target).lowercased()
            guard let addresses = resolved[key], !addresses.isEmpty else {
                desired[key] = previous[key] ?? [:]; warnings.append("Resolution failed: \(rule.target)"); continue
            }
            let candidates = 0..<max(rule.aliases.count, rule.macs.count)
            var selected: RouteInterface?
            for index in candidates {
                let mac = index < rule.macs.count ? rule.macs[index] : ""
                let alias = index < rule.aliases.count ? rule.aliases[index] : ""
                let matches = interfaces.filter { item in
                    guard item.connected, !item.gateway.isEmpty else { return false }
                    if !mac.isEmpty { return item.mac.caseInsensitiveCompare(mac) == .orderedSame }
                    return !alias.isEmpty && (item.alias.caseInsensitiveCompare(alias) == .orderedSame || item.name.caseInsensitiveCompare(alias) == .orderedSame)
                }
                if matches.count == 1 { selected = matches[0]; break }
            }
            guard let interface = selected else {
                desired[key] = previous[key] ?? [:]; warnings.append("No connected interface: \(rule.target)"); continue
            }
            let chosen = rule.allRecords ? addresses : Array(addresses.prefix(1))
            var mapped: [String: ManagedRoute] = [:]
            var invalidAddress = false
            for address in chosen {
                var parsed = in_addr()
                guard inet_pton(AF_INET, address, &parsed) == 1, address != "0.0.0.0" else {
                    warnings.append("Invalid host address: \(address)"); invalidAddress = true; continue
                }
                mapped[address] = ManagedRoute(interface: interface.name, gateway: interface.gateway)
            }
            if mapped.isEmpty || invalidAddress { desired[key] = previous[key] ?? [:]; warnings.append("Resolution incomplete: \(rule.target)") }
            else { desired[key] = mapped }
        }
        // Multiple owners may share one host route only if they agree on the next hop.
        var old: [String: Set<ManagedRouteKey>] = [:], next: [String: Set<ManagedRouteKey>] = [:]
        for routes in previous.values { for (ip, route) in routes { old[ip, default: []].insert(ManagedRouteKey(route)) } }
        for routes in desired.values { for (ip, route) in routes { next[ip, default: []].insert(ManagedRouteKey(route)) } }
        var actions: [RouteAction] = []
        var unsafeState = false
        for ip in Set(old.keys).union(next.keys).sorted() {
            var address = in_addr()
            guard inet_pton(AF_INET, ip, &address) == 1, ip != "0.0.0.0" else {
                warnings.append("Invalid managed host address: \(ip)"); unsafeState = true; continue
            }
            let before = old[ip] ?? [], after = next[ip] ?? []
            if before.count > 1 || after.count > 1 { warnings.append("Conflicting routes: \(ip)"); unsafeState = true; continue }
            if let value = after.first {
                if before.first != value { actions.append(.set(ip: ip, route: value.route)) }
            } else if let value = before.first { actions.append(.delete(ip: ip, route: value.route)) }
        }
        // A conflicted plan must not advance ownership state or perform a partial sync.
        return unsafeState ? RoutePlan(actions: [], desiredByTarget: previous, warnings: warnings)
                           : RoutePlan(actions: actions, desiredByTarget: desired, warnings: warnings)
    }
    private struct ManagedRouteKey: Hashable {
        let interface: String, gateway: String
        init(_ route: ManagedRoute) { interface = route.interface; gateway = route.gateway }
        var route: ManagedRoute { ManagedRoute(interface: interface, gateway: gateway) }
    }
}
