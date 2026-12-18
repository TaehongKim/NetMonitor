import Darwin
import Foundation

/// A managed route destination is either a plain IPv4 host ("203.0.113.1", a /32 route)
/// or a network in CIDR form ("13.224.0.0/14"). Networks are limited to /8.../31 with no host bits set.
public enum RouteDestination {
    public struct Network: Equatable {
        public let address: String
        public let prefix: Int
        let value: UInt32
        let mask: UInt32

        public var netmask: String { Self.text(mask) }
        public func contains(_ ip: String) -> Bool {
            guard let other = RouteDestination.number(ip) else { return false }
            return other & mask == value
        }
        static func text(_ number: UInt32) -> String {
            "\(number >> 24).\((number >> 16) & 255).\((number >> 8) & 255).\(number & 255)"
        }
    }

    public static func network(_ text: String) -> Network? {
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[1].isEmpty, parts[1].utf8.allSatisfy({ (48...57).contains($0) }),
              let prefix = Int(parts[1]), (8...31).contains(prefix),
              let value = number(String(parts[0])) else { return nil }
        let mask = ~UInt32(0) << UInt32(32 - prefix)
        guard value & ~mask == 0 else { return nil }
        return Network(address: String(parts[0]), prefix: prefix, value: value, mask: mask)
    }

    public static func isNetwork(_ text: String) -> Bool { text.contains("/") }

    /// True for a usable IPv4 host address or a well-formed network.
    public static func isValid(_ text: String) -> Bool {
        if isNetwork(text) { return network(text) != nil }
        return text != "0.0.0.0" && number(text) != nil
    }

    /// Text for people: hosts are shown as /32.
    public static func display(_ text: String) -> String { isNetwork(text) ? text : "\(text)/32" }

    static func number(_ text: String) -> UInt32? {
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return nil }
        return UInt32(bigEndian: address.s_addr)
    }
}
