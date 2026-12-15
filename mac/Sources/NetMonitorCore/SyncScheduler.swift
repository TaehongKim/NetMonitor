import Foundation

/// Serializes asynchronous sync attempts. The handler must call its completion once.
public final class SyncScheduler {
    private let queue: DispatchQueue
    private let debounce: TimeInterval
    private let interval: TimeInterval
    private let handler: (@escaping () -> Void) -> Void
    private var timer: DispatchSourceTimer?
    private var scheduled: DispatchWorkItem?
    private var running = false
    private var pending = false
    private var active = false
    private var generation: UInt64 = 0

    public init(debounce: TimeInterval = 2, interval: TimeInterval = 120,
                queue: DispatchQueue = DispatchQueue(label: "com.netmonitor.sync-scheduler"),
                handler: @escaping (@escaping () -> Void) -> Void) {
        self.queue = queue; self.debounce = max(0, debounce); self.interval = max(0.01, interval); self.handler = handler
    }
    public func start() {
        queue.async {
            guard !self.active else { return }
            self.active = true
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            timer.schedule(deadline: .now() + self.interval, repeating: self.interval)
            timer.setEventHandler { [weak self] in self?.schedule() }
            self.timer = timer; timer.resume()
            self.schedule(delay: 0)
        }
    }
    public func trigger() { queue.async { self.schedule() } }
    public func stop() {
        queue.async {
            self.active = false; self.pending = false; self.generation &+= 1
            self.scheduled?.cancel(); self.scheduled = nil
            self.timer?.cancel(); self.timer = nil
        }
    }
    private func schedule(delay: TimeInterval? = nil) {
        guard active else { return }
        generation &+= 1
        let token = generation
        scheduled?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self = self, self.active, self.generation == token else { return }
            self.scheduled = nil
            guard !self.running else { self.pending = true; return }
            self.run()
        }
        scheduled = item
        queue.asyncAfter(deadline: .now() + (delay ?? debounce), execute: item)
    }
    private func run() {
        running = true
        var completed = false
        handler { [weak self] in
            guard let self = self else { return }
            self.queue.async {
                guard !completed else { return }
                completed = true
                self.running = false
                if self.active && self.pending { self.pending = false; self.schedule() }
            }
        }
    }
    deinit { timer?.cancel(); scheduled?.cancel() }
}
