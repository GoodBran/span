import CryptoKit
import Foundation
import Testing

@testable import Shax
@testable import ShaxKit

private func open(_ id: String, _ source: String, _ down: Int, _ up: Int) -> [String: Any] {
    ["id": id, "download": down, "upload": up, "metadata": ["sourceIP": source, "host": "private.example"]]
}
private func snapshot(_ down: Int, _ up: Int, _ connections: [[String: Any]]) -> [String: Any] {
    ["downloadTotal": down, "uploadTotal": up, "connections": connections]
}

@Test func meterKeepsClosedConnectionsAndNothingAboutThem() throws {
    var meter = TrafficMeter(homeLAN)
    meter.read(snapshot(150, 15, [open("a", "192.168.2.31", 100, 10), open("m", "198.18.0.1", 50, 5)]))
    meter.read(snapshot(400, 40, [open("a", "192.168.2.31", 250, 25), open("b", "192.168.2.32", 100, 10), open("m", "198.18.0.1", 50, 5)]))
    // Two closed, one of them with a last part nobody saw. This Mac's own never counts as a device.
    meter.read(snapshot(700, 70, [open("b", "192.168.2.32", 300, 30)]))
    #expect(meter.report.devices.mapValues(\.amount) == ["192.168.2.31": Amount(down: 250, up: 25), "192.168.2.32": Amount(down: 300, up: 30)])
    #expect(meter.report.unmatched == Amount(down: 100, up: 10))
    // A reading that lags behind takes nothing back, and one without connections is fine.
    meter.read(snapshot(690, 69, [open("b", "192.168.2.32", 300, 30)]))
    meter.read(["connections": NSNull()])
    #expect(meter.report.unmatched == Amount(down: 100, up: 10))
    meter.identify(["192.168.2.31": "aa:00:00:00:00:01", "192.168.2.99": "aa:00:00:00:00:02"])
    #expect(meter.report.devices["192.168.2.31"]?.hardware == "aa:00:00:00:00:01" && meter.report.devices.count == 2)
    #expect(!String(decoding: try JSONEncoder().encode(meter.report), as: UTF8.self).contains("private.example"))
}

@Test func hardwareAddressesComeFromTheRightNetwork() {
    let table = """
        ? (192.168.2.31) at a4:83:e7:1:c:27 on en0 ifscope [ethernet]
        ? (192.168.2.32) at (incomplete) on en0 ifscope [ethernet]
        ? (192.168.2.33) at a4:83:e7:1:c:28 on en5 ifscope [ethernet]
        ? (192.168.2.255) at ff:ff:ff:ff:ff:ff on en0 ifscope [ethernet]
        ? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
        """
    #expect(TrafficMeter.neighbors(table, on: "en0") == ["192.168.2.31": "a4:83:e7:01:0c:27"])
    #expect(TrafficMeter.neighbors("", on: "en0").isEmpty)
}

@Test func ledgerSplitsTheTotalWithoutCountingTwice() {
    var ledger = TrafficLedger()
    ledger.add(Amount(down: 100, up: 10))
    #expect(ledger.settle(nil).amounts == [Usage.mac: Amount(down: 100, up: 10)])
    func shared(_ down: Int64, _ up: Int64, other: Int64 = 0) -> SharedTraffic {
        SharedTraffic(devices: ["192.168.2.31": .init(amount: Amount(down: down, up: up), hardware: "tv")], unmatched: Amount(down: other))
    }
    ledger.add(Amount(down: 500, up: 50))
    let first = ledger.settle(shared(300, 60, other: 20))
    // The device's part arrived ahead of ten uploaded bytes, so the next reading makes up for them.
    #expect(first.amounts == ["tv": Amount(down: 300, up: 60), Usage.other: Amount(down: 20), Usage.mac: Amount(down: 180)])
    #expect(first.addresses == ["tv": "192.168.2.31"])
    ledger.add(Amount(down: 0, up: 25))
    #expect(ledger.settle(shared(300, 60, other: 20)).amounts == [Usage.mac: Amount(up: 15)])
    // Another helper session starts over.
    ledger.restart()
    ledger.add(Amount(down: 40))
    #expect(ledger.settle(shared(40, 0)).amounts == ["tv": Amount(down: 40)])
}

@Test func historyKeepsHoursForTodayAndDaysForAMonth() throws {
    let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    func at(_ month: Int, _ day: Int, _ hour: Int) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour)))
    }
    var usage = Usage()
    // Across the night the clocks go back.
    let start = try at(10, 20, 23)
    usage.add(["tv": Amount(down: 10, up: 1), "old": Amount(down: 5)], addresses: ["tv": "192.168.2.31", "old": "192.168.2.32"], at: start, zone: zone)
    #expect(usage.slots(.today, at: start, zone: zone)[23].amount == Amount(down: 15, up: 1))
    let next = try at(10, 26, 0)
    #expect(usage.totals(.today, at: next, zone: zone).isEmpty)
    #expect(usage.slots(.today, at: next, zone: zone).allSatisfy { $0.amount == .zero })
    usage.add(["tv": Amount(down: 100)], addresses: ["tv": "192.168.2.40"], at: next, zone: zone)
    #expect(usage.totals(.now, at: next, zone: zone) == ["tv": Amount(down: 100)])
    let week = usage.slots(.week, at: next, zone: zone)
    #expect(week.count == 7 && week[0].amount == Amount(down: 15, up: 1) && week[6].amount == Amount(down: 100))
    #expect(usage.totals(.week, at: next, zone: zone)["tv"] == Amount(down: 110, up: 1))
    #expect(usage.devices["tv"] == .init(address: "192.168.2.40", last: next))
    // Thirty days with today, and then it's gone together with the devices only it knew.
    let last = try at(11, 18, 9), after = try at(11, 19, 9)
    #expect(usage.totals(.month, at: last, zone: zone)["old"] != nil)
    #expect(usage.totals(.month, at: after, zone: zone)["old"] == nil)
    usage.add([Usage.mac: Amount(up: 1), "idle": .zero], at: after, zone: zone)
    #expect(Set(usage.devices.keys) == ["tv"])
    let saved = try JSONEncoder().encode(usage)
    #expect(!String(decoding: saved, as: UTF8.self).contains("2026-10-20"))
    #expect(try JSONDecoder().decode(Usage.self, from: saved).totals(.month, at: after, zone: zone) == usage.totals(.month, at: after, zone: zone))
}

@Test @MainActor func historyIsEncryptedAndClearsWithoutLosingNames() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let vault = Vault(location: folder.appending(path: "v1.sealed"), key: SymmetricKey(size: .bits256))
    #expect(try vault.readUsage() == nil)
    var usage = Usage()
    usage.add(["tv": Amount(down: 9_000_000)], addresses: ["tv": "192.168.2.31"])
    try vault.writeUsage(usage)
    let file = folder.appending(path: "activity.sealed")
    #expect(try !Data(contentsOf: file).contains(Data("192.168.2.31".utf8)))
    #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)

    let model = AppModel(vault: vault)
    #expect(model.usage.totals(.now)["tv"] == Amount(down: 9_000_000) && model.deviceName("tv") == nil)
    model.renameDevice("tv", to: "  Bedroom TV ")
    #expect(model.deviceName("tv") == "Bedroom TV" && Device.symbol(for: "Bedroom TV") == "tv")
    #expect(model.name(of: Device(name: "Device", id: "192.168.2.31")) == "Bedroom TV")
    model.clearHistory()
    #expect(model.usage.isEmpty && !FileManager.default.fileExists(atPath: file.path) && model.problem == nil)
    #expect(try vault.read().deviceNames == ["tv": "Bedroom TV"])
    model.renameDevice("tv", to: " ")
    #expect(model.deviceName("tv") == nil && model.deviceName(Usage.mac) == "This Mac")
}

@Test @MainActor func amountsReadNaturally() {
    #expect([0, 999, 90_000, 5_840_000, 312_000_000, 10_700_000_000, 249_200_000_000].map(Rates.size)
        == ["0 B", "999 B", "90 KB", "5.8 MB", "312 MB", "10.7 GB", "249.2 GB"])
    #expect(Rates.speed(10_700_000) == "11 MB/s" && Rates.speed(0) == "0 B/s")
    #expect(ActivityView.share(1, of: 1000) == "<1%" && ActivityView.share(0, of: 0) == "0%" && ActivityView.share(1, of: 3) == "33%")
}
