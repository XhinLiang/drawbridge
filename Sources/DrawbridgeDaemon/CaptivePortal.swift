import Foundation

enum CaptiveProbeResult: Equatable { case open, portal, noNetwork }

enum CaptivePortal {
    /// Pure classifier for a hotspot-detect probe response.
    static func classify(httpStatus: Int?, body: String?) -> CaptiveProbeResult {
        guard let status = httpStatus else { return .noNetwork }
        if status == 200, let b = body, b.contains("Success") { return .open }
        return .portal
    }

    /// Synchronously probe Apple's hotspot-detect endpoint.
    static func probe(timeout: TimeInterval = 3) -> CaptiveProbeResult {
        let url = URL(string: "http://captive.apple.com/hotspot-detect.html")!
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue("CaptiveNetworkSupport", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var result: CaptiveProbeResult = .noNetwork
        let cfg = URLSessionConfiguration.ephemeral
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        let task = URLSession(configuration: cfg).dataTask(with: req) { data, resp, _ in
            let status = (resp as? HTTPURLResponse)?.statusCode
            let body = data.flatMap { String(data: $0, encoding: .utf8) }
            result = classify(httpStatus: status, body: body)
            sem.signal()
        }
        task.resume()
        if sem.wait(timeout: .now() + timeout + 1) == .timedOut { return .noNetwork }
        return result
    }
}
