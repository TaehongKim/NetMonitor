import Darwin
import XCTest
@testable import NetMonitorCore

final class RuleConfigurationTests: XCTestCase {
    func testRejectsBadRulesWithoutOverwritingExistingConfiguration() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: path) }
        let store = ProtectedRulesStore(directory: try ProtectedDirectory(path: path.path, owner: geteuid()))
        XCTAssertThrowsError(try store.existingSnapshot())
        let valid = #"[{"Target":"ａ。example","InterfaceAlias":["LAN","Wi-Fi"],"InterfaceMacs":["00:11:22:33:44:55",""],"Other":{"keep":true}}]"#
        try store.replace(Data(valid.utf8))
        let saved = try store.load()
        let snapshot = try store.snapshot()
        XCTAssertEqual(saved[0].target, "a.example")
        XCTAssertEqual(saved[0].fields["Other"], .object(["keep": .bool(true)]))
        let invalid = #"[{"Target":"x.test","InterfaceAlias":["LAN",42]}]"#
        XCTAssertThrowsError(try store.replace(Data(invalid.utf8)))
        XCTAssertEqual(try store.load(), saved)
        XCTAssertThrowsError(try store.replace(Data("[]".utf8), expectedRevision: "outdated"))
        XCTAssertEqual(try store.load(), saved)
        let emptied = try store.replace(Data("[]".utf8), expectedRevision: snapshot.revision)
        XCTAssertTrue(emptied.rules.isEmpty)
        XCTAssertNotEqual(emptied.revision, snapshot.revision)
        XCTAssertThrowsError(try RuleConfiguration.decodeAndValidate(Data(#"[{"Target":"X.test","InterfaceAlias":"LAN"},{"Target":"x.test","InterfaceAlias":"LAN"}]"#.utf8)))
        XCTAssertThrowsError(try RuleConfiguration.decodeAndValidate(Data(#"[{"Target":"0.0.0.0","InterfaceAlias":"LAN"}]"#.utf8)))
    }
}
