import CryptoKit
import Foundation
import ShaxKit

struct SpeedSample: Codable, Equatable, Sendable {
    static let lifetime: TimeInterval = 30 * 60
    let server: String
    let network: String
    let mbps: Double
    let observed: Bool
    var date: Date = .now

    var number: String {
        mbps < 0.1 ? "<0.1" : mbps.formatted(.number.precision(.fractionLength(mbps < 10 ? 1 : 0)))
    }

    var display: String { number + " Mbps" }

    func age(at now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return minutes < 1 ? "Just now" : "\(minutes) min ago"
    }

    func caption(at now: Date) -> String {
        guard observed else { return age(at: now) }
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return minutes < 1 ? "Observed now" : "Observed \(minutes)m ago"
    }

    func recent(_ now: Date) -> Bool {
        (0..<Self.lifetime).contains(now.timeIntervalSince(date))
    }

    /// Keep a local network fingerprint in the encrypted store. When macOS does not
    /// provide a router signature, scope the fallback to this interface and address.
    static func network(_ link: Link, signature: String?) -> String {
        let fallback = [link.router, link.address, link.mask].joined(separator: "|")
        let key = [link.service, link.interface, signature ?? fallback].joined(separator: "|")
        return Data(SHA256.hash(data: Data(key.utf8))).base64EncodedString()
    }
}

extension Preferences {
    var hasSpeeds: Bool { feeds.contains { $0.speedSamples?.isEmpty == false } }

    mutating func clearSpeeds() {
        for i in feeds.indices { feeds[i].speedSamples = nil }
    }

    func speeds(on network: String, at now: Date = .now) -> [String: SpeedSample] {
        var results = [String: SpeedSample]()
        for feed in feeds {
            for sample in feed.speedSamples ?? [] where sample.network == network && sample.recent(now) {
                results[sample.server] = sample
            }
        }
        return results
    }

    mutating func recordSpeed(_ sample: SpeedSample) {
        guard sample.mbps.isFinite, sample.mbps > 0,
              let i = feeds.firstIndex(where: { sample.server.hasPrefix($0.prefix) }),
              feeds[i].servers.contains(where: { $0.id == sample.server }) else { return }
        var history = feeds[i].speedSamples ?? []
        history.removeAll {
            sample.date.timeIntervalSince($0.date) >= SpeedSample.lifetime
                || ($0.network == sample.network && $0.server == sample.server)
        }
        history.append(sample)
        feeds[i].speedSamples = Array(history.suffix(256))
    }
}

/// Use only the download deltas of connections that stayed on the same server.
/// Idle time, a one-second burst, and a direct or previous route can't establish capacity.
struct SustainedDownload {
    private var rates: [Double] = []
    private var server: String?

    mutating func read(_ current: Totals, since last: Totals, server id: String) -> Double? {
        if server != id { server = id; rates.removeAll() }
        let interval = current.date.timeIntervalSince(last.date)
        guard (0.5...2.5).contains(interval) else { rates.removeAll(); return nil }
        var bytes = 0.0
        for (key, value) in current.proxied where value.server == id {
            guard let before = last.proxied[key], before.server == id else { continue }
            bytes += Double(max(0, value.download - before.download))
        }
        let rate = bytes * 8 / interval / 1_000_000
        guard rate >= 1 else { rates.removeAll(); return nil }
        rates.append(rate)
        if rates.count > 3 { rates.removeFirst() }
        return rates.count == 3 ? rates.min() : nil
    }
}

enum SpeedOrder: Int {
    case latency, download

    func sorted(_ groups: [LocationGroup], speeds: [String: SpeedSample]) -> [LocationGroup] {
        func ahead(_ a: Server, _ b: Server) -> Bool {
            if self == .download {
                let x = speeds[a.id]?.mbps ?? 0, y = speeds[b.id]?.mbps ?? 0
                if x != y { return x > y }
            }
            return a.latencyRank < b.latencyRank
        }
        return groups.map { LocationGroup(id: $0.id, servers: $0.servers.sorted(by: ahead)) }
            .sorted { a, b in
                guard let x = a.servers.first, let y = b.servers.first else { return !a.servers.isEmpty }
                return ahead(x, y)
            }
    }
}
