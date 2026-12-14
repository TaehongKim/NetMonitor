import XCTest
import Darwin
@testable import NetMonitorCore

private final class TestMainOperations: MainInterfaceOperations {
    var lastMAC: String?
    func pin(mac: String) throws { lastMAC = mac }
    func clear() throws { lastMAC = nil }
    func status() throws -> MainInterfaceState? { nil }
}
private struct TestRulesOperations: HelperRulesOperations {
    let store: ProtectedRulesStore
    func snapshot() throws -> ProtectedRulesStore.Snapshot { try store.snapshot() }
    func replace(_ data: Data, expectedRevision: String) throws -> ProtectedRulesStore.Snapshot {
        try store.replace(data, expectedRevision: expectedRevision)
    }
    func sync(expectedRevision: String) throws -> RuleSyncReport {
        let snapshot = try store.snapshot()
        guard snapshot.revision == expectedRevision else { throw ProtectedRulesStore.StoreError.staleRevision }
        return RuleSyncReport(ruleCount: snapshot.rules.count, plannedChanges: 0)
    }
}

final class HelperIdentityTests: XCTestCase {
    func testOnlyNonRootConsoleUserIsAccepted() {
        XCTAssertTrue(HelperIdentity.permits(clientUID: 501, consoleUID: 501))
        XCTAssertFalse(HelperIdentity.permits(clientUID: 502, consoleUID: 501))
        XCTAssertFalse(HelperIdentity.permits(clientUID: 0, consoleUID: 0))
        XCTAssertFalse(HelperIdentity.permits(clientUID: 501, consoleUID: nil))
    }
    func testAnonymousXPCConnection() throws {
        guard geteuid() != 0 else { throw XCTSkip("Anonymous client test requires a non-root user") }
        let listener = NSXPCListener.anonymous()
        let delegate = HelperListener(consoleUID: { geteuid() })
        listener.delegate = delegate
        listener.resume()
        defer { listener.invalidate(); withExtendedLifetime(delegate) {} }
        let done = expectation(description: "helper reply")
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        HelperClient.status(connection: connection) { result in
            if case .success(let text) = result { XCTAssertTrue(text.contains("development build")) }
            else { XCTFail("Expected a successful XPC response: \(result)") }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }
    func testAnonymousXPCRejectsWrongConsoleUser() throws {
        guard geteuid() != 0 else { throw XCTSkip("Anonymous client test requires a non-root user") }
        let listener = NSXPCListener.anonymous()
        let delegate = HelperListener(consoleUID: { 0 })
        listener.delegate = delegate; listener.resume()
        defer { listener.invalidate(); withExtendedLifetime(delegate) {} }
        let done = expectation(description: "rejected connection")
        HelperClient.status(connection: NSXPCConnection(listenerEndpoint: listener.endpoint), timeout: 2) { result in
            if case .success = result { XCTFail("Connection should be rejected") }
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }
    func testMainRequestUsesInjectedOperations() throws {
        guard geteuid() != 0 else { throw XCTSkip("Anonymous client test requires a non-root user") }
        let listener = NSXPCListener.anonymous(), operations = TestMainOperations()
        let delegate = HelperListener(consoleUID: { geteuid() }, mainOperations: operations)
        listener.delegate = delegate; listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: NetMonitorHelperProtocol.self)
        connection.resume()
        defer { connection.invalidate(); listener.invalidate(); withExtendedLifetime(delegate) {} }
        let done = expectation(description: "main operation")
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in XCTFail("\(error)"); done.fulfill() } as! NetMonitorHelperProtocol
        proxy.setMain("84:2f:57:08:f5:f5") { success, _ in
            XCTAssertTrue(success)
            XCTAssertEqual(operations.lastMAC, "84:2f:57:08:f5:f5")
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
    }
    func testRulesOverAnonymousXPC() throws {
        guard geteuid() != 0 else { throw XCTSkip("Anonymous client test requires a non-root user") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ProtectedRulesStore(directory: try ProtectedDirectory(path: dir.path, owner: geteuid()))
        let initial = try store.snapshot()
        let listener = NSXPCListener.anonymous()
        let delegate = HelperListener(consoleUID: { geteuid() }, rulesOperations: TestRulesOperations(store: store))
        listener.delegate = delegate; listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: NetMonitorHelperProtocol.self); connection.resume()
        defer { connection.invalidate(); listener.invalidate(); withExtendedLifetime(delegate) {} }
        let done = expectation(description: "rule update")
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in XCTFail("\(error)"); done.fulfill() } as! NetMonitorHelperProtocol
        let json = Data(#"[{"Target":"example.com","InterfaceAlias":"Wi-Fi"}]"#.utf8)
        proxy.replaceRules(json, expectedRevision: initial.revision) { ok, text in
            XCTAssertTrue(ok, text)
            let snapshot = try? JSONDecoder().decode(ProtectedRulesStore.Snapshot.self, from: Data(text.utf8))
            XCTAssertEqual(snapshot?.rules.first?.target, "example.com")
            guard let revision = snapshot?.revision else { done.fulfill(); return }
            proxy.syncRules(expectedRevision: revision) { ok, text in
                XCTAssertTrue(ok, text)
                let report = try? JSONDecoder().decode(RuleSyncReport.self, from: Data(text.utf8))
                XCTAssertEqual(report?.ruleCount, 1)
                proxy.syncRules(expectedRevision: initial.revision) { ok, _ in
                    XCTAssertFalse(ok)
                    done.fulfill()
                }
            }
        }
        wait(for: [done], timeout: 5)
    }
    func testWakeRequestCallsSchedulerHook() throws {
        guard geteuid() != 0 else { throw XCTSkip("Anonymous client test requires a non-root user") }
        let listener = NSXPCListener.anonymous()
        let called = expectation(description: "wake handler")
        let replied = expectation(description: "wake reply")
        let delegate = HelperListener(consoleUID: { geteuid() }, wakeHandler: { called.fulfill() })
        listener.delegate = delegate; listener.resume()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: NetMonitorHelperProtocol.self); connection.resume()
        defer { connection.invalidate(); listener.invalidate(); withExtendedLifetime(delegate) {} }
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in XCTFail("\(error)"); replied.fulfill() } as! NetMonitorHelperProtocol
        proxy.didWake { success, _ in XCTAssertTrue(success); replied.fulfill() }
        wait(for: [called, replied], timeout: 5)
    }
}
