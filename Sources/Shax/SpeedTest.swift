import Foundation
import Network
import ShaxKit

/// Measure the response body separately from proxy, TLS and server setup time.
/// The delegate and the cutoff run on the same serial queue. No payload is retained.
final class SpeedTest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let limit = 8_000_000
    static let duration: TimeInterval = 3
    enum Target {
        case cloudflare, ovh

        func request() throws -> URLRequest {
            let address = switch self {
            case .cloudflare: "https://speed.cloudflare.com/__down?bytes=\(limit)&r=\(UUID().uuidString)"
            case .ovh: "https://proof.ovh.net/files/10Mb.dat"
            }
            guard let url = URL(string: address) else { throw Problem("Couldn’t start the speed test.") }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if self == .ovh { request.setValue("bytes=0-\(limit - 1)", forHTTPHeaderField: "Range") }
            return request
        }

        func accepts(_ response: HTTPURLResponse) -> Bool {
            guard response.mimeType != "text/html" else { return false }
            switch self {
            case .cloudflare:
                return response.statusCode == 200
                    && (response.expectedContentLength == -1 || response.expectedContentLength == limit)
            case .ovh:
                return response.statusCode == 206 && response.expectedContentLength == limit
                    && response.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes 0-\(limit - 1)/") == true
            }
        }
    }

    private struct Refused: Error {}
    private let target: Target
    private let queue = DispatchQueue(label: "Span.speed")
    private var start: TimeInterval?
    private var bytes = 0
    private var rejected: Error?
    private let result: AsyncThrowingStream<Double, Error>.Continuation

    private init(_ target: Target, _ result: AsyncThrowingStream<Double, Error>.Continuation) {
        self.target = target
        self.result = result
    }

    static func measure(port: Int) async throws -> Double {
        guard let number = UInt16(exactly: port), number > 0, let port = NWEndpoint.Port(rawValue: number) else {
            throw Problem("Couldn’t start the speed test.")
        }
        let config = URLSessionConfiguration.ephemeral
        var proxy = ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: port))
        proxy.allowFailover = false
        config.proxyConfigurations = [proxy]
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 22
        // Some exits get a challenge instead of a download. Only switch sites before
        // accepting any test bytes, so a retry can't double the download allowance.
        do { return try await measure(.cloudflare, config: config) }
        catch is Refused { return try await measure(.ovh, config: config) }
    }

    private static func measure(_ target: Target, config: URLSessionConfiguration) async throws -> Double {
        try Task.checkCancellation()
        let request = try target.request()
        let (stream, continuation) = AsyncThrowingStream<Double, Error>.makeStream()
        let meter = SpeedTest(target, continuation)
        let callbacks = OperationQueue()
        callbacks.maxConcurrentOperationCount = 1
        callbacks.underlyingQueue = meter.queue
        let session = URLSession(configuration: config, delegate: meter, delegateQueue: callbacks)
        defer { session.invalidateAndCancel() }
        session.dataTask(with: request).resume()
        for try await value in stream {
            try Task.checkCancellation()
            return value
        }
        throw CancellationError()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        guard let http, target.accepts(http) else {
            let status = http?.statusCode ?? 0
            if target == .cloudflare {
                rejected = Refused()
            } else {
                rejected = Problem(status >= 400 ? "Speed test site returned HTTP \(status)." : "Unexpected test download.")
            }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        if start == nil {
            start = ProcessInfo.processInfo.systemUptime
            queue.asyncAfter(deadline: .now() + Self.duration) { [weak self, weak dataTask] in
                guard let self, let dataTask else { return }
                finish(dataTask, elapsed: Self.duration)
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - (start ?? 0)
        if elapsed < Self.duration { bytes += min(data.count, Self.limit - bytes) }
        if bytes == Self.limit || elapsed >= Self.duration { finish(dataTask, elapsed: min(elapsed, Self.duration)) }
    }

    private func finish(_ task: URLSessionTask, elapsed: TimeInterval) {
        guard bytes > 0, elapsed > 0 else { return }
        result.yield(Double(bytes) * 8 / elapsed / 1_000_000)
        result.finish()
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let message = switch (error as? URLError)?.code {
        case .timedOut: "Speed test timed out. Try again."
        case .cannotConnectToHost, .cannotFindHost: "Couldn’t reach the speed test site."
        case .secureConnectionFailed: "Couldn’t open a secure connection to the test site."
        default: "Download interrupted. Try the speed test again."
        }
        result.finish(throwing: rejected ?? Problem(message))
    }
}

extension Core {
    /// A short-lived engine with one selector and no user rules. Neither selection changes
    /// nor test bytes touch the live engine. Reuse this listener for a sequential comparison.
    func prepareSpeedTest(_ prefs: Preferences, interface: String?) async throws {
        var test = prefs
        test.policy = .all
        _ = try await launch(test, interface: interface)
        for _ in 0..<12 {
            let candidate = Int.random(in: 49152...65535)
            guard Loopback.canBind(candidate) else { continue }
            try await listen(port: candidate)
            return
        }
        throw Problem("No local port is available for the speed test.")
    }

    func measureDownload(_ id: String) async throws -> Double {
        try select(id)
        return try await SpeedTest.measure(port: port)
    }
}
