import Foundation
import ShaxKit
import Testing

@testable import Shax

@Test func portHoppingIsConfinedToTheEngineCopy() throws {
    let reality = "vless://id@test.example:443?security=reality&pbk=key&sid=abcd&flow=xtls-rprx-vision&fp=ios#Vision"
    let ws = "vless://id@test.example:443?type=ws&security=tls&host=host.example&path=%2Ftest%3Fa%3Db#WS"
    let link = "hysteria2://pa%40ss@[::1]:4300/?pinSHA256=pin&mport=4200-4400%2C4443&sni=test.example#HY"
    let translated = link.replacing("]:4300/", with: "]:4200-4400,4443/")
    let text = [reality, link, ws].joined(separator: "\r\n")
    for payload in [Data(text.utf8), Data(text.utf8).base64EncodedData(), Data(Base64.url(text).utf8)] {
        let file = try Subscription.enginePayload(payload)
        #expect(String(decoding: file, as: UTF8.self) == text.replacing(link, with: translated))
        #expect(try Subscription.enginePayload(file) == file)
        let profile = try Profile(payload)
        #expect(profile.values["HY"]?[.port] == "4300")
        let changed = try #require(try profile.replacing(["HY": [.password: "new"]]))
        #expect(String(decoding: try Subscription.enginePayload(changed.file), as: UTF8.self).contains("new@[::1]:4200-4400,4443/"))
        let manual = try #require(try profile.replacing(["HY": [.port: "8443"]]))
        let manualText = String(decoding: try Subscription.enginePayload(manual.file), as: UTF8.self)
        #expect(manualText.contains("]:8443/") && !manualText.contains("mport="))
    }
    let alias = "hy2://token@host.example?mport=4400-4401#A"
    #expect(try Subscription.enginePayload(Data(alias.utf8)) == Data(alias.replacing("?", with: ":4400-4401?").utf8))
    for bad in ["0", "1-65536", "10-1", "-1", "1--2", "22,,33", "1%0Aother", "", "1+1", "1-2%2F3"] {
        let input = Data("hy2://token@host.example:443?mport=\(bad)#A".utf8)
        #expect(try Subscription.enginePayload(input) == input)
    }
    for unchanged in [ws, reality, "hy2://token@host.example:443-544?mport=7-9#A",
                      "hy2://token@host.example:443#Name?mport=1-2",
                      "proxies:\n- {name: example, type: hysteria2, server: test.example, password: 'mport=1-3', port: 443}"] {
        #expect(try Subscription.enginePayload(Data(unchanged.utf8)) == Data(unchanged.utf8))
    }
}

@Test func wholeMacUsesThePhysicalInterfaceForBothProvidersAndDNS() throws {
    var prefs = samplePrefs()
    let feed = prefs.feeds[0]
    let edited = [feed.id: Core.Edited(file: Data(), names: ["Tokyo"])]
    let data = try Core.configuration(prefs, interface: homeLAN.interface, edited: edited)
    let config = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(config["interface-name"] as? String == homeLAN.interface)
    #expect(config["tcp-concurrent"] as? Bool == true)
    let dns = try #require(config["dns"] as? [String: Any])
    let expected = ["https://1.1.1.1/dns-query#en0", "https://8.8.8.8/dns-query#en0"]
    #expect(dns["nameserver"] as? [String] == expected)
    #expect(dns["proxy-server-nameserver"] as? [String] == expected)
    let request = NetworkRequest(id: UUID(), appPID: 10, corePID: 11, port: 17890, link: homeLAN)
    let bridge = try #require(JSONSerialization.jsonObject(with: request.bridgeConfiguration()) as? [String: Any])
    #expect((bridge["dns"] as? [String: Any])?["nameserver"] as? [String] == expected)
    let providers = try #require(config["proxy-providers"] as? [String: [String: Any]])
    #expect(providers[feed.provider + "e"] != nil)
    for provider in providers.values {
        #expect((provider["override"] as? [String: String])?["interface-name"] == homeLAN.interface)
    }
    prefs.wholeMac = false
    let local = try #require(JSONSerialization.jsonObject(with: Core.configuration(prefs)) as? [String: Any])
    #expect(local["dns"] == nil && local["interface-name"] == nil)
}

@Test(.enabled(if: EngineLocation.binary != nil))
@MainActor func failedServerDoesNotConnectOrReplaceALiveServer() async throws {
    let good = try FixtureServer(marker: "204"), bad = try FixtureServer(marker: "login page")
    defer { good.stop(); bad.stop() }
    let payload = """
    proxies:
    - {name: "Good / 50% + # 🇯🇵", type: http, server: 127.0.0.1, port: \(good.port)}
    - {name: "Other", type: http, server: 127.0.0.1, port: \(bad.port)}
    """
    let feed = try await Importer.parse(Subscription(name: "Test", payload: Data(payload.utf8)))
    var prefs = Preferences()
    prefs.feeds = [feed]
    prefs.wholeMac = false
    prefs.port = try freePort()
    let model = AppModel(settings: prefs)
    defer { model.shutdown() }
    let target = "http://127.0.0.1:\(good.port)/"
    model.checkServer = { try await $0.check($1, targets: [target]) }
    func settle() async throws {
        for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(30)) }
        try #require(!model.busy)
    }
    let first = feed.servers[0].id, second = feed.servers[1].id
    model.connect(to: second)
    try await settle()
    #expect(!model.connected && model.core == nil && model.prefs.resume == nil)
    #expect(!Loopback.socksHandshake(prefs.port))
    #expect(model.problem == CheckFailure.response.message(for: "HTTP"))
    model.problem = nil
    model.connect(to: first)
    try await settle()
    try #require(model.connected && model.activeServerID == first)
    model.pick(second)
    try await settle()
    #expect(model.connected && model.selected?.id == first && model.prefs.preferredID == first)
    #expect(model.servers[1].checkFailure == .response && model.problem != nil)
    let engine = try #require(model.core)
    let controller = Controller(socketPath: engine.lifetime.directory.appending(path: "api.sock").path)
    #expect(try controller.request("/proxies/Shax")["now"] as? String == first)
    model.problem = nil
    model.save(ServerEdit(connection: [.port: String(bad.port)]), region: "JP", for: first)
    for _ in 0..<150 where model.problem == nil { try await Task.sleep(for: .milliseconds(30)) }
    #expect(model.problem?.contains("earlier version") == true)
    #expect(model.connected && model.activeServerID == first && Loopback.socksHandshake(prefs.port))
    let restored = try await engine.check(first, targets: [target])
    if case .failed(let reason) = restored { Issue.record("Previous server was not restored: \(reason)") }
    model.setConnected(false)
    try await settle()
}

@Test(.enabled(if: EngineLocation.binary != nil))
@MainActor func cancellingDuringVerificationClosesTheListener() async throws {
    let upstream = try FixtureServer(marker: "204", delay: 2)
    defer { upstream.stop() }
    let yaml = """
    proxies:
    - {name: "Slow", type: http, server: 127.0.0.1, port: \(upstream.port)}
    """
    var prefs = Preferences()
    prefs.feeds = [try await Importer.parse(Subscription(name: "Test", payload: Data(yaml.utf8)))]
    prefs.wholeMac = false
    prefs.port = try freePort()
    let model = AppModel(settings: prefs)
    defer { model.shutdown() }
    model.checkServer = { try await $0.check($1, targets: ["http://127.0.0.1:\(upstream.port)/"]) }
    model.setConnected(true)
    for _ in 0..<200 where model.operation != "Checking server…" { try await Task.sleep(for: .milliseconds(20)) }
    try #require(model.connecting && !model.connected && Loopback.socksHandshake(prefs.port))
    model.cancelConnecting()
    for _ in 0..<200 where model.busy { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!model.busy && model.core == nil && model.problem == nil)
    #expect(!model.connected && !Loopback.socksHandshake(prefs.port))
    #expect(model.selected?.latency == nil && model.prefs.resume == nil)
}

@Test func checkResultsOnlyChangeTheTestedServers() throws {
    var prefs = samplePrefs()
    let a = prefs.servers[0], b = prefs.servers[1]
    prefs.recordChecks([a.id: .failed(.dns)])
    let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(prefs))
    #expect(saved.servers[0].delayText == "DNS error" && saved.servers[1] == b)
    #expect(saved.servers[0].checkHint?.contains("encrypted DNS") == true)
    prefs.recordChecks([a.id: .passed(125)])
    #expect(prefs.servers[0].delayText == "125 ms" && prefs.servers[0].checkHint == nil)
    #expect(CheckFailure.connection.message(for: "VLESS").contains("WebSocket"))
    #expect(CheckFailure.timeout.message(for: "Hysteria2").contains("UDP"))
}
