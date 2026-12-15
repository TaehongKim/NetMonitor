import Foundation

public enum RouteVerification: Equatable {
    case matches
    case missingHostRoute
    case mismatch(actual: ManagedRoute, scoped: Bool)
    case unavailable(String)
}

public enum RouteVerifier {
    public static func verify(ip: String, expected: ManagedRoute, lookup: (String) throws -> RouteLookup = RouteInspection.lookup) -> RouteVerification {
        do {
            let actual = try lookup(ip)
            guard let host = actual.exactHostRoute else { return .missingHostRoute }
            if host == expected && !actual.isScoped { return .matches }
            return .mismatch(actual: host, scoped: actual.isScoped)
        } catch { return .unavailable(error.localizedDescription) }
    }
}
