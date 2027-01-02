import Foundation
import ShaxKit

/// Only these categories leave the engine. Raw errors can contain server names and credentials.
enum CheckFailure: String, Codable, Sendable {
    case timeout, connection, response, missing, dns

    var label: String {
        switch self {
        case .timeout: "Timeout"
        case .connection: "Failed"
        case .response: "Site error"
        case .dns: "DNS error"
        case .missing: "Missing"
        }
    }

    func message(for transport: String) -> String {
        switch self {
        case .missing:
            return "The server is missing from the running profile. Refresh the subscription."
        case .dns:
            return "Span couldn’t resolve the server name over encrypted DNS. Check the address or try another network."
        case .response:
            return "The test site replied, but Span couldn’t confirm internet access. Try another server or network."
        case .timeout, .connection:
            let reason = self == .timeout ? "The server check timed out." : "Span couldn’t complete the connection check."
            let hint = switch transport.lowercased() {
            case "hysteria2": "Check that this network allows UDP and the server’s port range."
            case "vless": "Check the server’s TLS name and the provider’s WebSocket or Reality settings."
            default: "Check the server address, port and login details."
            }
            return reason + " " + hint
        }
    }
}

enum ServerCheck: Equatable, Sendable {
    case passed(Int)
    case failed(CheckFailure)

    private static let primary = "https://www.gstatic.com/generate_204"
    static let targets = [primary, "https://cp.cloudflare.com/generate_204", primary]

    /// Probe the provider directly. This neither switches the live selector nor lets a DIRECT rule
    /// make a broken server appear to work. Retry only failures, with a different destination.
    static func run(
        _ controller: Controller, provider: String, id: String, targets: [String]
    ) async throws -> ServerCheck {
        guard let name = id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            return .failed(.missing)
        }
        let path = "/providers/proxies/\(provider)/\(name)"
        var failure = CheckFailure.timeout
        // A transient handshake failure followed by a rejected fallback merits one more try.
        // Keep retries within the same budget as two full timeouts.
        let deadline = ContinuousClock.now + .seconds(20)
        for target in targets {
            try Task.checkCancellation()
            let remaining = ContinuousClock.now.duration(to: deadline).components.seconds
            guard remaining >= 3 else { break }
            let result = try await attempt(controller, path: path, target: target, seconds: min(Int(remaining), 10))
            try Task.checkCancellation()
            switch result {
            case .passed, .failed(.missing): return result
            case .failed(.response): failure = .response
            case .failed(.connection) where failure != .response: failure = .connection
            default: break
            }
        }
        return .failed(failure)
    }

    private static func attempt(
        _ controller: Controller, path: String, target: String, seconds: Int
    ) async throws -> ServerCheck {
        guard let encoded = target.addingPercentEncoding(withAllowedCharacters: .alphanumerics) else {
            throw Problem("Invalid latency URL.")
        }
        return try await background {
            let query = "/healthcheck?timeout=\(seconds * 1000)&url=\(encoded)&expected=204"
            let answer = try controller.response(path + query, timeout: seconds + 3, accepting: [404, 503, 504])
            if answer.status == 404 { return .failed(.missing) }
            if answer.status == 504 { return .failed(.timeout) }
            guard answer.status == 200, let delay = answer.body["delay"] as? Int, delay > 0 else {
                return .failed(.connection)
            }
            // Mihomo returns a positive delay even for redirects and HTTP errors.
            // Only the per-URL history applies expected=204.
            let info = try controller.request(path)
            let extra = info["extra"] as? [String: [String: Any]]
            guard extra?[target]?["alive"] as? Bool == true else { return .failed(.response) }
            return .passed(delay)
        }
    }

    /// A cancelled check must release the UI immediately. The bounded controller request can
    /// finish off the cooperative pool without keeping a session alive or changing its selection.
    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        let stream = AsyncThrowingStream<T, Error> { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.yield(with: Result(catching: work))
                continuation.finish()
            }
        }
        for try await result in stream { return result }
        throw CancellationError()
    }
}
