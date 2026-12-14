import Foundation

public struct MainInterfaceSelection {
    public let adapter: AdapterInfo
    public let service: NetworkService
    public let desiredOrder: [String]
}

public enum MainInterfaceSelector {
    public enum SelectionError: LocalizedError {
        case invalidMAC, ambiguousAdapter, unsupportedAdapter, ambiguousService
        public var errorDescription: String? {
            switch self {
            case .invalidMAC: return "A valid hardware MAC address is required"
            case .ambiguousAdapter: return "The MAC does not identify exactly one physical adapter"
            case .unsupportedAdapter: return "The selected adapter is not Wi-Fi or Ethernet"
            case .ambiguousService: return "The adapter does not identify exactly one enabled network service"
            }
        }
    }
    private static func canonicalMAC(_ value: String) -> String? {
        let parts = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: ":").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }) else { return nil }
        let bytes = parts.compactMap { UInt8($0, radix: 16) }
        guard bytes.count == 6, bytes.contains(where: { $0 != 0 }), bytes[0] & 1 == 0 else { return nil }
        return bytes.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
    public static func select(mac: String, adapters: [AdapterInfo], services: [NetworkService]) throws -> MainInterfaceSelection {
        guard let wanted = canonicalMAC(mac) else { throw SelectionError.invalidMAC }
        let matching = adapters.filter { !$0.isVirtual && $0.macAddress.flatMap(canonicalMAC) == wanted }
        guard matching.count == 1, let adapter = matching.first else { throw SelectionError.ambiguousAdapter }
        guard adapter.kind == .wifi || adapter.kind == .ethernet else { throw SelectionError.unsupportedAdapter }
        let matchedServices = services.filter { $0.bsdName == adapter.bsdName }
        guard matchedServices.count == 1, let service = matchedServices.first, service.enabled else { throw SelectionError.ambiguousService }
        return MainInterfaceSelection(adapter: adapter, service: service,
                                      desiredOrder: try NetworkServiceOrder.prioritize(service.id, in: services))
    }
}
