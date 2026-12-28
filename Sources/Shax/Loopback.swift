import Darwin
import Foundation

enum Loopback {
    static func canBind(_ port: Int) -> Bool {
        guard (1024...65535).contains(port) else { return false }
        for kind in [SOCK_STREAM, SOCK_DGRAM] {
            let fd = socket(AF_INET, kind, 0)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            if kind == SOCK_STREAM {
                var yes: Int32 = 1
                setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, 4)
            }
            var address = endpoint(port)
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if result != 0 { return false }
        }
        return true
    }

    private static func endpoint(_ port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = UInt16(port).bigEndian
        return address
    }

    static func socksHandshake(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var yes: Int32 = 1
        var deadline = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, 4)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &deadline, socklen_t(MemoryLayout<timeval>.size))
        var address = endpoint(port)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { return false }
        let greeting: [UInt8] = [5, 1, 0]
        var reply = [UInt8](repeating: 0, count: 2)
        return send(fd, greeting, greeting.count, 0) == 3 && recv(fd, &reply, 2, MSG_WAITALL) == 2
            && reply == [5, 0]
    }
}
