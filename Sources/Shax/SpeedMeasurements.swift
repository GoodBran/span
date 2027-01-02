import Foundation
import Observation
import ShaxKit

@MainActor @Observable
final class SpeedMeasurements {
    var order = SpeedOrder.latency
    private(set) var network = UUID().uuidString
    private(set) var progress: String?
    private(set) var serverID: String?
    private(set) var message: String?
    private(set) var failedID: String?
    private var task: Task<Void, Never>?
    private var sustained = SustainedDownload()
    private var lastNetworkCheck = Date.distantPast
    private var unknown = UUID().uuidString
    var running: Bool { task != nil }

    @ObservationIgnored var download: @Sendable (Core, String) async throws -> Double = {
        try await $0.measureDownload($1)
    }
    @ObservationIgnored var check: (@Sendable (Core, [String]) async throws -> [String: ServerCheck])?

    func refreshNetwork(_ model: AppModel) {
        lastNetworkCheck = .now
        let link = model.isDemo || (model.connected && model.wholeMac) ? model.link : model.system.link()
        let key = link.map { SpeedSample.network($0, signature: model.isDemo ? "demo" : model.system.signature($0)) }
        if key != nil, network == unknown { unknown = UUID().uuidString }
        let next = key ?? unknown
        guard network != next else { return }
        network = next
        reset()
    }

    func reset() {
        cancel()
        sustained = SustainedDownload()
        message = nil
        failedID = nil
    }

    func observe(_ latest: Totals, since last: Totals, model: AppModel) {
        if latest.date.timeIntervalSince(lastNetworkCheck) > 5 { refreshNetwork(model) }
        guard !model.reconnecting, let id = model.activeServerID,
              let rate = sustained.read(latest, since: last, server: id) else { return }
        if let prior = model.prefs.speeds(on: network, at: latest.date)[id] {
            // Avoid a disk write on each tick. A slow stream says nothing about the upper limit.
            guard rate > prior.mbps * 1.15, latest.date.timeIntervalSince(prior.date) >= 60 else { return }
        }
        model.prefs.recordSpeed(SpeedSample(server: id, network: network, mbps: rate, observed: true, date: latest.date))
    }

    func cancel() { task?.cancel() }

    func actionTitle(for id: String, sample: SpeedSample?) -> String {
        if failedID == id { return "Retry" }
        return sample?.observed == false ? "Test again" : "Test speed"
    }

    func start(_ model: AppModel, servers: [Server], compare: Bool = false) {
        guard !running, !model.busy, model.hasEngine, !servers.isEmpty else { return }
        refreshNetwork(model)
        let key = network
        message = nil
        failedID = nil
        serverID = compare ? nil : servers[0].id
        progress = compare ? "Checking latency · 0/\(servers.count)" : "Testing \(servers[0].city)…"
        let interface = model.connected && model.wholeMac ? model.link?.interface : nil
        var snapshot = model.prefs
        let feeds = Set(servers.compactMap { snapshot.feed(of: $0.id)?.id })
        snapshot.feeds.removeAll { !feeds.contains($0.id) }
        task = Task {
            let engine = Core()
            defer {
                progress = nil
                serverID = nil
                task = nil
            }
            @MainActor func validate() throws {
                refreshNetwork(model)
                try Task.checkCancellation()
                guard key == network else { throw CancellationError() }
            }
            @MainActor func unchanged(_ id: String) -> Bool {
                guard let feed = model.prefs.feed(of: id), let old = snapshot.feed(of: id) else { return false }
                return feed.updated == old.updated && feed.connectionEdits == old.connectionEdits
                    && feed.servers.contains { $0.id == id }
            }
            do {
                if !model.isDemo { try await engine.prepareSpeedTest(snapshot, interface: interface) }
                try validate()
                var candidates = Array(servers.prefix(1))
                if compare {
                    let latencies: [String: ServerCheck]
                    if model.isDemo {
                        latencies = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, .passed($0.latency ?? 40)) })
                    } else if let check {
                        latencies = try await check(engine, servers.map(\.id))
                    } else {
                        latencies = try await engine.checkServers(servers.map(\.id)) { count in
                            self.progress = "Checking latency · \(count)/\(servers.count)"
                        }
                    }
                    try validate()
                    let active = Set(model.prefs.feeds.flatMap { feed -> [String] in
                        guard let old = snapshot.feeds.first(where: { $0.id == feed.id }),
                              old.updated == feed.updated, old.connectionEdits == feed.connectionEdits else { return [] }
                        return feed.servers.map(\.id)
                    })
                    let valid = latencies.filter { active.contains($0.key) }
                    model.prefs.recordChecks(valid)
                    candidates = servers.compactMap { server -> (Server, Int)? in
                        guard case .passed(let ms) = valid[server.id] else { return nil }
                        return (server, ms)
                    }.sorted { $0.1 < $1.1 }.prefix(3).map(\.0)
                    guard !candidates.isEmpty else { throw Problem("No servers passed the latency check.") }
                }
                var completed = 0
                for (index, server) in candidates.enumerated() {
                    try validate()
                    guard unchanged(server.id) else { throw Problem("Server settings changed. Test again.") }
                    serverID = server.id
                    let count = compare ? "\(index + 1)/\(candidates.count) · " : ""
                    progress = "\(count)Testing \(server.city)…"
                    do {
                        let mbps: Double
                        if model.isDemo {
                            try await Task.sleep(for: .milliseconds(950))
                            mbps = Double.random(in: 30...160)
                        } else {
                            mbps = try await download(engine, server.id)
                        }
                        try validate()
                        guard unchanged(server.id) else { throw Problem("Server settings changed. Test again.") }
                        model.prefs.recordSpeed(SpeedSample(server: server.id, network: key, mbps: mbps, observed: false))
                        completed += 1
                    } catch {
                        try Task.checkCancellation()
                        if !compare { throw error }
                    }
                }
                if compare {
                    if completed > 0 { order = .download }
                    message = "\(completed) of \(candidates.count) speed tests completed."
                }
            } catch {
                if !Task.isCancelled {
                    message = (error as? Problem)?.message ?? "Speed test failed. Try again."
                    failedID = compare ? nil : servers.first?.id
                }
            }
            if !model.isDemo { await engine.stop() }
        }
    }
}
