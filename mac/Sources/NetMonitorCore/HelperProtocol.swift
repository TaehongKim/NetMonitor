import Darwin
import Foundation
import Security

public enum HelperIdentity {
    public static let machService = "com.netmonitor.helper"
    /// Root-owned file written by install.sh: the code-signing requirement the app must satisfy.
    public static let clientRequirementPath = "/Library/Application Support/NetMonitor/client-requirement"

    /// Reads the requirement only from a root-owned regular file that others cannot write. Nil means "refuse everyone".
    public static func loadClientRequirement(path: String = clientRequirementPath) -> String? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == 0,
              info.st_mode & (S_IWGRP | S_IWOTH) == 0,
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let requirement = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var compiled: SecRequirement?
        guard !requirement.isEmpty, SecRequirementCreateWithString(requirement as CFString, [], &compiled) == errSecSuccess else { return nil }
        return requirement
    }

    public static func permits(clientUID: UInt32, consoleUID: UInt32?) -> Bool {
        guard let consoleUID = consoleUID, consoleUID != 0 else { return false }
        return clientUID == consoleUID
    }
}

@objc public protocol NetMonitorHelperProtocol {
    func status(reply: @escaping (Bool, String) -> Void)
    func setMain(_ mac: String, reply: @escaping (Bool, String) -> Void)
    func clearMain(reply: @escaping (Bool, String) -> Void)
    func mainStatus(reply: @escaping (Bool, String) -> Void)
    func loadRules(reply: @escaping (Bool, String) -> Void)
    func replaceRules(_ json: Data, expectedRevision: String, reply: @escaping (Bool, String) -> Void)
    func syncRules(expectedRevision: String, reply: @escaping (Bool, String) -> Void)
    func didWake(reply: @escaping (Bool, String) -> Void)
}
