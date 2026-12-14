import Foundation
import SystemConfiguration

public struct NetworkService: Equatable, Identifiable {
    public let id: String
    public let name: String
    public let bsdName: String?
    public let enabled: Bool
    public init(id: String, name: String, bsdName: String?, enabled: Bool) {
        self.id = id; self.name = name; self.bsdName = bsdName; self.enabled = enabled
    }
}

public enum NetworkServiceOrder {
    public enum OrderError: Error, Equatable { case unavailable, invalidOrder, missingService, disabledService }

    public static func read() throws -> [NetworkService] {
        guard let prefs = SCPreferencesCreate(nil, "NetMonitor" as CFString, nil),
              let set = SCNetworkSetCopyCurrent(prefs),
              let ids = SCNetworkSetGetServiceOrder(set) as? [String],
              let services = SCNetworkSetCopyServices(set) as? [SCNetworkService] else { throw OrderError.unavailable }
        var byID: [String: NetworkService] = [:]
        for service in services {
            guard let id = SCNetworkServiceGetServiceID(service) as String?,
                  let name = SCNetworkServiceGetName(service) as String? else { throw OrderError.invalidOrder }
            let interface = SCNetworkServiceGetInterface(service)
            let bsd = interface.flatMap { SCNetworkInterfaceGetBSDName($0) as String? }
            guard byID[id] == nil else { throw OrderError.invalidOrder }
            byID[id] = NetworkService(id: id, name: name, bsdName: bsd, enabled: SCNetworkServiceGetEnabled(service))
        }
        guard Set(ids).count == ids.count, Set(ids) == Set(byID.keys) else { throw OrderError.invalidOrder }
        return ids.compactMap { byID[$0] }
    }

    public static func prioritize(_ id: String, in services: [NetworkService]) throws -> [String] {
        let ids = services.map(\.id)
        guard Set(ids).count == ids.count else { throw OrderError.invalidOrder }
        guard let service = services.first(where: { $0.id == id }) else { throw OrderError.missingService }
        guard service.enabled else { throw OrderError.disabledService }
        return [id] + ids.filter { $0 != id }
    }

    /// Preserve saved relative order for surviving services, then retain newly added services in current order.
    public static func restore(saved: [String], current: [String]) throws -> [String] {
        guard Set(saved).count == saved.count, Set(current).count == current.count else { throw OrderError.invalidOrder }
        let currentSet = Set(current), savedSet = Set(saved)
        return saved.filter { currentSet.contains($0) } + current.filter { !savedSet.contains($0) }
    }
}
