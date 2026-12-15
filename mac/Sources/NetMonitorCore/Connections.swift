import Darwin
import Foundation

public struct TCPConnection: Identifiable, Equatable {
    public var id: String { "\(localAddress):\(localPort)-\(remoteAddress):\(remotePort)-\(pid ?? 0)-\(state)" }
    public let localAddress: String
    public let localPort: String
    public let remoteAddress: String
    public let remotePort: String
    public let state: String
    public let pid: Int32?
    public let processName: String?
    public var isListening: Bool { state.caseInsensitiveCompare("LISTEN") == .orderedSame }
    /// A local connection targets loopback or another IPv4 address assigned to this Mac.
    public func isLocal(assignedAddresses: Set<String>) -> Bool {
        func isLoopback(_ address: String) -> Bool {
            var parsed = in_addr()
            guard inet_pton(AF_INET, address, &parsed) == 1 else { return false }
            return UInt32(bigEndian: parsed.s_addr) >> 24 == 127
        }
        return isLoopback(localAddress) || isLoopback(remoteAddress) || assignedAddresses.contains(remoteAddress)
    }
}

public enum TCPConnections {
    /// Parses macOS `netstat -anv -p tcp` output; unknown PID and process names remain absent.
    public static func parse(_ output: String, processName: (Int32) -> String? = { _ in nil }) -> [TCPConnection] {
        func endpoint(_ raw: Substring) -> (String, String)? {
            guard let separator = raw.lastIndex(of: ".") else { return nil }
            let address = String(raw[..<separator]), port = String(raw[raw.index(after: separator)...])
            guard !address.isEmpty, port == "*" || UInt16(port) != nil else { return nil }
            var parsed = in_addr()
            guard address == "*" || inet_pton(AF_INET, address, &parsed) == 1 else { return nil }
            return (address, port)
        }
        var names: [Int32: String] = [:]
        var missing = Set<Int32>()
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 6, fields[0] == "tcp4", let local = endpoint(fields[3]), let remote = endpoint(fields[4]) else { return nil }
            let pid = fields.count > 10 ? Int32(fields[10]).flatMap { $0 > 0 ? $0 : nil } : nil
            var name: String?
            if let pid = pid {
                if names[pid] == nil && !missing.contains(pid) {
                    if let resolved = processName(pid) { names[pid] = resolved } else { missing.insert(pid) }
                }
                name = names[pid]
            }
            return TCPConnection(localAddress: local.0, localPort: local.1, remoteAddress: remote.0,
                                 remotePort: remote.1, state: String(fields[5]), pid: pid, processName: name)
        }
    }
    public static func read() throws -> [TCPConnection] {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/sbin/netstat")
        process.arguments = ["-anv", "-p", "tcp"]
        let pipe = Pipe(); process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadUnknown)
        }
        return parse(output) { pid in
            var buffer = [CChar](repeating: 0, count: 4096)
            let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
            guard count > 0 else { return nil }
            return URL(fileURLWithPath: String(cString: buffer)).lastPathComponent
        }
    }
}
