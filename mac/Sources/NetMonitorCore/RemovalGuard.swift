import Foundation

public enum RemovalGuard {
    public enum Error: LocalizedError {
        case mainInterfacePinned, pendingRouteOperation, managedRoutesRemain, inconsistentRuleState
        public var errorDescription: String? {
            switch self {
            case .mainInterfacePinned: return "Restore the original network service order before removing the helper."
            case .pendingRouteOperation: return "A route operation requires reconciliation before removing the helper."
            case .managedRoutesRemain: return "Managed host routes remain; remove them before removing the helper."
            case .inconsistentRuleState: return "Rule route state is not empty; reconcile it before removing the helper."
            }
        }
    }
    /// The caller must hold the shared operations lock for the full removal procedure.
    public static func check(main: MainInterfaceStateStore, journal: RouteJournalStore, rules: RuleRouteStateStore) throws {
        if try main.load() != nil { throw Error.mainInterfacePinned }
        let routes = try journal.load()
        if routes.pending != nil { throw Error.pendingRouteOperation }
        if !routes.owned.isEmpty { throw Error.managedRoutesRemain }
        if try rules.load().values.contains(where: { !$0.isEmpty }) { throw Error.inconsistentRuleState }
    }
}
