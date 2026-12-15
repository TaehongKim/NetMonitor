import XCTest
@testable import NetMonitorCore

private final class MemoryMainState: MainInterfaceStateStore {
    var state: MainInterfaceState?
    func load() throws -> MainInterfaceState? { state }
    func save(_ state: MainInterfaceState?) throws { self.state = state }
}
private final class FakeServiceOrder: ServiceOrderBackend {
    var services: [NetworkService]
    var fail = false
    init(_ services: [NetworkService]) { self.services = services }
    func read() throws -> [NetworkService] { services }
    func replace(expected: [String], with desired: [String]) throws {
        guard !fail, services.map(\.id) == expected else { throw CocoaError(.fileWriteUnknown) }
        let byID = Dictionary(uniqueKeysWithValues: services.map { ($0.id, $0) })
        services = desired.compactMap { byID[$0] }
    }
}

final class MainInterfaceCoordinatorTests: XCTestCase {
    private func service(_ id: String) -> NetworkService { NetworkService(id: id, name: id, bsdName: id, enabled: true) }
    private var wifi: AdapterInfo { AdapterInfo(bsdName: "b", serviceName: "b", displayName: "Wi-Fi", macAddress: "84:2f:57:08:f5:f5", ipv4Addresses: [], gateway: nil, isUp: false, kind: .wifi, isUSB: false, isVirtual: false) }
    private var ethernet: AdapterInfo { AdapterInfo(bsdName: "a", serviceName: "a", displayName: "Ethernet", macAddress: "84:2f:57:08:f5:f6", ipv4Addresses: [], gateway: nil, isUp: false, kind: .ethernet, isUSB: false, isVirtual: false) }
    func testSwitchAndRestoreOriginalOrder() throws {
        let backend = FakeServiceOrder([service("a"), service("b"), service("c")]), store = MemoryMainState()
        try MainInterfaceCoordinator.pin(mac: wifi.macAddress!, adapters: [wifi, ethernet], backend: backend, store: store)
        try MainInterfaceCoordinator.pin(mac: ethernet.macAddress!, adapters: [wifi, ethernet], backend: backend, store: store)
        XCTAssertEqual(backend.services.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(store.state?.preference.originalServiceOrder, ["a", "b", "c"])
        try MainInterfaceCoordinator.clear(backend: backend, store: store)
        XCTAssertEqual(backend.services.map(\.id), ["a", "b", "c"])
    }
    func testPinAndRestoreWithNewService() throws {
        let backend = FakeServiceOrder([service("a"), service("b")]), store = MemoryMainState()
        try MainInterfaceCoordinator.pin(mac: "84:2f:57:08:f5:f5", adapters: [wifi], backend: backend, store: store)
        XCTAssertEqual(backend.services.map(\.id), ["b", "a"])
        XCTAssertEqual(store.state?.phase, .active)
        backend.services.swapAt(0, 1)
        try MainInterfaceCoordinator.reassert(adapters: [wifi], backend: backend, store: store)
        XCTAssertEqual(backend.services.map(\.id), ["b", "a"])
        XCTAssertEqual(store.state?.preference.originalServiceOrder, ["a", "b"])
        backend.services.append(service("new"))
        try MainInterfaceCoordinator.clear(backend: backend, store: store)
        XCTAssertEqual(backend.services.map(\.id), ["a", "b", "new"])
        XCTAssertNil(store.state)
    }
    func testFailedPinRetainsRestorableOriginal() throws {
        let backend = FakeServiceOrder([service("a"), service("b")]), store = MemoryMainState()
        backend.fail = true
        XCTAssertThrowsError(try MainInterfaceCoordinator.pin(mac: "84:2f:57:08:f5:f5", adapters: [wifi], backend: backend, store: store))
        XCTAssertEqual(store.state?.phase, .prioritizing)
        XCTAssertEqual(store.state?.preference.originalServiceOrder, ["a", "b"])
        backend.fail = false
        try MainInterfaceCoordinator.clear(backend: backend, store: store)
        XCTAssertNil(store.state)
    }
    func testMissingAdapterDoesNotReorder() throws {
        let backend = FakeServiceOrder([service("a"), service("b")]), store = MemoryMainState()
        try MainInterfaceCoordinator.pin(mac: "84:2f:57:08:f5:f5", adapters: [wifi], backend: backend, store: store)
        backend.services.swapAt(0, 1)
        XCTAssertThrowsError(try MainInterfaceCoordinator.reassert(adapters: [], backend: backend, store: store))
        XCTAssertEqual(backend.services.map(\.id), ["a", "b"])
    }
    func testAutomaticMaintenanceWithoutPinnedWiFiIsNoOp() throws {
        let backend = FakeServiceOrder([service("a"), service("b")]), store = MemoryMainState()
        try MainInterfaceCoordinator.reassertIfConfigured(adapters: [], backend: backend, store: store)
        XCTAssertEqual(backend.services.map(\.id), ["a", "b"])
    }
}
