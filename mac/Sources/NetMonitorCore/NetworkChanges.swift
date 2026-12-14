import Foundation
import SystemConfiguration

private final class DynamicStoreCallback {
    let handler: ([String]) -> Void
    init(_ handler: @escaping ([String]) -> Void) { self.handler = handler }
}

/// Delivers SystemConfiguration changes on a private serial queue.
public final class NetworkChanges {
    public enum ObserverError: Error { case createFailed, subscribeFailed, queueFailed }
    private var store: SCDynamicStore?
    private let queue = DispatchQueue(label: "com.netmonitor.network-changes")

    public convenience init(handler: @escaping ([String]) -> Void) throws {
        try self.init(keys: ["State:/Network/Global/IPv4"],
                      patterns: ["State:/Network/Service/.*/IPv4", "State:/Network/Interface/.*/IPv4"], handler: handler)
    }
    init(keys: [String], patterns: [String], handler: @escaping ([String]) -> Void) throws {
        let box = DynamicStoreCallback(handler)
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { pointer in
                _ = Unmanaged<DynamicStoreCallback>.fromOpaque(pointer).retain()
                return pointer
            }, release: { pointer in
                Unmanaged<DynamicStoreCallback>.fromOpaque(pointer).release()
            }, copyDescription: nil)
        guard let store = SCDynamicStoreCreate(nil, "NetMonitor" as CFString, { _, keys, info in
            guard let info = info else { return }
            let callback = Unmanaged<DynamicStoreCallback>.fromOpaque(info).takeUnretainedValue()
            callback.handler((keys as? [String]) ?? [])
        }, &context) else { throw ObserverError.createFailed }
        guard SCDynamicStoreSetNotificationKeys(store, keys as CFArray, patterns as CFArray) else { throw ObserverError.subscribeFailed }
        guard SCDynamicStoreSetDispatchQueue(store, queue) else { throw ObserverError.queueFailed }
        self.store = store
    }
    public func stop() {
        if let store = store { SCDynamicStoreSetDispatchQueue(store, nil) }
        store = nil
    }
    deinit { stop() }
}

/// Own this object for the lifetime of the daemon. No network modifications are performed here.
public final class NetworkSyncTriggers {
    private let scheduler: SyncScheduler
    private var observer: NetworkChanges?
    public init(scheduler: SyncScheduler) { self.scheduler = scheduler }
    public func start() throws {
        guard observer == nil else { return }
        observer = try NetworkChanges { [weak scheduler] _ in scheduler?.trigger() }
        scheduler.start()
    }
    public func woke() { scheduler.trigger() }
    public func stop() { observer?.stop(); observer = nil; scheduler.stop() }
    deinit { stop() }
}
