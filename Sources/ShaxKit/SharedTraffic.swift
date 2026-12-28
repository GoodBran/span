import Foundation

/// Bytes in each direction.
public struct Amount: Codable, Equatable, Sendable {
    public var down, up: Int64
    public init(down: Int64 = 0, up: Int64 = 0) {
        self.down = down
        self.up = up
    }
    public static let zero = Amount()
    public var total: Int64 { down + up }
    public static func + (a: Amount, b: Amount) -> Amount { Amount(down: a.down + b.down, up: a.up + b.up) }
    public static func - (a: Amount, b: Amount) -> Amount { Amount(down: a.down - b.down, up: a.up - b.up) }
    public static func += (a: inout Amount, b: Amount) { a = a + b }
    /// Leaves out a direction that went backwards.
    public var positive: Amount { Amount(down: max(0, down), up: max(0, up)) }
}

/// Totals since the session began. It says how much each device used, and never where it went.
public struct SharedTraffic: Codable, Equatable, Sendable {
    public struct Device: Codable, Equatable, Sendable {
        public var amount: Amount
        /// The device's hardware address, when macOS tells. It stays the same when the IP address changes.
        public var hardware: String?
        public init(amount: Amount = .zero, hardware: String? = nil) {
            self.amount = amount
            self.hardware = hardware
        }
    }
    /// By IPv4 address.
    public var devices: [String: Device]
    /// Passed through, but over before anyone could see whose it was.
    public var unmatched: Amount
    public init(devices: [String: Device] = [:], unmatched: Amount = .zero) {
        self.devices = devices
        self.unmatched = unmatched
    }
}

/// Adds up what the engine says about its open connections, which it forgets once they close.
public struct TrafficMeter: Sendable {
    private let link: Link
    private var open = [String: Amount]()
    private var matched = Amount.zero
    public private(set) var report = SharedTraffic()
    public init(_ link: Link) { self.link = link }

    public mutating func read(_ snapshot: [String: Any]) {
        func amount(_ values: [String: Any], _ down: String, _ up: String) -> Amount {
            Amount(
                down: (values[down] as? NSNumber)?.int64Value ?? 0, up: (values[up] as? NSNumber)?.int64Value ?? 0)
        }
        var current = [String: Amount]()
        for connection in snapshot["connections"] as? [[String: Any]] ?? [] {
            guard let id = connection["id"] as? String,
                let source = (connection["metadata"] as? [String: Any])?["sourceIP"] as? String
            else { continue }
            let now = amount(connection, "download", "upload")
            current[id] = now
            let added = (now - (open[id] ?? .zero)).positive
            matched += added
            // Everything else that comes through here is this Mac's own.
            if added != .zero, link.accepts(source) { report.devices[source, default: .init()].amount += added }
        }
        open = current
        let missed = amount(snapshot, "downloadTotal", "uploadTotal") - matched
        report.unmatched = Amount(
            down: max(report.unmatched.down, missed.down), up: max(report.unmatched.up, missed.up))
    }

    public mutating func identify(_ hardware: [String: String]) {
        for (address, value) in hardware where report.devices[address] != nil {
            report.devices[address]?.hardware = value
        }
    }

    /// Reads the output of `arp -an` for one interface.
    public static func neighbors(_ table: String, on interface: String) -> [String: String] {
        var found = [String: String]()
        for line in table.split(separator: "\n") {
            guard let match = line.firstMatch(of: /\(([0-9.]+)\) at ([0-9a-fA-F:]+) on (\S+)/), match.3 == interface
            else { continue }
            let parts = match.2.split(separator: ":").compactMap { UInt8($0, radix: 16) }
            guard parts.count == 6, parts.contains(where: { $0 != 0 }), parts[0] & 1 == 0 else { continue }
            found[String(match.1)] = parts.map { String(format: "%02x", $0) }.joined(separator: ":")
        }
        return found
    }
}
