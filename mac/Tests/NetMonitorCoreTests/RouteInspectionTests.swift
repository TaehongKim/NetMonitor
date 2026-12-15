import XCTest
@testable import NetMonitorCore

final class RouteInspectionTests: XCTestCase {
    func testDefaultHostAndDirectRoute() throws {
        let defaultRoute = "destination: default\n gateway: 192.0.2.1\n interface: en0\n flags: <UP,GATEWAY,DONE>"
        let fallback = try RouteInspection.parse(defaultRoute, address: "203.0.113.1")
        XCTAssertFalse(fallback.isExactHost)
        XCTAssertNil(fallback.exactHostRoute)
        let host = "destination: 203.0.113.1\n gateway: 192.0.2.1\n interface: en0\n flags: <UP,GATEWAY,HOST,DONE>"
        XCTAssertEqual(try RouteInspection.parse(host, address: "203.0.113.1").exactHostRoute, ManagedRoute(interface: "en0", gateway: "192.0.2.1"))
        let direct = "destination: 127.0.0.1\n interface: lo0\n flags: <UP,HOST,DONE,LOCAL>"
        XCTAssertEqual(try RouteInspection.parse(direct, address: "127.0.0.1").exactHostRoute, ManagedRoute(interface: "lo0", gateway: ""))
    }
    func testMalformedAndDefaultInputRejected() {
        XCTAssertThrowsError(try RouteInspection.parse("destination: default\ninterface: en0", address: "1.1.1.1"))
        XCTAssertThrowsError(try RouteInspection.parse("", address: "default"))
        XCTAssertThrowsError(try RouteInspection.parse("destination: 1.1.1.1\ninterface: en0\nflags: <UP>", address: "1.1.1.1"))
    }
}
