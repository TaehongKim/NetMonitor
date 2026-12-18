import XCTest
@testable import NetMonitorCore

final class NetworkRouteTests: XCTestCase {
    private let route = ManagedRoute(interface: "en6", gateway: "192.168.0.1")

    func testDestinationParsing() {
        XCTAssertEqual(RouteDestination.network("13.224.0.0/14")?.netmask, "255.252.0.0")
        XCTAssertEqual(RouteDestination.network("120.52.22.96/27")?.netmask, "255.255.255.224")
        XCTAssertNil(RouteDestination.network("13.224.0.1/14"), "host bits set")
        for bad in ["13.224.0.0/7", "13.224.0.0/32", "13.224.0.0/", "13.224.0.0/+8", "13.224.0.0/ 8", "x/14", "13.224.0.0/14/1", ""] {
            XCTAssertNil(RouteDestination.network(bad), bad)
        }
        XCTAssertTrue(RouteDestination.isValid("203.0.113.1"))
        XCTAssertTrue(RouteDestination.isValid("13.224.0.0/14"))
        XCTAssertFalse(RouteDestination.isValid("0.0.0.0"))
        XCTAssertFalse(RouteDestination.isValid("default"))
        XCTAssertEqual(RouteDestination.display("203.0.113.1"), "203.0.113.1/32")
        XCTAssertEqual(RouteDestination.display("13.224.0.0/14"), "13.224.0.0/14")
        XCTAssertTrue(RouteDestination.network("13.224.0.0/14")!.contains("13.227.1.1"))
        XCTAssertFalse(RouteDestination.network("13.224.0.0/14")!.contains("13.228.0.1"))
    }

    func testPolicyForNetworks() {
        XCTAssertTrue(IPv4Policy.isAllowedRouteTarget("13.224.0.0/14"))
        for bad in ["169.254.0.0/16", "169.0.0.0/8", "127.0.0.0/8", "0.0.0.0/8", "224.0.0.0/8", "240.0.0.0/8", "10.0.0.1/8", "1.2.3.4/32"] {
            XCTAssertFalse(IPv4Policy.isAllowedRouteTarget(bad), bad)
        }
    }

    func testCloudFrontParsingKeepsOnlyCloudFrontIPv4() throws {
        let json = """
        {"prefixes":[
          {"ip_prefix":"13.224.0.0/14","service":"CLOUDFRONT"},
          {"ip_prefix":"3.0.0.0/15","service":"AMAZON"},
          {"ip_prefix":"54.239.128.0/18","service":"CLOUDFRONT"}],
         "ipv6_prefixes":[{"ipv6_prefix":"2600:9000::/28","service":"CLOUDFRONT"}]}
        """
        XCTAssertEqual(try CloudFrontRanges.parse(Data(json.utf8)), ["13.224.0.0/14", "54.239.128.0/18"])
        XCTAssertThrowsError(try CloudFrontRanges.parse(Data("[]".utf8)))
    }

    private func sampleRanges() -> [String] { (0..<30).map { "52.\(100 + $0).0.0/16" } }

    func testNormalizeDropsUnsafeAndTurnsHostPrefixIntoAddress() throws {
        let input = sampleRanges() + ["120.52.22.96/32", "169.254.0.0/16", "127.0.0.0/8", "13.224.0.1/14", "junk", "52.100.0.0/16"]
        let result = try CloudFrontRanges.normalize(input)
        XCTAssertEqual(result.count, 31)
        XCTAssertTrue(result.contains("120.52.22.96"))
        XCTAssertFalse(result.contains("169.254.0.0/16"))
        XCTAssertFalse(result.contains("13.224.0.1/14"))
        XCTAssertThrowsError(try CloudFrontRanges.normalize(["13.224.0.0/14"]), "too few ranges are not trusted")
    }

    func testRangesContainingLocalAddressesAreExcluded() {
        let ranges = ["13.224.0.0/14", "52.100.0.0/16", "120.52.22.96"]
        XCTAssertEqual(CloudFrontRanges.excluding(ranges, containing: ["52.100.4.4", "192.168.0.10", "bad"]), ["13.224.0.0/14", "120.52.22.96"])
        XCTAssertEqual(CloudFrontRanges.excluding(ranges, containing: ["120.52.22.96"]), ["13.224.0.0/14", "52.100.0.0/16"])
    }

    func testLoadUsesFreshCacheAndFallsBackToStaleOnDownloadFailure() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("cf-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: base) }
        let directory = try ProtectedDirectory(path: base.path, owner: geteuid())
        let json = "{\"prefixes\":[" + sampleRanges().map { "{\"ip_prefix\":\"\($0)\",\"service\":\"CLOUDFRONT\"}" }.joined(separator: ",") + "]}"
        let start = Date(timeIntervalSince1970: 2_000_000)
        var downloads = 0
        let first = try CloudFrontRanges.load(directory: directory, now: start) { downloads += 1; return Data(json.utf8) }
        XCTAssertEqual(first.count, 30)
        _ = try CloudFrontRanges.load(directory: directory, now: start.addingTimeInterval(3600)) { downloads += 1; return Data(json.utf8) }
        XCTAssertEqual(downloads, 1, "a fresh cache must not download again")
        let stale = try CloudFrontRanges.load(directory: directory, now: start.addingTimeInterval(48 * 3600)) { throw CloudFrontRanges.RangeError.download("offline") }
        XCTAssertEqual(stale.count, 30)
        XCTAssertThrowsError(try CloudFrontRanges.load(directory: nil) { throw CloudFrontRanges.RangeError.download("offline") })
    }

    func testNetworkLookupParsing() throws {
        let network = RouteDestination.network("13.224.0.0/14")!
        let exact = "destination: 13.224.0.0\n mask: 255.252.0.0\n gateway: 192.168.0.1\n interface: en6\n flags: <UP,GATEWAY,DONE,STATIC>"
        XCTAssertEqual(try RouteInspection.parseNetwork(exact, network: network).exactHostRoute, route)
        let wider = "destination: 13.0.0.0\n mask: 255.0.0.0\n gateway: 192.168.0.1\n interface: en6\n flags: <UP,GATEWAY,DONE>"
        XCTAssertNil(try RouteInspection.parseNetwork(wider, network: network).exactHostRoute)
        let fallback = "destination: default\n mask: default\n gateway: 172.16.8.1\n interface: en0\n flags: <UP,GATEWAY,DONE>"
        XCTAssertNil(try RouteInspection.parseNetwork(fallback, network: network).exactHostRoute)
        XCTAssertThrowsError(try RouteInspection.parseNetwork("destination: 13.224.0.0\nflags: <UP>", network: network))
    }

    func testBackendUsesNetCommandsForNetworks() throws {
        var commands: [[String]] = []
        var output = "destination: default\nmask: default\ngateway: 172.16.8.1\ninterface: en0\nflags: <UP,GATEWAY>"
        let backend = MacRouteBackend(inspect: { destination in
            if let network = RouteDestination.network(destination) { return try RouteInspection.parseNetwork(output, network: network) }
            return try RouteInspection.parse(output, address: destination)
        }, run: { commands.append($0) })
        try backend.setHostRoute("13.224.0.0/14", route: route)
        XCTAssertEqual(commands, [["-n", "add", "-net", "13.224.0.0/14", "192.168.0.1"]])
        output = "destination: 13.224.0.0\nmask: 255.252.0.0\ngateway: 192.168.0.1\ninterface: en6\nflags: <UP,GATEWAY,STATIC>"
        try backend.deleteHostRoute("13.224.0.0/14", route: route)
        XCTAssertEqual(commands.last, ["-n", "delete", "-net", "13.224.0.0/14", "192.168.0.1"])
        XCTAssertThrowsError(try backend.setHostRoute("169.254.0.0/16", route: route))
        XCTAssertThrowsError(try backend.setHostRoute("13.224.0.1/14", route: route))
        XCTAssertEqual(commands.count, 2)
    }

    func testPlannerRoutesNetworksAndRejectsMalformedOnes() {
        let rules = [RouteRule(fields: ["Target": .string(CloudFrontRanges.target), "InterfaceAlias": .string("USB")])]
        let interfaces = [RouteInterface(name: "en6", alias: "USB", mac: "", gateway: "192.168.0.1", connected: true)]
        let plan = RoutePlanner.plan(rules: rules, interfaces: interfaces,
                                     resolved: [CloudFrontRanges.target: ["13.224.0.0/14", "203.0.113.5"]], previous: [:])
        XCTAssertTrue(plan.warnings.isEmpty)
        XCTAssertEqual(plan.actions, [.set(ip: "13.224.0.0/14", route: route), .set(ip: "203.0.113.5", route: route)])
        let bad = RoutePlanner.plan(rules: rules, interfaces: interfaces,
                                    resolved: [CloudFrontRanges.target: ["13.224.0.1/14"]], previous: [:])
        XCTAssertTrue(bad.actions.isEmpty)
        XCTAssertFalse(bad.warnings.isEmpty)
    }

    func testRetentionLeavesCloudFrontRangesAlone() {
        let rules = [RouteRule(fields: ["Target": .string(CloudFrontRanges.target), "InterfaceAlias": .string("USB")])]
        let seen: IPRetention.Seen = [CloudFrontRanges.target: ["1.1.1.0/24": Date()]]
        let result = IPRetention.merge(rules: rules, resolved: [CloudFrontRanges.target: ["13.224.0.0/14"]], seen: seen)
        XCTAssertEqual(result.resolved[CloudFrontRanges.target], ["13.224.0.0/14"])
        XCTAssertTrue(result.seen.isEmpty)
    }
}
