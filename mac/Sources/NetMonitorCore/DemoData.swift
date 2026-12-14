import Foundation

/// Fictional documentation addresses and synthetic hardware identities only.
public enum DemoData {
    public static let adapters: [AdapterInfo] = [
        AdapterInfo(bsdName: "demo0", serviceName: "Wi-Fi", displayName: "Wi-Fi (Demo)", macAddress: "02:00:00:00:00:01", ipv4Addresses: ["192.0.2.10"], gateway: "192.0.2.1", isUp: true, kind: .wifi, isUSB: false, isVirtual: false),
        AdapterInfo(bsdName: "demo1", serviceName: "Ethernet", displayName: "Ethernet (Demo)", macAddress: "02:00:00:00:00:02", ipv4Addresses: ["198.51.100.10"], gateway: "198.51.100.1", isUp: true, kind: .ethernet, isUSB: true, isVirtual: false),
    ]
    public static let connections: [TCPConnection] = [
        TCPConnection(localAddress: "192.0.2.10", localPort: "50123", remoteAddress: "203.0.113.15", remotePort: "443", state: "ESTABLISHED", pid: 1234, processName: "Browser"),
        TCPConnection(localAddress: "198.51.100.10", localPort: "50124", remoteAddress: "203.0.113.25", remotePort: "443", state: "ESTABLISHED", pid: 2345, processName: "Example"),
    ]
    public static let rules: [RouteRule] = [
        RouteRule(fields: ["Target": .string("example.com"), "InterfaceAlias": .string("Ethernet"), "Metric": .number(1)])
    ]
    public static func counters(tick: UInt64) -> [String: InterfaceCounters] {
        ["demo0": InterfaceCounters(received: tick &* 300_000 &+ 1_500_000, sent: tick &* 70_000 &+ 350_000),
         "demo1": InterfaceCounters(received: tick &* 90_000 &+ 400_000, sent: tick &* 30_000 &+ 100_000)]
    }
}
