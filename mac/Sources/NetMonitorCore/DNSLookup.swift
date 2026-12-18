import Darwin
import Foundation

public enum DNSLookupError: Error, Equatable, LocalizedError {
    case invalidName, invalidServer, invalidResponse, truncated, responseCode(Int), noRecords, system(String)
    public var errorDescription: String? {
        switch self {
        case .invalidName: return "Invalid domain name"
        case .invalidServer: return "DNS server must be an IPv4 address"
        case .invalidResponse: return "Invalid DNS response"
        case .truncated: return "DNS response was truncated"
        case .responseCode(let code): return "DNS server returned error \(code)"
        case .noRecords: return "No IPv4 records"
        case .system(let message): return message
        }
    }
}

public struct DNSResult {
    public let addresses: [String]
    public let milliseconds: Double
}

public enum DNSLookup {
    public static func normalize(_ input: String) -> String {
        input.precomposedStringWithCompatibilityMapping
            .unicodeScalars.filter { !$0.properties.isWhitespace && $0.value != 0x200B && $0.value != 0xFEFF }
            .map(String.init).joined().replacingOccurrences(of: "。", with: ".")
    }

    public static func queryPacket(name: String, id: UInt16) throws -> [UInt8] {
        let normalized = normalize(name).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !normalized.isEmpty,
              !normalized.contains(where: { "/:@?#[]%\\".contains($0) }),
              let host = URL(string: "http://" + normalized)?.host,
              !host.contains(":"), !host.contains("/"), host.utf8.count <= 253 else { throw DNSLookupError.invalidName }
        var result: [UInt8] = [UInt8(id >> 8), UInt8(id & 255), 1, 0, 0, 1, 0, 0, 0, 0, 0, 0]
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            let bytes = Array(label.utf8)
            guard !bytes.isEmpty, bytes.count <= 63,
                  bytes.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 }),
                  bytes.first != 45, bytes.last != 45 else { throw DNSLookupError.invalidName }
            result.append(UInt8(bytes.count)); result.append(contentsOf: bytes)
        }
        result.append(contentsOf: [0, 0, 1, 0, 1])
        return result
    }

    public static func parseResponse(_ data: [UInt8], id: UInt16, question: [UInt8]? = nil) throws -> [String] {
        guard data.count >= 12, UInt16(data[0]) << 8 | UInt16(data[1]) == id,
              data[2] & 0x80 != 0, data[2] & 0x78 == 0 else { throw DNSLookupError.invalidResponse }
        guard data[2] & 0x02 == 0 else { throw DNSLookupError.truncated }
        let code = Int(data[3] & 15)
        guard code == 0 else { throw DNSLookupError.responseCode(code) }
        func word(_ pos: Int) throws -> Int {
            guard pos >= 0, pos + 2 <= data.count else { throw DNSLookupError.invalidResponse }
            return Int(data[pos]) << 8 | Int(data[pos + 1])
        }
        func skipName(_ start: Int) throws -> Int {
            var pos = start, end: Int?, visited = Set<Int>(), length = 0
            while true {
                guard pos < data.count, visited.insert(pos).inserted else { throw DNSLookupError.invalidResponse }
                let byte = Int(data[pos])
                if byte == 0 { return end ?? (pos + 1) }
                if byte & 0xC0 == 0xC0 {
                    guard pos + 1 < data.count else { throw DNSLookupError.invalidResponse }
                    let target = (byte & 0x3F) << 8 | Int(data[pos + 1])
                    guard target < pos else { throw DNSLookupError.invalidResponse }
                    if end == nil { end = pos + 2 }; pos = target; continue
                }
                guard byte & 0xC0 == 0, byte <= 63, pos + 1 + byte <= data.count else { throw DNSLookupError.invalidResponse }
                length += byte + 1
                guard length <= 255 else { throw DNSLookupError.invalidResponse }
                pos += byte + 1
            }
        }
        let questions = try word(4), answers = try word(6)
        guard questions == 1 else { throw DNSLookupError.invalidResponse }
        var pos = try skipName(12)
        guard pos + 4 <= data.count, try word(pos) == 1, try word(pos + 2) == 1 else { throw DNSLookupError.invalidResponse }
        pos += 4
        if let question = question {
            guard question.count == pos - 12,
                  zip(data[12..<pos], question).allSatisfy({ left, right in
                      let lower: (UInt8) -> UInt8 = { (65...90).contains($0) ? $0 + 32 : $0 }
                      return lower(left) == lower(right)
                  }) else { throw DNSLookupError.invalidResponse }
        }
        var result: [String] = []
        for _ in 0..<answers {
            pos = try skipName(pos)
            guard pos + 10 <= data.count else { throw DNSLookupError.invalidResponse }
            let type = try word(pos), recordClass = try word(pos + 2), size = try word(pos + 8)
            pos += 10
            guard pos + size <= data.count else { throw DNSLookupError.invalidResponse }
            if type == 1, recordClass == 1, size == 4 {
                let address = data[pos..<(pos + 4)].map(String.init).joined(separator: ".")
                if !result.contains(address), result.count < 32 { result.append(address) }
            }
            pos += size
        }
        guard !result.isEmpty else { throw DNSLookupError.noRecords }
        return result
    }

    public static func resolve(_ input: String, server: String? = nil, timeout: TimeInterval = 3) throws -> DNSResult {
        let started = ProcessInfo.processInfo.systemUptime
        let name = normalize(input)
        if CloudFrontRanges.isTarget(name) {
            // Previews and lookups outside the helper have no protected cache, so this downloads the AWS list.
            let ranges = try CloudFrontRanges.load(directory: nil)
            return DNSResult(addresses: ranges, milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000)
        }
        var literal = in_addr()
        if inet_pton(AF_INET, name, &literal) == 1 { return DNSResult(addresses: [name], milliseconds: 0) }
        let query = try queryPacket(name: name, id: UInt16.random(in: 0...UInt16.max))
        let id = UInt16(query[0]) << 8 | UInt16(query[1])
        let addresses: [String]
        if let server = server, !server.isEmpty {
            var endpoint = sockaddr_in(); endpoint.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            endpoint.sin_family = sa_family_t(AF_INET); endpoint.sin_port = in_port_t(53).bigEndian
            guard inet_pton(AF_INET, normalize(server), &endpoint.sin_addr) == 1 else { throw DNSLookupError.invalidServer }
            let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard fd >= 0 else { throw DNSLookupError.system(String(cString: strerror(errno))) }
            defer { close(fd) }
            var time = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
            guard timeout > 0, setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size)) == 0 else { throw DNSLookupError.system("Invalid DNS timeout") }
            let connected = withUnsafePointer(to: &endpoint) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard connected == 0, query.withUnsafeBytes({ send(fd, $0.baseAddress, $0.count, 0) }) == query.count else { throw DNSLookupError.system(String(cString: strerror(errno))) }
            var response = [UInt8](repeating: 0, count: 65535)
            let count = recv(fd, &response, response.count, 0)
            guard count >= 0 else { throw DNSLookupError.system(String(cString: strerror(errno))) }
            addresses = try parseResponse(Array(response.prefix(count)), id: id, question: Array(query.dropFirst(12)))
        } else {
            var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
            var head: UnsafeMutablePointer<addrinfo>?
            let code = getaddrinfo(name, nil, &hints, &head)
            guard code == 0 else { throw DNSLookupError.system(String(cString: gai_strerror(code))) }
            defer { freeaddrinfo(head) }
            var result: [String] = [], current = head
            while let entry = current {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(entry.pointee.ai_addr, entry.pointee.ai_addrlen, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let address = String(cString: host)
                    if !result.contains(address), result.count < 32 { result.append(address) }
                }
                current = entry.pointee.ai_next
            }
            guard !result.isEmpty else { throw DNSLookupError.noRecords }
            addresses = result
        }
        return DNSResult(addresses: addresses, milliseconds: (ProcessInfo.processInfo.systemUptime - started) * 1000)
    }
}
