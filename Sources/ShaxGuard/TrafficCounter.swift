import Foundation
import ShaxKit

/// Follows one shared session. Without an answer from the engine it repeats the last totals.
final class TrafficCounter: @unchecked Sendable {
    private let lock = NSLock()
    private let engine: Controller
    private let interface: String
    private var meter: TrafficMeter
    private var known = 0
    private var looked = Date.distantPast

    init(_ request: NetworkRequest) {
        engine = Controller(socketPath: request.root.appending(path: NetworkRequest.controlSocket).path)
        interface = request.link.interface
        meter = TrafficMeter(request.link)
    }

    func read() -> SharedTraffic {
        lock.withLock {
            guard let snapshot = try? engine.request("/connections", timeout: 1) else { return meter.report }
            meter.read(snapshot)
            let count = meter.report.devices.count
            // Right away for a new device, and now and then in case the router gave its address to another one.
            if count > 0, Date.now.timeIntervalSince(looked) > (count == known ? 60 : 2) {
                (known, looked) = (count, .now)
                if let table = try? run("/usr/sbin/arp", ["-an"]) {
                    meter.identify(TrafficMeter.neighbors(table, on: interface))
                }
            }
            return meter.report
        }
    }
}
