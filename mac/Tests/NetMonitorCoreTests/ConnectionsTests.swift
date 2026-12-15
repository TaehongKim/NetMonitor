import XCTest
@testable import NetMonitorCore

final class ConnectionsTests: XCTestCase {
    func testNetstatParsing() {
        let input = """
        Proto Recv-Q Send-Q Local Address Foreign Address (state) rxbytes txbytes rhiwat shiwat pid epid
        tcp4 0 0 192.0.2.10.12345 203.0.113.2.443 ESTABLISHED 10 20 1 1 123 0
        tcp4 0 0 *.80 *.* LISTEN 0 0 1 1 0 0
        tcp6 0 0 ::1.80 *.* LISTEN 0 0 1 1 99 0
        tcp4 0 0 invalid.4 203.0.113.2.443 ESTABLISHED 0 0 1 1 123 0
        """
        let values = TCPConnections.parse(input) { $0 == 123 ? "browser" : nil }
        XCTAssertEqual(values.count, 2)
        XCTAssertEqual(values[0].processName, "browser")
        XCTAssertEqual(values[0].localAddress, "192.0.2.10")
        XCTAssertEqual(values[0].remotePort, "443")
        XCTAssertNil(values[1].pid)
        XCTAssertEqual(values[1].remoteAddress, "*")
    }
    func testLocalAndListeningClassification() {
        let input = """
        tcp4 0 0 127.0.0.1.12345 127.0.0.1.443 ESTABLISHED 0 0 1 1 1 0
        tcp4 0 0 192.0.2.10.12345 192.0.2.11.443 ESTABLISHED 0 0 1 1 1 0
        tcp4 0 0 192.0.2.10.12345 203.0.113.1.443 ESTABLISHED 0 0 1 1 1 0
        tcp4 0 0 *.80 *.* LISTEN 0 0 1 1 0 0
        """
        let values = TCPConnections.parse(input)
        let addresses: Set<String> = ["192.0.2.10", "192.0.2.11"]
        XCTAssertTrue(values[0].isLocal(assignedAddresses: addresses))
        XCTAssertTrue(values[1].isLocal(assignedAddresses: addresses))
        XCTAssertFalse(values[2].isLocal(assignedAddresses: addresses))
        XCTAssertTrue(values[3].isListening)
    }
}
