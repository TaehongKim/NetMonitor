import XCTest
@testable import NetMonitorCore

final class RelatedHostsTests: XCTestCase {
    func testExtractsResourceHostsButNotLinks() {
        let html = """
        <link rel="stylesheet" href="https://wwwv2.tailscale.com/_next/a.css">
        <script src="//cdn.example.net/x.js"></script>
        <img srcset="https://cdn.sanity.io/i.png 2x" src="https://cdn.sanity.io/i.png">
        <img src="/local.png"><script src="https://tailscale.com/self.js"></script>
        <a href="https://www.youtube.com/channel">YouTube</a>
        """
        XCTAssertEqual(RelatedHosts.extract(fromHTML: html, pageHost: "tailscale.com"),
                       ["wwwv2.tailscale.com", "cdn.example.net", "cdn.sanity.io"])
    }
}
