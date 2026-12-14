import XCTest
@testable import NetMonitorCore

final class MacServiceOrderBackendTests: XCTestCase {
    func testOrderValidation() throws {
        XCTAssertNoThrow(try MacServiceOrderBackend.validate(expected: ["a", "b"], desired: ["b", "a"]))
        XCTAssertThrowsError(try MacServiceOrderBackend.validate(expected: ["a", "b"], desired: ["a"]))
        XCTAssertThrowsError(try MacServiceOrderBackend.validate(expected: ["a", "b"], desired: ["a", "a"]))
        XCTAssertThrowsError(try MacServiceOrderBackend.validate(expected: [], desired: []))
    }
    func testStateFileRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = FileMainInterfaceStateStore(url: dir.appendingPathComponent("main.json"))
        let state = MainInterfaceState(preference: .init(mac: "aa:bb", serviceID: "wifi", originalServiceOrder: ["a", "wifi"]), phase: .prioritizing)
        try store.save(state); XCTAssertEqual(try store.load(), state)
        try store.save(nil); XCTAssertNil(try store.load())
    }
}
