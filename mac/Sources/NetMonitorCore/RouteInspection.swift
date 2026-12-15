import Darwin
import Foundation

public struct RouteLookup: Equatable {
    public let destination: String
    public let interface: String
    public let gateway: String?
    public let isExactHost: Bool
    public let isScoped: Bool
    public var exactHostRoute: ManagedRoute? {
        isExactHost ? ManagedRoute(interface: interface, gateway: gateway ?? "") : nil
    }
}

public enum RouteInspection {
    public enum InspectionError: LocalizedError {
        case invalidAddress, malformedOutput, commandFailed(String)
        public var errorDescription: String? {
            switch self {
            case .invalidAddress: return "A valid IPv4 host address is required."
            case .malformedOutput: return "Unable to interpret route lookup output."
            case .commandFailed(let message): return message
            }
        }
    }
    public static func parse(_ output: String, address: String) throws -> RouteLookup {
        var ip = in_addr()
        guard inet_pton(AF_INET, address, &ip) == 1, address != "0.0.0.0" else { throw InspectionError.invalidAddress }
        var fields: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if ["destination", "interface", "gateway", "flags"].contains(key) {
                guard fields[key] == nil else { throw InspectionError.malformedOutput }
                fields[key] = value
            }
        }
        guard let destination = fields["destination"], !destination.isEmpty,
              let interface = fields["interface"], !interface.isEmpty,
              let rawFlags = fields["flags"], rawFlags.hasPrefix("<"), rawFlags.hasSuffix(">") else { throw InspectionError.malformedOutput }
        let flags = Set(rawFlags.dropFirst().dropLast().split(separator: ",").map(String.init))
        var destinationAddress = in_addr()
        let matches = inet_pton(AF_INET, destination, &destinationAddress) == 1 && destinationAddress.s_addr == ip.s_addr
        if matches && !flags.contains("HOST") { throw InspectionError.malformedOutput }
        let gateway = fields["gateway"].flatMap { $0.isEmpty ? nil : $0 }
        return RouteLookup(destination: destination, interface: interface, gateway: gateway,
                           isExactHost: matches && flags.contains("HOST"), isScoped: flags.contains("IFSCOPE"))
    }
    public static func lookup(_ address: String) throws -> RouteLookup {
        var parsed = in_addr()
        guard inet_pton(AF_INET, address, &parsed) == 1, address != "0.0.0.0" else { throw InspectionError.invalidAddress }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/route")
        process.arguments = ["-n", "get", address]
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output; process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InspectionError.commandFailed(String(data: errorData, encoding: .utf8) ?? "route lookup failed")
        }
        guard let text = String(data: data, encoding: .utf8) else { throw InspectionError.malformedOutput }
        return try parse(text, address: address)
    }
}
