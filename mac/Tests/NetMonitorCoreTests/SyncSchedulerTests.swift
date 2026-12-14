import XCTest
@testable import NetMonitorCore

final class SyncSchedulerTests: XCTestCase {
    func testCoalescesChangesAndDoesNotOverlap() {
        let first = expectation(description: "first sync")
        let second = expectation(description: "one follow-up")
        let lock = NSLock()
        var count = 0, completion: (() -> Void)?
        let scheduler = SyncScheduler(debounce: 0.02, interval: 100) { done in
            lock.lock(); count += 1; let current = count; completion = done; lock.unlock()
            if current == 1 { first.fulfill() } else if current == 2 { second.fulfill() }
        }
        scheduler.start()
        wait(for: [first], timeout: 2)
        scheduler.trigger(); scheduler.trigger(); scheduler.trigger()
        let delay = expectation(description: "debounce elapsed")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { delay.fulfill() }
        wait(for: [delay], timeout: 2)
        lock.lock(); XCTAssertEqual(count, 1); let done = completion; lock.unlock()
        done?()
        wait(for: [second], timeout: 2)
        lock.lock(); XCTAssertEqual(count, 2); let finish = completion; lock.unlock()
        finish?(); scheduler.stop()
    }
    func testTriggerBeforeStartDoesNotRun() {
        let inverted = expectation(description: "not started"); inverted.isInverted = true
        let scheduler = SyncScheduler(debounce: 0, interval: 100) { done in inverted.fulfill(); done() }
        scheduler.trigger()
        wait(for: [inverted], timeout: 0.1)
        scheduler.stop()
    }
}
