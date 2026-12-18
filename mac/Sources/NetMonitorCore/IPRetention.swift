import Darwin
import Foundation

/// Services behind a CDN (Slack, for example) answer with different addresses every few minutes.
/// Domain rules that track all records therefore keep recently seen addresses routed for a while.
public enum IPRetention {
    /// Per target: address -> when DNS last returned it.
    public typealias Seen = [String: [String: Date]]

    public static let keepInterval: TimeInterval = 12 * 3600
    public static let maxPerRule = 64

    /// Returns the addresses to route (current DNS answers first, then recently seen ones) and the updated history.
    /// A retained address is skipped when a rule with a different interface list claims it,
    /// because two rules disagreeing on one host route blocks the whole sync.
    public static func merge(rules: [RouteRule], resolved: [String: [String]], seen: Seen, now: Date = Date(),
                             keep: TimeInterval = keepInterval, limit: Int = maxPerRule)
        -> (resolved: [String: [String]], seen: Seen) {
        var claimed: [String: String] = [:]
        for rule in rules {
            let addresses = resolved[key(rule)] ?? []
            for ip in rule.allRecords ? addresses : Array(addresses.prefix(1)) { claimed[ip] = signature(rule) }
        }
        var merged = resolved
        var history: Seen = [:]
        for rule in rules {
            let target = key(rule)
            // The CloudFront range list is already complete; retention is for single addresses that rotate.
            guard rule.allRecords, !isIPv4(target), !CloudFrontRanges.isTarget(target) else { continue }
            guard let current = resolved[target], !current.isEmpty else {
                if let previous = seen[target] { history[target] = previous }
                continue
            }
            var entry: [String: Date] = [:]
            for ip in current { entry[ip] = now }
            var addresses = current
            let older = (seen[target] ?? [:])
                .filter { entry[$0.key] == nil && now.timeIntervalSince($0.value) <= keep }
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            for (ip, date) in older {
                if addresses.count >= limit { break }
                if let owner = claimed[ip], owner != signature(rule) { continue }
                claimed[ip] = signature(rule)
                addresses.append(ip)
                entry[ip] = date
            }
            merged[target] = addresses
            history[target] = entry
        }
        return (merged, history)
    }

    private static func key(_ rule: RouteRule) -> String {
        DNSLookup.normalize(rule.target).lowercased()
    }
    private static func signature(_ rule: RouteRule) -> String {
        (rule.aliases + ["|"] + rule.macs).joined(separator: ",").lowercased()
    }
    private static func isIPv4(_ value: String) -> Bool {
        var address = in_addr()
        return inet_pton(AF_INET, value, &address) == 1
    }
}
