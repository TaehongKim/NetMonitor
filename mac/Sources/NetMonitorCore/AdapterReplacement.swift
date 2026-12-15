import Foundation

public struct MainInterfacePreference: Codable, Equatable {
    public var mac: String
    public var serviceID: String
    public var originalServiceOrder: [String]
    public init(mac: String, serviceID: String, originalServiceOrder: [String]) {
        self.mac = mac; self.serviceID = serviceID; self.originalServiceOrder = originalServiceOrder
    }
}
public struct AdapterReplacementPlan {
    public let settings: MonitorSettings
    public let rules: [RouteRule]
    public let main: MainInterfacePreference?
    public let updatedRules: Int
}
public enum AdapterReplacementPlanner {
    public enum Error: Swift.Error { case missingOrAmbiguousFreeAdapter, invalidReplacement, missingServiceID, malformedRule }

    /// Returns a new coherent snapshot; persistence and privileged changes are separate.
    public static func apply(_ change: AdapterReplacement, settings: MonitorSettings, rules: [RouteRule],
                             main: MainInterfacePreference?, newServiceID: String?) throws -> AdapterReplacementPlan {
        let oldMAC = change.old.mac.trimmingCharacters(in: .whitespacesAndNewlines)
        let newMAC = change.new.mac.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !oldMAC.isEmpty, !newMAC.isEmpty, !change.new.name.isEmpty, !change.new.isVirtual,
              change.new.kind != .unknown, oldMAC.caseInsensitiveCompare(newMAC) != .orderedSame else { throw Error.invalidReplacement }
        let matching = settings.freeAdapters.indices.filter { settings.freeAdapters[$0].mac.caseInsensitiveCompare(oldMAC) == .orderedSame }
        guard matching.count == 1, !settings.freeAdapters.contains(where: { $0.mac.caseInsensitiveCompare(newMAC) == .orderedSame }) else {
            throw Error.missingOrAmbiguousFreeAdapter
        }
        var nextSettings = settings
        nextSettings.freeAdapters[matching[0]] = FreeAdapter(name: change.new.name, mac: newMAC,
            description: change.new.description, kind: change.new.kind.rawValue)
        if let known = nextSettings.knownMacs {
            nextSettings.knownMacs = Array(Set(known.map { $0.uppercased() } + [oldMAC.uppercased(), newMAC.uppercased()])).sorted()
        }
        var nextMain = main
        if var value = main, value.mac.caseInsensitiveCompare(oldMAC) == .orderedSame {
            guard let newServiceID = newServiceID, !newServiceID.isEmpty else { throw Error.missingServiceID }
            value.mac = newMAC; value.serviceID = newServiceID; nextMain = value
        }
        var count = 0
        let nextRules = try rules.map { rule -> RouteRule in
            var aliases = rule.aliases, macs = rule.macs
            guard macs.count <= aliases.count else { throw Error.malformedRule }
            if macs.count < aliases.count { macs.append(contentsOf: repeatElement("", count: aliases.count - macs.count)) }
            var changed = false
            for index in aliases.indices {
                let hasMAC = !macs[index].isEmpty
                let match = hasMAC ? macs[index].caseInsensitiveCompare(oldMAC) == .orderedSame
                    : (!change.old.name.isEmpty && aliases[index].caseInsensitiveCompare(change.old.name) == .orderedSame)
                if match { aliases[index] = change.new.name; macs[index] = newMAC; changed = true }
            }
            guard changed else { return rule }
            count += 1
            var updated = rule
            updated.fields["InterfaceAlias"] = aliases.count == 1 ? .string(aliases[0]) : .array(aliases.map(JSONValue.string))
            updated.fields["InterfaceMacs"] = .array(macs.map(JSONValue.string))
            return updated
        }
        return AdapterReplacementPlan(settings: nextSettings, rules: nextRules, main: nextMain, updatedRules: count)
    }
}
