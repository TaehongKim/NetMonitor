import Darwin
import Foundation
import IOKit
import SystemConfiguration

public struct AdapterInfo: Equatable, Identifiable {
    public var id: String { bsdName }
    public let bsdName: String
    public let serviceName: String?
    public let displayName: String
    public let macAddress: String?
    public let ipv4Addresses: [String]
    public let gateway: String?
    public let isUp: Bool
    public let kind: Kind
    /// nil means IOKit could not identify the interface's physical ancestry.
    public let isUSB: Bool?
    public let isVirtual: Bool

    public enum Kind: String { case wifi, ethernet, other }
}

public enum AdapterClassification {
    public static func unambiguousGateway(_ candidates: [String]) -> String? {
        let unique = Set(candidates.filter { !$0.isEmpty })
        return unique.count == 1 ? unique.first : nil
    }
    public static func isVirtual(name: String, type: String?, displayName: String) -> Bool {
        let prefixes = ["utun", "awdl", "llw", "bridge", "vmnet", "vmenet", "vnic", "ipsec", "gif", "stf", "p2p", "lo", "anpi", "ap"]
        let virtualTypes = ["bridge", "bond", "vlan", "ppp", "l2tp", "pptp", "ipsec"]
        return prefixes.contains(where: { name.lowercased().hasPrefix($0) }) ||
            virtualTypes.contains(where: { (type ?? "").lowercased().contains($0) }) ||
            displayName.lowercased().contains("thunderbolt bridge")
    }

    public static func kind(type: String?, displayName: String) -> AdapterInfo.Kind {
        let value = ((type ?? "") + " " + displayName).lowercased()
        if value.contains("ieee80211") || value.contains("wi-fi") || value.contains("airport") { return .wifi }
        if value.contains("ethernet") || value.contains("usb") || value.contains("lan") { return .ethernet }
        return .other
    }
}

public enum AdapterDiscovery {
    private static func usbConnection(_ name: String) -> Bool? {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, name) else { return nil }
        var object = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard object != 0 else { return nil }
        defer { IOObjectRelease(object) }
        for _ in 0..<64 {
            let usbClasses: [String] = ["IOUSBHostDevice", "IOUSBHostInterface", "IOUSBDevice", "IOUSBInterface"]
            if usbClasses.contains(where: { type in type.withCString { IOObjectConformsTo(object, $0) != 0 } }) {
                return true
            }
            var iterator: io_iterator_t = 0
            guard IORegistryEntryGetParentIterator(object, kIOServicePlane, &iterator) == KERN_SUCCESS else { return nil }
            let parent = IOIteratorNext(iterator)
            IOObjectRelease(iterator)
            if parent == 0 { return false }
            IOObjectRelease(object)
            object = parent
        }
        return nil
    }
    public static func list() -> [AdapterInfo] {
        struct InterfaceState { var addresses: [String] = []; var up = false }
        var states: [String: InterfaceState] = [:]
        var first: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&first) == 0 {
            defer { freeifaddrs(first) }
            var cursor = first
            while let entry = cursor {
                let value = entry.pointee
                let name = String(cString: value.ifa_name)
                var state = states[name, default: InterfaceState()]
                state.up = state.up || (value.ifa_flags & UInt32(IFF_UP) != 0 && value.ifa_flags & UInt32(IFF_RUNNING) != 0)
                if let address = value.ifa_addr, Int32(address.pointee.sa_family) == AF_INET {
                    var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                        state.addresses.append(String(cString: host))
                    }
                }
                states[name] = state
                cursor = value.ifa_next
            }
        }

        let interfaces = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface]) ?? []
        var hardware: [String: SCNetworkInterface] = [:]
        for interface in interfaces {
            if let name = SCNetworkInterfaceGetBSDName(interface) as String? { hardware[name] = interface }
        }
        var services: [String: String] = [:]
        if let preferences = SCPreferencesCreate(nil, "NetMonitor" as CFString, nil),
           let all = SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] {
            for service in all {
                guard let interface = SCNetworkServiceGetInterface(service),
                      let name = SCNetworkInterfaceGetBSDName(interface) as String?,
                      let title = SCNetworkServiceGetName(service) as String? else { continue }
                if services[name] == nil { services[name] = title }
            }
        }
        let store = SCDynamicStoreCreate(nil, "NetMonitor" as CFString, nil, nil)
        var gateways: [String: [String]] = [:]
        if let store = store,
           let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String] {
            for key in keys.sorted() {
                guard let ipv4 = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                      let name = ipv4["InterfaceName"] as? String,
                      let router = ipv4["Router"] as? String else { continue }
                gateways[name, default: []].append(router)
            }
        }
        return Set(states.keys).union(hardware.keys).sorted().map { name in
            let interface = hardware[name]
            let display = interface.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? } ?? name
            let type = interface.flatMap { SCNetworkInterfaceGetInterfaceType($0) as String? }
            let mac = interface.flatMap { SCNetworkInterfaceGetHardwareAddressString($0) as String? }
            let state = states[name, default: InterfaceState()]
            return AdapterInfo(bsdName: name, serviceName: services[name], displayName: display,
                macAddress: mac, ipv4Addresses: state.addresses.sorted(), gateway: AdapterClassification.unambiguousGateway(gateways[name] ?? []),
                isUp: state.up, kind: AdapterClassification.kind(type: type, displayName: display),
                isUSB: usbConnection(name),
                isVirtual: AdapterClassification.isVirtual(name: name, type: type, displayName: display))
        }
    }
}
