import Darwin
import Foundation

/// HTTP/1.0 over an owner-only directory's Unix socket. No TCP control port, CORS, or tokens.
public struct Controller: Sendable {
    private let socketPath: String
    private let unavailable = Problem("Span lost contact with the proxy engine.")
    public init(socketPath: String) { self.socketPath = socketPath }

    public func request(
        _ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: Int = 3, accepting: Int? = nil
    ) throws -> [String: Any] {
        try response(path, method: method, body: body, timeout: timeout, accepting: accepting.map { [$0] } ?? []).body
    }

    /// Some endpoints signal the result of a check using HTTP status codes.
    public func response(
        _ path: String, method: String = "GET", body: [String: Any]? = nil, timeout: Int = 3, accepting: Set<Int> = []
    ) throws -> (status: Int, body: [String: Any]) {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        var yes: Int32 = 1
        var deadline = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout.size(ofValue: yes)))
        for flag in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(fd, SOL_SOCKET, flag, &deadline, socklen_t(MemoryLayout<timeval>.size))
        }
        var address = sockaddr_un()
        let bytes = socketPath.utf8CString
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw unavailable }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else { throw unavailable }
        let payload = try body.map { try JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var message = Data(
            "\(method) \(path) HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\nContent-Type: application/json\r\nContent-Length: \(payload.count)\r\n\r\n"
                .utf8)
        message.append(payload)
        try message.withUnsafeBytes { buffer in
            var offset = 0
            while offset < message.count {
                let count = send(fd, buffer.baseAddress!.advanced(by: offset), message.count - offset, 0)
                guard count > 0 else { throw unavailable }
                offset += count
            }
        }
        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 32768)
        while true {
            let count = recv(fd, &buffer, buffer.count, 0)
            if count == 0 { break }
            guard count > 0, response.count + count <= 32 * 1024 * 1024 else { throw unavailable }
            response.append(buffer, count: count)
        }
        guard let boundary = response.range(of: Data("\r\n\r\n".utf8)),
            let headers = String(data: response[..<boundary.lowerBound], encoding: .utf8),
            let code = headers.split(separator: " ").dropFirst().first.flatMap({ Int($0) })
        else { throw unavailable }
        guard (200..<300).contains(code) || accepting.contains(code) else {
            throw Problem(
                "The engine could not complete the request (HTTP \(code)). Check the server and try again.")
        }
        let data = response[boundary.upperBound...]
        if data.isEmpty { return (code, [:]) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unavailable }
        return (code, json)
    }
}
