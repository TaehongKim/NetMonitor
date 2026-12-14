import Foundation

public struct WatchedAdapter: Equatable {
    public enum Kind: String { case wireless, wired, unknown }
    public let name: String
    public let mac: String
    public let description: String
    public let kind: Kind
    public let isVirtual: Bool
    public init(name: String, mac: String, description: String, kind: Kind, isVirtual: Bool = false) {
        self.name = name; self.mac = mac; self.description = description; self.kind = kind; self.isVirtual = isVirtual
    }
}
public struct AdapterReplacement: Equatable {
    public let old: FreeAdapter
    public let new: WatchedAdapter
}
public struct AdapterWatchResult {
    public let knownMacs: [String]
    public let replacements: [AdapterReplacement]
}

public enum AdapterWatch {
    private static func mac(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    }
    private static func kind(_ entry: FreeAdapter) -> WatchedAdapter.Kind {
        switch entry.kind.lowercased() {
        case "wireless": return .wireless
        case "wired": return .wired
        case "":
            let value = (entry.name + " " + entry.description).lowercased()
            return ["wireless", "wi-fi", "wifi", "802.11", "wlan"].contains(where: value.contains) ? .wireless : .wired
        default: return .unknown
        }
    }
    /// The caller persists knownMacs and applies replacements atomically across settings and routing.
    public static func check(settings: MonitorSettings, adapters: [WatchedAdapter]) -> AdapterWatchResult {
        let present = Set(adapters.map { mac($0.mac) }.filter { !$0.isEmpty })
        let oldKnown = Set((settings.knownMacs ?? []).map(mac).filter { !$0.isEmpty })
        let nextKnown = oldKnown.union(present).sorted()
        guard settings.configured, settings.knownMacs != nil else {
            return AdapterWatchResult(knownMacs: nextKnown, replacements: [])
        }
        let missing = settings.freeAdapters.filter { !mac($0.mac).isEmpty && !present.contains(mac($0.mac)) }
        let candidates = adapters.filter { item in
            let address = mac(item.mac)
            return !item.isVirtual && item.kind != .unknown && !address.isEmpty && !oldKnown.contains(address) &&
                !settings.freeAdapters.contains { $0.matches(name: item.name, mac: item.mac, description: item.description) }
        }
        var replacements: [AdapterReplacement] = []
        for group in [WatchedAdapter.Kind.wireless, .wired] {
            let old = missing.filter { kind($0) == group }
            let new = candidates.filter { $0.kind == group }
            // Two missing entries or duplicate candidate records are ambiguous; never guess.
            if old.count == 1 && new.count == 1 { replacements.append(AdapterReplacement(old: old[0], new: new[0])) }
        }
        return AdapterWatchResult(knownMacs: nextKnown, replacements: replacements)
    }
}
