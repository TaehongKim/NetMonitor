import Foundation

public enum HelperClientError: LocalizedError {
    case unavailable(String), rejected(String), timeout
    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .rejected(let message): return message
        case .timeout: return "Helper did not respond"
        }
    }
}

public enum HelperClient {
    public static func status(timeout: TimeInterval = 3, completion: @escaping (Result<String, Error>) -> Void) {
        let connection = NSXPCConnection(machServiceName: HelperIdentity.machService, options: .privileged)
        status(connection: connection, timeout: timeout, completion: completion)
    }
    static func status(connection: NSXPCConnection, timeout: TimeInterval = 3, completion: @escaping (Result<String, Error>) -> Void) {
        request(connection: connection, timeout: timeout, operation: { proxy, reply in proxy.status(reply: reply) }, completion: completion)
    }
    public static func setMain(mac: String, completion: @escaping (Result<String, Error>) -> Void) {
        request(operation: { proxy, reply in proxy.setMain(mac, reply: reply) }, completion: completion)
    }
    public static func clearMain(completion: @escaping (Result<String, Error>) -> Void) {
        request(operation: { proxy, reply in proxy.clearMain(reply: reply) }, completion: completion)
    }
    public static func notifyWake(completion: @escaping (Result<String, Error>) -> Void) {
        request(operation: { proxy, reply in proxy.didWake(reply: reply) }, completion: completion)
    }
    public static func mainStatus(completion: @escaping (Result<MainInterfaceState?, Error>) -> Void) {
        request(operation: { proxy, reply in proxy.mainStatus(reply: reply) }) { result in
            completion(result.flatMap { string in Result { try JSONDecoder().decode(MainInterfaceState?.self, from: Data(string.utf8)) } })
        }
    }
    public static func loadRules(completion: @escaping (Result<ProtectedRulesStore.Snapshot, Error>) -> Void) {
        // the helper answers on its serial queue, which may be busy with a long route sync for a while
        request(connection: NSXPCConnection(machServiceName: HelperIdentity.machService, options: .privileged), timeout: 120,
                operation: { proxy, reply in proxy.loadRules(reply: reply) }) { result in
            completion(result.flatMap { string in Result { try JSONDecoder().decode(ProtectedRulesStore.Snapshot.self, from: Data(string.utf8)) } })
        }
    }
    public static func replaceRules(_ rules: [RouteRule], expectedRevision: String, completion: @escaping (Result<ProtectedRulesStore.Snapshot, Error>) -> Void) {
        do {
            let data = try JSONEncoder().encode(rules)
            // the helper answers on its serial queue, which may be busy with a long route sync for a while
            request(connection: NSXPCConnection(machServiceName: HelperIdentity.machService, options: .privileged), timeout: 120,
                    operation: { proxy, reply in proxy.replaceRules(data, expectedRevision: expectedRevision, reply: reply) }) { result in
                completion(result.flatMap { string in Result { try JSONDecoder().decode(ProtectedRulesStore.Snapshot.self, from: Data(string.utf8)) } })
            }
        } catch { completion(.failure(error)) }
    }
    public static func syncRules(expectedRevision: String, completion: @escaping (Result<RuleSyncReport, Error>) -> Void) {
        let connection = NSXPCConnection(machServiceName: HelperIdentity.machService, options: .privileged)
        request(connection: connection, timeout: 120, operation: { proxy, reply in
            proxy.syncRules(expectedRevision: expectedRevision, reply: reply)
        }) { result in
            completion(result.flatMap { string in Result { try JSONDecoder().decode(RuleSyncReport.self, from: Data(string.utf8)) } })
        }
    }
    private static func request(operation: @escaping (NetMonitorHelperProtocol, @escaping (Bool, String) -> Void) -> Void,
                                completion: @escaping (Result<String, Error>) -> Void) {
        request(connection: NSXPCConnection(machServiceName: HelperIdentity.machService, options: .privileged), timeout: 3, operation: operation, completion: completion)
    }
    private static func request(connection: NSXPCConnection, timeout: TimeInterval,
                                operation: @escaping (NetMonitorHelperProtocol, @escaping (Bool, String) -> Void) -> Void,
                                completion: @escaping (Result<String, Error>) -> Void) {
        connection.remoteObjectInterface = NSXPCInterface(with: NetMonitorHelperProtocol.self)
        let lock = NSLock()
        var finished = false
        func finish(_ result: Result<String, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            lock.unlock()
            connection.invalidate()
            completion(result)
        }
        connection.resume()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in
            finish(.failure(HelperClientError.unavailable(error.localizedDescription)))
        }) as? NetMonitorHelperProtocol else {
            finish(.failure(HelperClientError.unavailable("Helper interface unavailable"))); return
        }
        operation(proxy) { allowed, message in
            finish(allowed ? .success(message) : .failure(HelperClientError.rejected(message)))
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + max(timeout, 0)) { finish(.failure(HelperClientError.timeout)) }
    }
}
