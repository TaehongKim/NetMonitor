import Darwin
import Foundation

/// This backend is not wired to the app or CLI. A privileged caller must journal
/// ownership and serialize all operations before making it available.
public struct MacRouteBackend: RouteBackend {
    public enum BackendError: LocalizedError {
        case invalidArgument, scopedRoute, commandFailed(String)
        public var errorDescription: String? {
            switch self {
            case .invalidArgument: return "Invalid host, gateway, or interface"
            case .scopedRoute: return "Scoped host routes require separate handling"
            case .commandFailed(let detail): return detail
            }
        }
    }
    private let inspect: (String) throws -> RouteLookup
    private let run: ([String]) throws -> Void

    public init() {
        inspect = RouteInspection.lookup
        run = { arguments in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/sbin/route")
            process.arguments = arguments
            let output = Pipe()
            process.standardOutput = output; process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw BackendError.commandFailed(String(data: data, encoding: .utf8) ?? "route command failed")
            }
        }
    }
    init(inspect: @escaping (String) throws -> RouteLookup, run: @escaping ([String]) throws -> Void) {
        self.inspect = inspect; self.run = run
    }
    public func exactHostRoute(_ ip: String) throws -> ManagedRoute? {
        try validateDestination(ip)
        let result = try inspect(ip)
        if result.isExactHost && result.isScoped && !result.isCloned { throw BackendError.scopedRoute }
        return result.exactHostRoute
    }
    public func setHostRoute(_ ip: String, route: ManagedRoute) throws {
        try validateTarget(ip); try validateRoute(route)
        try dropClonedHostRoute(ip)
        let operation = try exactHostRoute(ip) == nil ? "add" : "change"
        do {
            try run(["-n", operation, kind(ip), ip, route.gateway])
        } catch {
            // traffic may have re-created a cloned entry in between ("File exists"): clear it once more and retry
            guard operation == "add", try dropClonedHostRoute(ip) else { throw error }
            try run(["-n", operation, kind(ip), ip, route.gateway])
        }
    }
    public func deleteHostRoute(_ ip: String, route: ManagedRoute) throws {
        try validateTarget(ip); try validateRoute(route)
        guard try exactHostRoute(ip) == route else { throw BackendError.commandFailed("Host route changed before deletion") }
        try run(["-n", "delete", kind(ip), ip, route.gateway])
    }
    /// Removes a kernel-cloned host entry for `ip` (it would shadow the host route about to be added). Cloned
    /// entries are caches that the kernel rebuilds on demand, so dropping one never loses configuration.
    @discardableResult
    private func dropClonedHostRoute(_ ip: String) throws -> Bool {
        guard !RouteDestination.isNetwork(ip) else { return false }
        let result = try inspect(ip)
        guard result.isExactHost && result.isCloned else { return false }
        let plain = ["-n", "delete", "-host", ip]
        var arguments = plain
        if result.isScoped {
            guard !result.interface.isEmpty, result.interface.utf8.count < Int(IF_NAMESIZE),
                  result.interface.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
                throw BackendError.invalidArgument
            }
            arguments += ["-ifscope", result.interface]
        }
        do { try run(arguments) } catch {
            // a clone scoped to the primary interface is kept in the unscoped table on some macOS versions
            guard arguments != plain else { throw error }
            try run(plain)
        }
        return true
    }
    /// A network destination ("13.224.0.0/14") is routed with -net, a plain address with -host.
    private func kind(_ destination: String) -> String { RouteDestination.isNetwork(destination) ? "-net" : "-host" }
    private func validateTarget(_ value: String) throws {
        guard IPv4Policy.isAllowedRouteTarget(value) else { throw BackendError.invalidArgument }
    }
    private func validateHost(_ value: String) throws {
        var ip = in_addr()
        guard inet_pton(AF_INET, value, &ip) == 1, value != "0.0.0.0" else { throw BackendError.invalidArgument }
    }
    private func validateDestination(_ value: String) throws {
        guard RouteDestination.isValid(value) else { throw BackendError.invalidArgument }
    }
    private func validateRoute(_ route: ManagedRoute) throws {
        try validateHost(route.gateway)
        guard !route.interface.isEmpty, route.interface.utf8.count < Int(IF_NAMESIZE),
              route.interface.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) }) else {
            throw BackendError.invalidArgument
        }
    }
}
