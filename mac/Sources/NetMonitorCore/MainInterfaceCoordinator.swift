import Foundation

public struct MainInterfaceState: Codable, Equatable {
    public enum Phase: String, Codable { case prioritizing, active, restoring }
    public var preference: MainInterfacePreference
    public var phase: Phase
    public init(preference: MainInterfacePreference, phase: Phase) { self.preference = preference; self.phase = phase }
}
public protocol MainInterfaceStateStore {
    func load() throws -> MainInterfaceState?
    func save(_ state: MainInterfaceState?) throws
}
public protocol ServiceOrderBackend {
    func read() throws -> [NetworkService]
    /// Atomically reject the change if the current order no longer equals expected.
    func replace(expected: [String], with desired: [String]) throws
}

public enum MainInterfaceCoordinator {
    public enum CoordinatorError: Error { case alreadyPinned, notPinned, invalidIdentity, verificationFailed, recoveryRequired }

    /// Caller must serialize the operation and store state in a protected location.
    public static func pin(mac: String, adapters: [AdapterInfo], backend: ServiceOrderBackend, store: MainInterfaceStateStore) throws {
        let previous = try store.load()
        guard previous == nil || previous?.phase == .active else { throw CoordinatorError.recoveryRequired }
        let services = try backend.read(), current = services.map(\.id)
        let original = previous?.preference.originalServiceOrder ?? current
        let selection = try MainInterfaceSelector.select(mac: mac, adapters: adapters, services: services)
        let desired = selection.desiredOrder
        var state = MainInterfaceState(preference: MainInterfacePreference(mac: selection.adapter.macAddress ?? mac,
            serviceID: selection.service.id, originalServiceOrder: original), phase: .prioritizing)
        try store.save(state)
        if current != desired { try backend.replace(expected: current, with: desired) }
        guard try backend.read().map(\.id) == desired else { throw CoordinatorError.verificationFailed }
        state.phase = .active
        try store.save(state)
    }

    /// Reassert the selected service without overwriting the original order.
    public static func reassert(adapters: [AdapterInfo], backend: ServiceOrderBackend, store: MainInterfaceStateStore) throws {
        guard let state = try store.load() else { throw CoordinatorError.notPinned }
        guard state.phase == .active else { throw CoordinatorError.recoveryRequired }
        let services = try backend.read(), current = services.map(\.id)
        let selection = try MainInterfaceSelector.select(mac: state.preference.mac, adapters: adapters, services: services)
        guard selection.service.id == state.preference.serviceID else { throw CoordinatorError.invalidIdentity }
        if current != selection.desiredOrder { try backend.replace(expected: current, with: selection.desiredOrder) }
        guard try backend.read().map(\.id) == selection.desiredOrder else { throw CoordinatorError.verificationFailed }
    }
    /// A missing adapter or interrupted prior change leaves the service order untouched.
    public static func reassertIfConfigured(adapters: [AdapterInfo], backend: ServiceOrderBackend, store: MainInterfaceStateStore) throws {
        guard try store.load() != nil else { return }
        try reassert(adapters: adapters, backend: backend, store: store)
    }

    /// Accepts incomplete prior phases so the saved order can be restored after interruption.
    public static func clear(backend: ServiceOrderBackend, store: MainInterfaceStateStore) throws {
        guard var state = try store.load() else { throw CoordinatorError.notPinned }
        let current = try backend.read().map(\.id)
        let desired = try NetworkServiceOrder.restore(saved: state.preference.originalServiceOrder, current: current)
        state.phase = .restoring
        try store.save(state)
        if current != desired { try backend.replace(expected: current, with: desired) }
        guard try backend.read().map(\.id) == desired else { throw CoordinatorError.verificationFailed }
        try store.save(nil)
    }
}
