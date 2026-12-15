import Darwin
import Foundation

/// Reads only exact IPv4 /32 routes. An inherited default or subnet route must return nil.
public protocol RouteBackend {
    func exactHostRoute(_ ip: String) throws -> ManagedRoute?
    func setHostRoute(_ ip: String, route: ManagedRoute) throws
    func deleteHostRoute(_ ip: String, route: ManagedRoute) throws
}

public struct RouteExecutionResult {
    public let action: RouteAction
    public let succeeded: Bool
    public let message: String?
}

public enum RouteExecutor {
    /// `owned` must come from trusted persistent state; this operation does not persist state.
    /// A caller must journal and reconcile ownership before using a real backend.
    public static func execute(_ actions: [RouteAction], owned: [String: ManagedRoute], backend: RouteBackend) -> [RouteExecutionResult] {
        actions.map { action in
            do {
                let ip: String
                switch action { case .set(let value, _), .delete(let value, _): ip = value }
                guard IPv4Policy.isAllowedRouteTarget(ip) else { throw ExecutionError.invalidHost }
                let current = try backend.exactHostRoute(ip)
                switch action {
                case .set(_, let desired):
                    if let current = current, current != owned[ip] { throw ExecutionError.unownedRoute }
                    if current == desired { break }
                    try backend.setHostRoute(ip, route: desired)
                    guard try backend.exactHostRoute(ip) == desired else { throw ExecutionError.verificationFailed }
                case .delete(_, let expected):
                    guard owned[ip] == expected else { throw ExecutionError.unownedRoute }
                    if current == nil { break }
                    guard current == expected else { throw ExecutionError.unownedRoute }
                    try backend.deleteHostRoute(ip, route: expected)
                    guard try backend.exactHostRoute(ip) == nil else { throw ExecutionError.verificationFailed }
                }
                return RouteExecutionResult(action: action, succeeded: true, message: nil)
            } catch {
                return RouteExecutionResult(action: action, succeeded: false, message: error.localizedDescription)
            }
        }
    }
    private enum ExecutionError: LocalizedError {
        case invalidHost, unownedRoute, verificationFailed
        var errorDescription: String? {
            switch self {
            case .invalidHost: return "Invalid IPv4 host route"
            case .unownedRoute: return "Route is not owned by NetMonitor or has changed"
            case .verificationFailed: return "Route verification failed"
            }
        }
    }
}
