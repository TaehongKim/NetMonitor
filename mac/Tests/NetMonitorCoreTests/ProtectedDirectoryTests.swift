import Darwin
import XCTest
@testable import NetMonitorCore

final class ProtectedDirectoryTests: XCTestCase {
    func testPrivateDirectoryAndAtomicFile() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: path) }
        let store = try ProtectedDirectory(path: path.path, owner: geteuid())
        let second = try ProtectedDirectory(path: path.path, owner: geteuid())
        try store.withExclusiveLock {
            XCTAssertThrowsError(try second.withExclusiveLock { }) { error in
                guard case ProtectedDirectory.StorageError.busy = error else { return XCTFail("Expected lock contention") }
            }
        }
        XCTAssertNoThrow(try second.withExclusiveLock { })
        let journal = ProtectedRouteJournalStore(directory: store)
        let main = ProtectedMainInterfaceStateStore(directory: store)
        let routes = ProtectedRuleRouteStateStore(directory: store)
        var savedJournal = RouteJournal()
        let route = ManagedRoute(interface: "en0", gateway: "192.0.2.1")
        savedJournal.owned["203.0.113.1"] = route
        try journal.save(savedJournal); XCTAssertEqual(try journal.load(), savedJournal)
        try routes.save(["a.test": ["203.0.113.1": route]])
        XCTAssertEqual(try routes.load()["a.test"]?["203.0.113.1"], route)
        try main.save(nil); XCTAssertNil(try main.load())
        XCTAssertNil(try store.read("state.json"))
        try store.write(Data("hello".utf8), name: "state.json")
        XCTAssertEqual(try store.read("state.json"), Data("hello".utf8))
        XCTAssertThrowsError(try store.read("../state.json"))
        let symlink = path.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: "state.json")
        XCTAssertThrowsError(try store.read("link.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: path.appendingPathComponent("state.json").path)
        XCTAssertThrowsError(try store.read("state.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path.path)
        XCTAssertThrowsError(try ProtectedDirectory(path: path.path, owner: geteuid()))
    }
}
