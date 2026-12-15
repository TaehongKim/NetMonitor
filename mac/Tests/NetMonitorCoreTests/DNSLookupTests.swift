import XCTest
@testable import NetMonitorCore

final class DNSLookupTests: XCTestCase {
    func testCompressedARecordsAndDuplicate() throws {
        let question = try DNSLookup.queryPacket(name: "example.com", id: 0x1234)
        var response = question
        response[2] = 0x81; response[3] = 0x80; response[7] = 3
        response += [0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 1, 2, 3, 4]
        response += [0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 1, 2, 3, 4]
        response += [0xc0, 0x0c, 0, 1, 0, 1, 0, 0, 0, 30, 0, 4, 5, 6, 7, 8]
        XCTAssertEqual(try DNSLookup.parseResponse(response, id: 0x1234), ["1.2.3.4", "5.6.7.8"])
        XCTAssertThrowsError(try DNSLookup.parseResponse(response, id: 1))
        XCTAssertThrowsError(try DNSLookup.parseResponse(Array(response.dropLast()), id: 0x1234))
        response[question.count + 1] = UInt8(question.count) // forward/self pointer
        XCTAssertThrowsError(try DNSLookup.parseResponse(response, id: 0x1234))
    }
    func testNormalizationAndInvalidNames() throws {
        XCTAssertEqual(DNSLookup.normalize(" １２７。０．０．１\u{200b}"), "127.0.0.1")
        XCTAssertEqual(try DNSLookup.resolve("１２７。０。０。１").addresses, ["127.0.0.1"])
        XCTAssertThrowsError(try DNSLookup.queryPacket(name: "bad..example", id: 1))
    }
}
