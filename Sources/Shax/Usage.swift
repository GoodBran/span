import Foundation
import ShaxKit

/// How much this Mac and the devices it shares with have used. Hours are kept for today only, days for 30 days.
struct Usage: Codable, Sendable {
    enum Period: String, CaseIterable, Identifiable {
        case now = "Now", today = "Today", week = "7 days", month = "30 days"
        var id: Self { self }
        var days: Int {
            switch self {
            case .now, .today: 1
            case .week: 7
            case .month: Usage.kept
            }
        }
    }
    struct Seen: Codable, Equatable, Sendable { var address: String, last: Date }
    struct Slot: Identifiable, Equatable { let id: Int, date: Date, amount: Amount }

    static let kept = 30
    /// Everything that isn't another device's.
    static let mac = "mac"
    /// Connections that closed before Span could see whose they were.
    static let other = "other"

    private var days = [String: [String: Amount]]()
    private var hours = [Int: [String: Amount]]()
    private var today = ""
    private(set) var devices = [String: Seen]()
    var isEmpty: Bool { days.isEmpty }

    private static func calendar(_ zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }
    private static func name(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
    /// Midnight of the last `count` days, today last.
    private static func dates(_ count: Int, _ now: Date, _ calendar: Calendar) -> [Date] {
        let start = calendar.startOfDay(for: now)
        return (0..<count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: start) }
    }

    mutating func add(
        _ amounts: [String: Amount], addresses: [String: String] = [:], at now: Date = .now, zone: TimeZone = .current
    ) {
        let amounts = amounts.filter { $0.value.total > 0 }
        guard !amounts.isEmpty else { return }
        let calendar = Self.calendar(zone)
        let day = Self.name(now, calendar)
        if day != today {
            today = day
            hours = [:]
            let recent = Set(Self.dates(Self.kept, now, calendar).map { Self.name($0, calendar) })
            days = days.filter { recent.contains($0.key) }
            let present = Set(days.values.flatMap(\.keys))
            devices = devices.filter { present.contains($0.key) }
        }
        let hour = calendar.component(.hour, from: now)
        for (key, amount) in amounts {
            days[day, default: [:]][key, default: .zero] += amount
            hours[hour, default: [:]][key, default: .zero] += amount
            if let address = addresses[key] { devices[key] = Seen(address: address, last: now) }
        }
    }

    /// Totals by device. "Now" lists whatever was active today.
    func totals(_ period: Period, at now: Date = .now, zone: TimeZone = .current) -> [String: Amount] {
        let calendar = Self.calendar(zone)
        var result = [String: Amount]()
        for date in Self.dates(period.days, now, calendar) {
            result.merge(days[Self.name(date, calendar)] ?? [:], uniquingKeysWith: +)
        }
        return result
    }

    /// One slot for each hour of today, or for each day.
    func slots(_ period: Period, at now: Date = .now, zone: TimeZone = .current) -> [Slot] {
        let calendar = Self.calendar(zone)
        func sum(_ parts: [String: Amount]?) -> Amount { (parts ?? [:]).values.reduce(.zero, +) }
        if period.days == 1 {
            let start = calendar.startOfDay(for: now), current = today == Self.name(now, calendar)
            return (0..<24).map { hour in
                let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start) ?? start
                return Slot(id: hour, date: date, amount: current ? sum(hours[hour]) : .zero)
            }
        }
        return Self.dates(period.days, now, calendar).enumerated().map { index, date in
            Slot(id: index, date: date, amount: sum(days[Self.name(date, calendar)]))
        }
    }
}

/// Splits this Mac's total between itself and the devices it shares with.
///
/// The app's engine knows the whole amount, and the helper knows each device's part. The two are read a moment
/// apart, so what doesn't fit yet waits for the next reading instead of being counted twice.
struct TrafficLedger {
    private var balance = Amount.zero
    private var seen = SharedTraffic()

    /// Everything so far, with nobody to credit it to.
    var unknown: SharedTraffic { SharedTraffic(devices: seen.devices, unmatched: seen.unmatched + balance.positive) }

    /// A new helper session counts from zero.
    mutating func restart() { seen = SharedTraffic() }
    mutating func add(_ amount: Amount) { balance += amount.positive }

    /// What each one used since the last time. Addresses are for the devices only.
    mutating func settle(_ shared: SharedTraffic?) -> (amounts: [String: Amount], addresses: [String: String]) {
        var amounts = [String: Amount](), addresses = [String: String]()
        if let shared {
            for (address, device) in shared.devices {
                let used = (device.amount - (seen.devices[address]?.amount ?? .zero)).positive
                guard used != .zero else { continue }
                let key = device.hardware ?? address
                amounts[key, default: .zero] += used
                addresses[key] = address
                balance = balance - used
            }
            let missed = (shared.unmatched - seen.unmatched).positive
            if missed != .zero { amounts[Usage.other] = missed }
            balance = balance - missed
            seen = shared
        }
        let own = balance.positive
        if own != .zero { amounts[Usage.mac] = own }
        balance = balance - own
        return (amounts, addresses)
    }
}

extension AppModel {
    /// Devices that used the connection in the last few minutes.
    func activeDevices(at now: Date = .now) -> Int {
        guard sharing else { return 0 }
        return usage.devices.values.count { now.timeIntervalSince($0.last) < 300 }
    }
    var sharedRates: Rates {
        let devices = liveRates.filter { $0.key != Usage.mac && $0.key != Usage.other }.values
        return Rates(down: devices.reduce(0) { $0 + $1.down }, up: devices.reduce(0) { $0 + $1.up })
    }

    /// The name someone chose, or the one on the list of allowed devices.
    func deviceName(_ key: String) -> String? {
        if key == Usage.mac { return "This Mac" }
        if let name = prefs.deviceNames?[key] { return name }
        guard prefs.deviceNetwork == link, let address = usage.devices[key]?.address else { return nil }
        return prefs.devices.first { $0.id == address }?.name
    }
    /// The same name for a device on the list of allowed ones.
    func name(of device: Device) -> String {
        let key = usage.devices.filter { $0.value.address == device.id }.max { $0.value.last < $1.value.last }?.key
        return key.flatMap { prefs.deviceNames?[$0] } ?? device.name
    }
    /// An empty name brings back the device's own.
    func renameDevice(_ key: String, to text: String) {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        var names = prefs.deviceNames ?? [:]
        names[key] = name.isEmpty ? nil : name
        prefs.deviceNames = names
    }
}
