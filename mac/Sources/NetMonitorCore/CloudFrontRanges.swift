import Foundation

/// The reserved rule destination "cloudfront-ranges.aws" stands for every IPv4 range AWS publishes for CloudFront.
/// Services such as Slack hand out a new CloudFront address every few minutes, so one rule routes the whole range set.
public enum CloudFrontRanges {
    public static let target = "cloudfront-ranges.aws"
    public static let maxAge: TimeInterval = 24 * 3600
    static let sourceURL = URL(string: "https://ip-ranges.amazonaws.com/ip-ranges.json")!
    static let cacheName = "cloudfront-ranges.json"
    static let maxDownloadBytes = 32 * 1024 * 1024

    public enum RangeError: LocalizedError {
        case malformed, tooFew(Int), download(String)
        public var errorDescription: String? {
            switch self {
            case .malformed: return "Unexpected AWS IP range data"
            case .tooFew(let count): return "AWS IP range data has only \(count) CloudFront ranges"
            case .download(let message): return "Unable to download AWS IP ranges: \(message)"
            }
        }
    }

    struct Cache: Codable {
        var fetched: Date
        var prefixes: [String]
    }

    public static func isTarget(_ name: String) -> Bool { DNSLookup.normalize(name).lowercased() == target }

    /// CLOUDFRONT IPv4 prefixes from the published ip-ranges.json document.
    public static func parse(_ data: Data) throws -> [String] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = root["prefixes"] as? [[String: Any]] else { throw RangeError.malformed }
        return items.compactMap { item in
            (item["service"] as? String) == "CLOUDFRONT" ? item["ip_prefix"] as? String : nil
        }
    }

    /// Keeps only valid, routable, de-duplicated ranges. A /32 becomes a plain host address.
    public static func normalize(_ prefixes: [String]) throws -> [String] {
        var result = Set<String>()
        for prefix in prefixes {
            let value = prefix.hasSuffix("/32") ? String(prefix.dropLast(3)) : prefix
            guard RouteDestination.isValid(value), IPv4Policy.isAllowedRouteTarget(value) else { continue }
            result.insert(value)
        }
        guard result.count >= 20 else { throw RangeError.tooFew(result.count) }
        return result.sorted()
    }

    /// A range that contains one of this Mac's own addresses or gateways must not become a route.
    public static func excluding(_ ranges: [String], containing addresses: [String]) -> [String] {
        let local = addresses.filter { RouteDestination.number($0) != nil }
        return ranges.filter { range in
            if let network = RouteDestination.network(range) { return !local.contains(where: network.contains) }
            return !local.contains(range)
        }
    }

    /// Cached for `maxAge`; an expired cache is used when the download fails.
    public static func load(directory: ProtectedDirectory?, localAddresses: [String] = [], now: Date = Date(),
                            fetch: () throws -> Data = download) throws -> [String] {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        var cached: Cache?
        if let directory = directory, let data = try? directory.read(cacheName) {
            cached = try? decoder.decode(Cache.self, from: data)
        }
        if let cached = cached, now.timeIntervalSince(cached.fetched) >= 0, now.timeIntervalSince(cached.fetched) < maxAge,
           let ranges = try? normalize(cached.prefixes) {
            return excluding(ranges, containing: localAddresses)
        }
        do {
            let ranges = try normalize(parse(fetch()))
            if let directory = directory {
                let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
                if let data = try? encoder.encode(Cache(fetched: now, prefixes: ranges)) { try? directory.write(data, name: cacheName) }
            }
            return excluding(ranges, containing: localAddresses)
        } catch {
            if let cached = cached, let ranges = try? normalize(cached.prefixes) {
                return excluding(ranges, containing: localAddresses)
            }
            throw error
        }
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        private var stored: Result<Data, Error> = .failure(RangeError.download("no response"))
        var result: Result<Data, Error> {
            get { lock.lock(); defer { lock.unlock() }; return stored }
            set { lock.lock(); defer { lock.unlock() }; stored = newValue }
        }
    }

    public static func download() throws -> Data {
        var request = URLRequest(url: sourceURL, timeoutInterval: 60)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let box = Box(), done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error { box.result = .failure(RangeError.download(error.localizedDescription)) }
            else if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                box.result = .failure(RangeError.download("HTTP \(http.statusCode)"))
            } else if let data = data, data.count <= maxDownloadBytes { box.result = .success(data) }
            else { box.result = .failure(RangeError.download("invalid response")) }
            done.signal()
        }.resume()
        done.wait()
        return try box.result.get()
    }
}
