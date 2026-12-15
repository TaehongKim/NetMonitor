import Foundation

public enum TrafficStatus: Equatable {
    case unconfigured
    case normal
    case routingIssue
    case paid(adapter: String, bytesPerSecond: Double)
}

public enum TrafficEvaluator {
    /// Each rate is a one-second receive-plus-send rate, newest last.
    public static func evaluate(configured: Bool, thresholdKBps: Double, routingIssue: Bool,
                                rates: [String: [Double]]) -> TrafficStatus {
        guard configured else { return .unconfigured }
        let candidates = rates.compactMap { name, values -> (String, Double)? in
            let recent = values.suffix(3)
            guard recent.count == 3 else { return nil }
            return (name, recent.reduce(0, +) / Double(recent.count))
        }
        if let highest = candidates.sorted(by: { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }).first,
           highest.1 > 0, highest.1 >= thresholdKBps * 1024 {
            return .paid(adapter: highest.0, bytesPerSecond: highest.1)
        }
        return routingIssue ? .routingIssue : .normal
    }
}
