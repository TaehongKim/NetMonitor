import Darwin
import Foundation

/// Which IPv4 addresses may become managed host routes.
/// Loopback, link-local, multicast, reserved/broadcast and "this network" addresses are refused:
/// a /32 route for them can break local services or hijack local traffic, and a DNS answer
/// (or a compromised caller) must not be able to request one.
public enum IPv4Policy {
    public static func isAllowedRouteTarget(_ value: String) -> Bool {
        if RouteDestination.isNetwork(value) {
            // A /8.../31 network: its first octet is fixed, so checking the base address covers the 0/127/224+ rules.
            guard let network = RouteDestination.network(value), isAllowedRouteTarget(network.address) else { return false }
            return !network.contains("169.254.0.1")             // must not swallow link-local
        }
        var address = in_addr()
        guard inet_pton(AF_INET, value, &address) == 1 else { return false }
        let ip = UInt32(bigEndian: address.s_addr)
        let first = ip >> 24
        if first == 0 || first == 127 { return false }          // 0.0.0.0/8, loopback
        if first >= 224 { return false }                        // multicast, reserved, broadcast
        if ip >> 16 == 0xA9FE { return false }                  // 169.254.0.0/16 link-local
        return true
    }
}
