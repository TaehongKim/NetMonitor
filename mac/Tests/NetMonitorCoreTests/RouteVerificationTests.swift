import XCTest
@testable import NetMonitorCore

final class RouteVerificationTests: XCTestCase {
    func testMatchesMissingMismatchAndLookupError() throws {
        let expected = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        let host = try RouteInspection.parse("destination: 203.0.113.1\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP,HOST>", address: "203.0.113.1")
        let fallback = try RouteInspection.parse("destination: default\ngateway: 192.0.2.1\ninterface: en0\nflags: <UP>", address: "203.0.113.1")
        XCTAssertEqual(RouteVerifier.verify(ip: "203.0.113.1", expected: expected, lookup: { _ in host }), .matches)
        XCTAssertEqual(RouteVerifier.verify(ip: "203.0.113.1", expected: expected, lookup: { _ in fallback }), .missingHostRoute)
        XCTAssertEqual(RouteVerifier.verify(ip: "203.0.113.1", expected: .init(interface: "en1", gateway: "198.51.100.1"), lookup: { _ in host }), .mismatch(actual: expected, scoped: false))
        if case .unavailable = RouteVerifier.verify(ip: "203.0.113.1", expected: expected, lookup: { _ in throw CocoaError(.fileReadUnknown) }) {} else { XCTFail("Expected lookup error") }
    }
}
