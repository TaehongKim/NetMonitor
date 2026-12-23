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
    func testClonedScopedHostEntryIsClearedBeforeAdd() throws {
        var commands: [[String]] = []
        var output = "destination: 203.0.113.1\ngateway: 172.16.8.1\ninterface: en0\nflags: <UP,GATEWAY,HOST,DONE,WASCLONED,IFSCOPE,IFREF,GLOBAL>"
        let backend = MacRouteBackend(inspect: { try RouteInspection.parse(output, address: $0) }, run: { args in
            commands.append(args)
            if args.contains("-ifscope") { output = "destination: default\ngateway: 172.16.8.1\ninterface: en0\nflags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>" }
        })
        XCTAssertNil(try backend.exactHostRoute("203.0.113.1"))
        try backend.setHostRoute("203.0.113.1", route: ManagedRoute(interface: "en10", gateway: "192.168.0.1"))
        XCTAssertEqual(commands, [["-n", "delete", "-host", "203.0.113.1", "-ifscope", "en0"],
                                  ["-n", "add", "-host", "203.0.113.1", "192.168.0.1"]])
    }
    func testConfiguredScopedHostRouteStillRefused() {
        let output = "destination: 203.0.113.1\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP,GATEWAY,HOST,STATIC,IFSCOPE>"
        let backend = MacRouteBackend(inspect: { try RouteInspection.parse(output, address: $0) }, run: { _ in XCTFail("no command expected") })
        XCTAssertThrowsError(try backend.setHostRoute("203.0.113.1", route: ManagedRoute(interface: "en10", gateway: "192.168.0.1")))
    }
    func testScopedCloneDeleteFallsBackToPlainDelete() throws {
        var commands: [[String]] = []
        var output = "destination: 203.0.113.1\ngateway: 172.16.8.1\ninterface: en0\nflags: <UP,GATEWAY,HOST,DONE,WASCLONED,IFSCOPE,IFREF,GLOBAL>"
        let backend = MacRouteBackend(inspect: { try RouteInspection.parse(output, address: $0) }, run: { args in
            commands.append(args)
            if args.contains("-ifscope") { throw MacRouteBackend.BackendError.commandFailed("not in table") }
            if args[1] == "delete" { output = "destination: default\ngateway: 172.16.8.1\ninterface: en0\nflags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>" }
        })
        try backend.setHostRoute("203.0.113.1", route: ManagedRoute(interface: "en10", gateway: "192.168.0.1"))
        XCTAssertEqual(commands, [["-n", "delete", "-host", "203.0.113.1", "-ifscope", "en0"],
                                  ["-n", "delete", "-host", "203.0.113.1"],
                                  ["-n", "add", "-host", "203.0.113.1", "192.168.0.1"]])
    }
}
