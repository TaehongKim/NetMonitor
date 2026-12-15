import Darwin
import Foundation

public struct InterfaceCounters: Equatable {
    public let received: UInt64
    public let sent: UInt64
    public init(received: UInt64, sent: UInt64) { self.received = received; self.sent = sent }
}

public struct ThroughputSample: Equatable {
    public let time: TimeInterval
    public let receivedPerSecond: Double
    public let sentPerSecond: Double
    public let counters: InterfaceCounters
}

/// Tracks independent interfaces and drops old baselines when interfaces disappear.
public struct ThroughputTracker {
    private var previous: [String: (TimeInterval, InterfaceCounters)] = [:]
    public private(set) var history: [String: [ThroughputSample]] = [:]
    public let historyLimit: Int

    public init(historyLimit: Int = 60) { self.historyLimit = max(1, historyLimit) }

    public mutating func update(_ counters: [String: InterfaceCounters], at time: TimeInterval) -> [String: ThroughputSample] {
        previous = previous.filter { counters[$0.key] != nil }
        history = history.filter { counters[$0.key] != nil }
        var result: [String: ThroughputSample] = [:]
        for (name, current) in counters {
            defer { previous[name] = (time, current) }
            guard let (lastTime, last) = previous[name], time > lastTime else { continue }
            let interval = time - lastTime
            let received = current.received >= last.received ? current.received - last.received : 0
            let sent = current.sent >= last.sent ? current.sent - last.sent : 0
            let sample = ThroughputSample(time: time, receivedPerSecond: Double(received) / interval,
                sentPerSecond: Double(sent) / interval, counters: current)
            result[name] = sample
            history[name, default: []].append(sample)
            if let count = history[name]?.count, count > historyLimit {
                history[name]?.removeFirst(count - historyLimit)
            }
        }
        return result
    }
}

public enum InterfaceCounterReader {
    public static func read() throws -> [String: InterfaceCounters] {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        // The interface list can grow between calls; retry when the buffer becomes too small.
        for _ in 0..<4 {
            var bytes = [UInt8](repeating: 0, count: size + 4096)
            var available = bytes.count
            let status = bytes.withUnsafeMutableBytes { buffer in
                sysctl(&mib, u_int(mib.count), buffer.baseAddress, &available, nil, 0)
            }
            if status != 0 {
                if errno == ENOMEM { size = max(available, bytes.count * 2); continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var result: [String: InterfaceCounters] = [:]
            var offset = 0
            while offset + 4 <= available {
                var length: UInt16 = 0
                withUnsafeMutableBytes(of: &length) { destination in
                    bytes.withUnsafeBytes { source in destination.copyBytes(from: UnsafeRawBufferPointer(rebasing: source[offset..<(offset + 2)])) }
                }
                let messageLength = Int(length)
                guard messageLength >= 4, offset + messageLength <= available else { throw POSIXError(.EINVAL) }
                if Int32(bytes[offset + 3]) == RTM_IFINFO2, messageLength >= MemoryLayout<if_msghdr2>.size {
                    var header = if_msghdr2()
                    withUnsafeMutableBytes(of: &header) { destination in
                        bytes.withUnsafeBytes { source in destination.copyBytes(from: UnsafeRawBufferPointer(rebasing: source[offset..<(offset + destination.count)])) }
                    }
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(header.ifm_index), &name) != nil {
                        result[String(cString: name)] = InterfaceCounters(received: header.ifm_data.ifi_ibytes, sent: header.ifm_data.ifi_obytes)
                    }
                }
                offset += messageLength
            }
            return result
        }
        throw POSIXError(.ENOMEM)
    }
}
