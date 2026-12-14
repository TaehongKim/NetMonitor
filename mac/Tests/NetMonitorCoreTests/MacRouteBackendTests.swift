import XCTest
@testable import NetMonitorCore

final class MacRouteBackendTests: XCTestCase {
    func testHostCommandsAndValidation() throws {
        var commands: [[String]] = []
        var output = "destination: default\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP,GATEWAY>"
        let backend = MacRouteBackend(inspect: { try RouteInspection.parse(output, address: $0) }, run: { commands.append($0) })
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        try backend.setHostRoute("203.0.113.1", route: route)
        XCTAssertEqual(commands, [["-n", "add", "-host", "203.0.113.1", "192.0.2.1"]])
        output = "destination: 203.0.113.1\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP,GATEWAY,HOST>"
        try backend.deleteHostRoute("203.0.113.1", route: route)
        XCTAssertEqual(commands.last, ["-n", "delete", "-host", "203.0.113.1", "192.0.2.1"])
        XCTAssertThrowsError(try backend.setHostRoute("default", route: route))
        output = "destination: 203.0.113.1\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP,HOST,IFSCOPE>"
        XCTAssertThrowsError(try backend.deleteHostRoute("203.0.113.1", route: route))
        XCTAssertEqual(commands.count, 2)
    }
}
