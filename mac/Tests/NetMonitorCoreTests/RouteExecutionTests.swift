import XCTest
@testable import NetMonitorCore

private final class FakeRouteBackend: RouteBackend {
    var routes: [String: ManagedRoute] = [:]
    var writes = 0
    var failVerification = false
    func exactHostRoute(_ ip: String) throws -> ManagedRoute? { routes[ip] }
    func setHostRoute(_ ip: String, route: ManagedRoute) throws { writes += 1; if !failVerification { routes[ip] = route } }
    func deleteHostRoute(_ ip: String, route: ManagedRoute) throws { writes += 1; if !failVerification { routes.removeValue(forKey: ip) } }
}

final class RouteExecutionTests: XCTestCase {
    func testOwnershipVerificationAndHostOnly() {
        let backend = FakeRouteBackend()
        let old = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        let next = ManagedRoute(interface: "en1", gateway: "198.51.100.1")
        let ip = "203.0.113.1"
        backend.routes[ip] = old
        XCTAssertFalse(RouteExecutor.execute([.set(ip: ip, route: next)], owned: [:], backend: backend)[0].succeeded)
        XCTAssertFalse(RouteExecutor.execute([.delete(ip: "default", route: old)], owned: ["default": old], backend: backend)[0].succeeded)
        XCTAssertEqual(backend.writes, 0)
        XCTAssertTrue(RouteExecutor.execute([.set(ip: ip, route: next)], owned: [ip: old], backend: backend)[0].succeeded)
        XCTAssertFalse(RouteExecutor.execute([.delete(ip: ip, route: old)], owned: [ip: old], backend: backend)[0].succeeded)
        backend.failVerification = true
        XCTAssertFalse(RouteExecutor.execute([.delete(ip: ip, route: next)], owned: [ip: next], backend: backend)[0].succeeded)
    }
}
