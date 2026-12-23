import Foundation

/// Finds the other host names a web page loads its parts from (style sheets, scripts, images, frames), so they can
/// be routed together with the page. Links to other sites (`<a href>`) are not parts of the page and are ignored.
public enum RelatedHosts {
    /// Host names referenced by resource tags in `html`, excluding `pageHost`, in first-seen order.
    public static func extract(fromHTML html: String, pageHost: String) -> [String] {
        let pattern = #"<(?:script|img|link|source|iframe|video|audio|embed)\b[^>]*?\b(?:src|href|srcset)\s*=\s*["'](?:https?:)?//([A-Za-z0-9.-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let page = pageHost.lowercased()
        var seen = Set<String>(), hosts: [String] = []
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range(at: 1), in: html) else { continue }
            let host = html[range].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard host.contains("."), host != page, seen.insert(host).inserted else { continue }
            hosts.append(host)
        }
        return hosts
    }
    /// Fetches https://`name`/ and returns the hosts its parts come from. The host the page finally redirected to is
    /// listed first when it differs from `name`.
    public static func discover(_ name: String, timeout: TimeInterval = 15) throws -> [String] {
        guard let url = URL(string: "https://\(name)/") else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.setValue("Mozilla/5.0 (Macintosh) NetMonitor", forHTTPHeaderField: "User-Agent")
        let done = DispatchSemaphore(value: 0)
        var outcome: Result<(Data, URLResponse), Error> = .failure(URLError(.timedOut))
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let data = data, let response = response { outcome = .success((data, response)) }
            else { outcome = .failure(error ?? URLError(.badServerResponse)) }
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + timeout + 1)
        let (data, response) = try outcome.get()
        let html = String(decoding: data.prefix(4_000_000), as: UTF8.self)
        let finalHost = response.url?.host?.lowercased() ?? name.lowercased()
        var hosts = extract(fromHTML: html, pageHost: name)
        if finalHost != name.lowercased() { hosts.removeAll { $0 == finalHost }; hosts.insert(finalHost, at: 0) }
        return hosts
    }
}
