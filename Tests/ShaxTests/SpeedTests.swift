import Foundation
import ShaxKit
import Testing

@testable import Shax

@Test func speedRequestsAreBoundedAndRejectChallengePages() throws {
    let first = try SpeedTest.Target.cloudflare.request()
    let fallback = try SpeedTest.Target.ovh.request()
    #expect(first.url?.query?.contains("bytes=8000000") == true)
    #expect(fallback.value(forHTTPHeaderField: "Range") == "bytes=0-7999999")
    #expect(first.value(forHTTPHeaderField: "Accept-Encoding") == "identity")
    let url = try #require(first.url)
    func response(_ status: Int, _ headers: [String: String]) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
    }
    let length = ["Content-Length": "8000000"]
    let range = ["Content-Length": "8000000", "Content-Range": "bytes 0-7999999/10485760"]
    #expect(try SpeedTest.Target.cloudflare.accepts(response(200, length)))
    #expect(try !SpeedTest.Target.cloudflare.accepts(response(403, [:])))
    #expect(try !SpeedTest.Target.cloudflare.accepts(response(200, ["Content-Type": "text/html"])))
    #expect(try !SpeedTest.Target.cloudflare.accepts(response(200, ["Content-Length": "100"])))
    #expect(try SpeedTest.Target.ovh.accepts(response(206, range)))
    #expect(try !SpeedTest.Target.ovh.accepts(response(200, ["Content-Length": "10485760"])))
    #expect(try !SpeedTest.Target.ovh.accepts(response(206, length)))
}

@Test func speedSamplesFollowTheNetworkAndConnection() throws {
    var prefs = samplePrefs()
    let id = prefs.servers[0].id, now = Date.now
    let home = SpeedSample.network(homeLAN, signature: "router1")
    let away = SpeedSample.network(homeLAN, signature: "router2")
    #expect(home != away && !home.contains("router1"))
    let sample = SpeedSample(server: id, network: home, mbps: 82, observed: false, date: now)
    prefs.recordSpeed(sample)
    prefs.recordSpeed(SpeedSample(server: id, network: away, mbps: 27, observed: true, date: now))
    prefs.recordSpeed(SpeedSample(server: id, network: home, mbps: .infinity, observed: false))
    let data = try JSONEncoder().encode(prefs)
    prefs = try JSONDecoder().decode(Preferences.self, from: data)
    #expect(prefs.speeds(on: home, at: now.addingTimeInterval(1799))[id]?.mbps == 82)
    #expect(prefs.speeds(on: away)[id]?.mbps == 27)
    #expect(prefs.speeds(on: home, at: now.addingTimeInterval(1801)).isEmpty)
    #expect(prefs.speeds(on: home, at: now.addingTimeInterval(-1)).isEmpty)
    prefs.setEdit(ServerEdit(name: "Renamed"), region: "JP", for: id)
    #expect(prefs.speeds(on: home)[id]?.mbps == 82)
    prefs.setEdit(ServerEdit(connection: [.port: "3210"]), region: "JP", for: id)
    #expect(prefs.speeds(on: home).isEmpty && prefs.speeds(on: away).isEmpty)
    prefs.recordSpeed(sample)
    prefs.setRemoved(id, true)
    prefs.setRemoved(id, false)
    #expect(prefs.speeds(on: home).isEmpty)
}

@Test @MainActor func speedLabelsKeepUnitsAndDistinguishObservedRates() {
    let start = Date.now
    let estimated = SpeedSample(server: "A", network: "test", mbps: 120, observed: false, date: start)
    let observed = SpeedSample(server: "A", network: "test", mbps: 0.04, observed: true, date: start)
    #expect(estimated.display == "\(estimated.number) Mbps")
    #expect(estimated.caption(at: start) == "Just now")
    #expect(observed.display == "<0.1 Mbps")
    #expect(observed.caption(at: start.addingTimeInterval(120)) == "Observed 2m ago")
    #expect(SpeedMeasurements().actionTitle(for: "A", sample: observed) == "Test speed")
}

@Test func speedSortRanksLocationsAndServersWithoutMixingTheirStats() {
    let a = Server(id: "A", city: "Tokyo", transport: "VLESS", latency: 90)
    let b = Server(id: "B", city: "Osaka", transport: "VLESS", latency: 50)
    let c = Server(id: "C", city: "London", transport: "Hysteria2", latency: 20)
    let d = Server(id: "D", city: "Paris", transport: "VLESS", latency: 0)
    let groups = [LocationGroup(id: "FR", servers: [d]), LocationGroup(id: "JP", servers: [a,b]),
                  LocationGroup(id: "GB", servers: [c])]
    let speeds = ["A": SpeedSample(server: "A", network: "test", mbps: 95, observed: true),
                  "C": SpeedSample(server: "C", network: "test", mbps: 56, observed: false)]
    let fast = SpeedOrder.download.sorted(groups, speeds: speeds)
    let low = SpeedOrder.latency.sorted(groups, speeds: speeds)
    #expect(fast.flatMap(\.servers).map(\.id) == ["A", "B", "C", "D"])
    #expect(low.flatMap(\.servers).map(\.id) == ["C", "B", "A", "D"])
}

@Test func speedObservationIgnoresOtherRoutesAndShortBursts() {
    let start = Date.now
    func tick(_ i: Int, _ mb: Int64, _ server: String = "active") -> Totals {
        Totals(down: Int64(i) * 99_000_000, up: 0, date: start.addingTimeInterval(Double(i)),
               proxied: ["new": (server, mb * 1_000_000), "old": ("previous", Int64(i) * 50_000_000)])
    }
    var meter = SustainedDownload()
    let samples = [tick(0,0,"previous"), tick(1,8), tick(2,9), tick(3,9), tick(4,11), tick(5,15)]
    for (a,b) in zip(samples, samples.dropFirst()) {
        #expect(meter.read(b, since: a, server: "active") == nil)
    }
    #expect(meter.read(tick(6,18), since: tick(5,15), server: "active") == 16)
    #expect(meter.read(tick(7,22), since: tick(6,18), server: "previous") == nil)
    #expect(meter.read(tick(8,23), since: tick(7,22), server: "active") == nil)
    #expect(meter.read(tick(50,500), since: tick(8,23), server: "active") == nil)
}

private actor DownloadLog {
    var calls = [String]()
    var running = 0
    var peak = 0

    func record(_ id: String, failing: String) async throws -> Double {
        calls.append(id)
        running += 1
        peak = max(peak, running)
        defer { running -= 1 }
        try await Task.sleep(for: .milliseconds(30))
        if id == failing { throw Problem("Unavailable") }
        return Double(calls.count * 10)
    }
}

@Test(.enabled(if: EngineLocation.binary != nil))
func speedListenerIgnoresDirectRulesAndClosesAfterTesting() async throws {
    let endpoint = try FixtureServer(marker: "direct"), upstream = try FixtureServer(marker: "selected")
    defer { endpoint.stop(); upstream.stop() }
    let data = "proxies:\n- {name: Local, type: http, server: 127.0.0.1, port: \(upstream.port)}"
    let feed = try await Importer.parse(Subscription(name: "Test", payload: Data(data.utf8)))
    var prefs = Preferences()
    prefs.feeds = [feed]
    prefs.policy = .rules
    prefs.defaultPath = .direct
    let engine = Core()
    defer { engine.lifetime.end() }
    try await engine.prepareSpeedTest(prefs, interface: nil)
    try await engine.select(feed.servers[0].id)
    let port = await engine.port
    #expect(try requestVia(port, url: "http://127.0.0.1:\(endpoint.port)/") == "selected")
    await engine.stop()
    #expect(!Loopback.socksHandshake(port))
}

@Test(.enabled(if: EngineLocation.binary != nil))
@MainActor func speedComparisonUsesTheThreeQuickestRespondersAndCanStop() async throws {
    let lines = (0..<5).map { "- {name: Node\($0), type: http, server: 127.0.0.1, port: 9}" }
    let feed = try await Importer.parse(Subscription(
        name: "Test", payload: Data((["proxies:"] + lines).joined(separator: "\n").utf8)))
    var prefs = Preferences()
    prefs.feeds = [feed]
    prefs.wholeMac = false
    let model = AppModel(settings: prefs)
    defer { model.shutdown() }
    model.system.link = { homeLAN }
    model.system.signature = { _ in "home" }
    let ids = model.servers.map(\.id)
    let original = model.selected?.id
    let log = DownloadLog()
    model.speed.check = { _, tested in
        #expect(tested == ids)
        return [ids[0]: .failed(.timeout), ids[1]: .passed(90), ids[2]: .passed(13),
                ids[3]: .passed(3), ids[4]: .passed(45)]
    }
    model.speed.download = { _, id in try await log.record(id, failing: ids[2]) }
    func waitForTest() async throws {
        for _ in 0..<300 where model.speed.running { try await Task.sleep(for: .milliseconds(30)) }
        try #require(!model.speed.running)
    }
    model.speed.start(model, servers: model.servers, compare: true)
    model.speed.start(model, servers: model.servers)
    try await waitForTest()
    #expect(await log.calls == [ids[3], ids[2], ids[4]])
    #expect(await log.peak == 1)
    #expect(model.speed.order == .download && model.selected?.id == original && model.core == nil)
    #expect(model.servers[0].checkFailure == .timeout)
    let speeds = model.prefs.speeds(on: model.speed.network)
    #expect(speeds.count == 2 && speeds[ids[4]]?.mbps == 30 && speeds[ids[3]]?.mbps == 10)
    #expect(model.speed.actionTitle(for: ids[4], sample: speeds[ids[4]]) == "Test again")
    #expect(model.speed.actionTitle(for: ids[1], sample: nil) == "Test speed")

    model.speed.start(model, servers: [model.servers[2]])
    try await waitForTest()
    #expect(model.speed.failedID == ids[2] && model.speed.message == "Unavailable")
    #expect(model.speed.actionTitle(for: ids[2], sample: nil) == "Retry")
    model.speed.download = { _, _ in
        try await Task.sleep(for: .seconds(25))
        return 888
    }
    model.speed.start(model, servers: [model.servers[1]])
    try await Task.sleep(for: .milliseconds(350))
    model.speed.cancel()
    try await waitForTest()
    #expect(model.speed.message == nil && model.prefs.speeds(on: model.speed.network) == speeds)
    model.system.signature = { _ in "away" }
    model.speed.refreshNetwork(model)
    #expect(model.prefs.speeds(on: model.speed.network).isEmpty)
    model.clearHistory()
    #expect(model.prefs.feeds[0].speedSamples == nil)
}
