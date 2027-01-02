import Charts
import ShaxKit
import SwiftUI

struct ActivityView: View {
    @Bindable var model: AppModel
    @State private var confirmClear = false
    @Environment(\.colorScheme) private var scheme
    private var p: Paint { Paint(scheme) }

    private struct Row: Identifiable {
        let id: String, name: String?, note: String, down, up: Double
        var total: Double { down + up }
    }

    private var isNow: Bool { model.period == .now }
    private func text(_ value: Double) -> String { isNow ? Rates.speed(value) : Rates.size(Int64(value)) }

    /// Ordered by the period's total, so rows don't trade places every second.
    private var rows: [Row] {
        let totals = model.usage.totals(model.period)
        let sum = totals.values.reduce(0) { $0 + $1.total }
        var keys = totals.sorted { ($0.value.total, $1.key) > ($1.value.total, $0.key) }.map(\.key)
        if !keys.contains(Usage.mac) { keys.append(Usage.mac) }
        // Only worth a row when it's more than a rounding error.
        if let missed = totals[Usage.other]?.total, isNow || missed * 100 < sum { keys.removeAll { $0 == Usage.other } }
        return keys.map { key in
            let live = model.liveRates[key], total = totals[key] ?? .zero
            return Row(
                id: key, name: key == Usage.other ? "Other traffic" : model.deviceName(key), note: note(key, live),
                down: isNow ? live?.down ?? 0 : Double(total.down), up: isNow ? live?.up ?? 0 : Double(total.up))
        }
    }

    private func note(_ key: String, _ live: Rates?) -> String {
        if key == Usage.mac { return model.address }
        if key == Usage.other { return model.needsRestart ? "Restart this Mac to see each device" : "Too brief to match to a device" }
        guard let seen = model.usage.devices[key] else { return "" }
        guard isNow, live == nil, Date.now.timeIntervalSince(seen.last) >= 60 else { return seen.address }
        return "Last active \(seen.last.formatted(.relative(presentation: .numeric)))"
    }

    var body: some View {
        VStack(spacing: 0) {
            TitleBar(model: model, title: "Activity")
            Tabs(
                names: Usage.Period.allCases.map(\.rawValue),
                selected: Usage.Period.allCases.firstIndex(of: model.period) ?? 0, width: 84
            ) {
                model.namingDevice = nil
                model.period = Usage.Period.allCases[$0]
            }.padding(.top, 2).padding(.bottom, 14)
            ScrollView {
                VStack(spacing: 14) {
                    summary
                    table
                    footer
                }.frame(maxWidth: 740).padding(.horizontal, 41).padding(.bottom, 22).frame(maxWidth: .infinity)
            }.scrollBounceBehavior(.basedOnSize)
        }
        .onDisappear { model.namingDevice = nil }
        .alert("Clear all activity history?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive, action: model.clearHistory)
        } message: {
            Text("This removes saved speed estimates and traffic totals for this Mac and every device. The names you gave devices stay.")
        }
    }

    private var summary: some View {
        let totals = model.usage.totals(model.period).values.reduce(.zero, +)
        let last = model.rates.last ?? .zero
        return RowGroup {
            HStack(spacing: 0) {
                figure("Download", text(isNow ? last.down : Double(totals.down)), p.accent)
                figure("Upload", text(isNow ? last.up : Double(totals.up)), p.upload)
                figure(isNow ? "Today so far" : "Total", Rates.size(totals.total))
            }.padding(.top, 14)
            ActivityChart(
                period: model.period, rates: model.rates, slots: isNow ? [] : model.usage.slots(model.period)
            ).padding(.top, 12).padding(.bottom, 10)
        }
    }

    private func figure(_ name: String, _ value: String, _ color: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if let color { RoundedRectangle(cornerRadius: 3).fill(color).frame(width: 9, height: 9) }
                Text(name).font(.system(size: 13)).foregroundStyle(p.muted)
            }
            Text(value).font(.system(size: 23, weight: .semibold)).tracking(-0.3).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private enum Column { static let share: CGFloat = 126, amount: CGFloat = 84 }

    private var table: some View {
        let rows = rows
        let biggest = max(1, rows.map(\.total).max() ?? 1), sum = rows.reduce(0) { $0 + $1.total }
        return RowGroup {
            HStack(spacing: 0) {
                Text("Devices").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.strong)
                Spacer()
                Text("Share of traffic").frame(width: Column.share, alignment: .leading)
                Text("Download").frame(width: Column.amount, alignment: .trailing)
                Text("Upload").frame(width: Column.amount, alignment: .trailing)
            }.font(.system(size: 12.5)).foregroundStyle(p.muted).frame(height: 34).accessibilityHidden(true)
            ForEach(rows) { row in
                Line()
                DeviceRow(
                    model: model, id: row.id, name: row.name, note: row.note, naming: $model.namingDevice,
                    share: Self.share(row.total, of: sum),
                    bars: (width(row.down, biggest), width(row.up, biggest)), down: text(row.down), up: text(row.up),
                    shareWidth: Column.share, amountWidth: Column.amount)
            }
            if !rows.contains(where: { $0.id != Usage.mac && $0.id != Usage.other }) {
                Line()
                Text(
                    model.needsRestart
                        ? "Restart this Mac once to see each device. The earlier Network Helper is still running."
                        : model.sharing
                        ? "Other devices appear here once they use this connection."
                        : "Share this connection to see other devices here."
                ).font(.system(size: 13)).foregroundStyle(p.muted).frame(height: 44)
            }
        }
    }

    private func width(_ value: Double, _ biggest: Double) -> CGFloat {
        value > 0 ? max(2, value / biggest * 80) : 0
    }
    static func share(_ value: Double, of sum: Double) -> String {
        guard value > 0, sum > 0 else { return "0%" }
        let percent = value / sum * 100
        return percent < 0.5 ? "<1%" : "\(Int(percent.rounded()))%"
    }

    private var footer: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(
                model.historyUnsaved
                    ? "Span couldn’t save the latest activity and will try again. Check your disk space."
                    : "Only traffic that goes through Span. Kept on this Mac for \(Usage.kept) days."
            ).font(.system(size: 13)).foregroundStyle(model.historyUnsaved ? p.orange : p.muted)
            Spacer()
            Action(name: "Clear History…", kind: .text, height: 22, enabled: !model.usage.isEmpty || model.prefs.hasSpeeds) {
                confirmClear = true
            }
        }
    }
}

private struct DeviceRow: View {
    let model: AppModel
    let id: String, name: String?, note: String
    @Binding var naming: String?
    let share: String, bars: (CGFloat, CGFloat), down: String, up: String
    let shareWidth: CGFloat, amountWidth: CGFloat
    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    private var editable: Bool { id != Usage.mac && id != Usage.other }
    private var symbol: String {
        switch id {
        case Usage.mac: "laptopcomputer"
        case Usage.other: "ellipsis"
        default: Device.symbol(for: name ?? "")
        }
    }

    var body: some View {
        let p = Paint(scheme)
        HStack(spacing: 0) {
            Badge(symbol: symbol, size: 32).accessibilityHidden(true).padding(.trailing, 11)
            VStack(alignment: .leading, spacing: 1) {
                Text(name ?? "Unnamed device").fontWeight(.medium).truncationMode(.middle)
                Text(note).font(.system(size: 12)).monospacedDigit().foregroundStyle(p.muted)
            }.lineLimit(1)
            Spacer(minLength: 8)
            if editable { edit.padding(.trailing, 10) }
            HStack(spacing: 0) {
                HStack(spacing: 2) {
                    Capsule().fill(p.accent).frame(width: bars.0, height: 6)
                    Capsule().fill(p.upload).frame(width: bars.1, height: 6)
                }.frame(width: 90, alignment: .leading).accessibilityHidden(true)
                Text(share).font(.system(size: 12.5)).foregroundStyle(p.muted).accessibilityLabel("\(share) of traffic")
            }.frame(width: shareWidth, alignment: .leading)
            Text(down).frame(width: amountWidth, alignment: .trailing).accessibilityLabel("Download \(down)")
            Text(up).frame(width: amountWidth, alignment: .trailing).accessibilityLabel("Upload \(up)")
        }
        .monospacedDigit().frame(height: 48).contentShape(Rectangle())
        .onHover { hovered = $0 }
        .contextMenu {
            if editable { Button(name == nil ? "Name…" : "Rename…") { naming = id } }
        }
    }

    @ViewBuilder private var edit: some View {
        let open = Binding(get: { naming == id }, set: { if !$0, naming == id { naming = nil } })
        Group {
            if let name {
                SymbolButton(symbol: "pencil", label: "Rename \(name)", size: 13) { naming = id }
                    .opacity(hovered || naming == id ? 1 : 0.001)
            } else {
                Action(name: "Name", height: 28) { naming = id }
            }
        }.popover(isPresented: open, arrowEdge: .bottom) {
            DeviceNamer(model: model, id: id, address: model.usage.devices[id]?.address ?? "")
        }
    }
}

struct DeviceNamer: View {
    let model: AppModel
    let id: String, address: String
    @State private var input: String
    @Environment(\.dismiss) private var dismiss

    init(model: AppModel, id: String, address: String) {
        self.model = model
        self.id = id
        self.address = address
        _input = State(initialValue: model.deviceName(id) ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Name This Device").font(.headline)
            TextField("Name", text: $input, prompt: Text("Bedroom TV")).labelsHidden()
            Text("Its address is \(address). Look for it in the device’s Wi-Fi settings.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.renameDevice(id, to: input)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(16).frame(width: 264)
    }
}

/// The last minute as lines, or one bar for each hour or day.
struct ActivityChart: View {
    let period: Usage.Period
    let rates: [Rates]
    let slots: [Usage.Slot]
    @State private var hovered: Int?
    @Environment(\.colorScheme) private var scheme

    private struct Reading { let title: String, down, up: String }

    private var top: Double {
        period == .now
            ? max(1000, rates.map { max($0.down, $0.up) }.max() ?? 0)
            : max(1000, Double(slots.map(\.amount.total).max() ?? 0))
    }
    private var domain: ClosedRange<Double> { period == .now ? 0...59 : -0.5...(Double(max(1, slots.count)) - 0.5) }

    var body: some View {
        let p = Paint(scheme)
        Chart {
            if period == .now { lines(p) } else { bars(p) }
            if let hovered, reading(hovered) != nil {
                RuleMark(x: .value("Selected", hovered)).foregroundStyle(p.muted.opacity(0.35)).lineStyle(.init(lineWidth: 1))
                    .zIndex(-1)
            }
        }
        .chartXScale(domain: domain).chartYScale(domain: 0...top * 1.06)
        .chartXAxis {
            AxisMarks(preset: .aligned, values: ticks) { mark in
                AxisValueLabel(anchor: anchor(mark.as(Int.self) ?? 0)) {
                    Text(label(mark.as(Int.self) ?? 0)).font(.system(size: 11)).foregroundStyle(p.muted)
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { mark in
                AxisGridLine().foregroundStyle(p.line)
                AxisValueLabel {
                    let value = mark.as(Double.self) ?? 0
                    Text(axis(value))
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(p.muted)
                        .frame(width: 54, alignment: .trailing)
                }
            }
        }
        .chartOverlay { chart in
            GeometryReader { area in
                let plot = chart.plotFrame.map { area[$0] } ?? .zero
                Rectangle().fill(.clear).contentShape(Rectangle()).onContinuousHover { phase in
                    guard case .active(let point) = phase, plot.contains(point),
                        let x = chart.value(atX: point.x - plot.minX, as: Double.self)
                    else { return hovered = nil }
                    hovered = Int(x.rounded())
                }
                if let hovered, let reading = reading(hovered), let x = chart.position(forX: hovered) {
                    tip(reading, p).offset(x: x > plot.width * 0.6 ? x - 142 : x + 12, y: 2)
                }
            }
        }
        .frame(height: 118)
        .onChange(of: period) { hovered = nil }
        .accessibilityLabel(period == .now ? "Network speeds over the last minute" : "Traffic, \(period.rawValue)")
    }

    private func tip(_ reading: Reading, _ p: Paint) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(reading.title).fontWeight(.semibold)
            ForEach([("Download", reading.down, p.accent), ("Upload", reading.up, p.upload)], id: \.0) { name, value, color in
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 7, height: 7)
                    Text(name).foregroundStyle(p.muted)
                    Spacer(minLength: 0)
                    Text(value).monospacedDigit()
                }
            }
        }.font(.system(size: 11.5)).padding(9).frame(width: 130).paper(9)
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2).allowsHitTesting(false)
    }

    private func reading(_ index: Int) -> Reading? {
        if period == .now {
            let place = index - 60 + rates.count
            guard rates.indices.contains(place) else { return nil }
            let ago = 59 - index
            return Reading(
                title: ago == 0 ? "Now" : ago == 1 ? "1 second ago" : "\(ago) seconds ago",
                down: Rates.speed(rates[place].down), up: Rates.speed(rates[place].up))
        }
        guard slots.indices.contains(index), slots[index].date <= .now else { return nil }
        let slot = slots[index]
        let title =
            period == .today
            ? slot.date.formatted(date: .omitted, time: .shortened)
            : index == slots.count - 1 ? "Today" : slot.date.formatted(.dateTime.weekday(.abbreviated).month().day())
        return Reading(title: title, down: Rates.size(slot.amount.down), up: Rates.size(slot.amount.up))
    }

    private var ticks: [Int] {
        switch period {
        case .now: [0, 59]
        case .today: [0, 6, 12, 18]
        case .week: Array(slots.indices)
        case .month: [1, 8, 15, 22, 29]
        }
    }
    private func axis(_ value: Double) -> String {
        if value == 0 { return "0" }
        return (period == .now ? Rates.speed(value) : Rates.size(Int64(value))).replacing(".0 ", with: " ")
    }
    private func anchor(_ index: Int) -> UnitPoint {
        period == .now ? (index == 0 ? .topLeading : .topTrailing) : .top
    }
    private func label(_ index: Int) -> String {
        if period == .now { return index == 0 ? "60 seconds ago" : "Now" }
        guard slots.indices.contains(index) else { return "" }
        let date = slots[index].date
        if period == .today { return date.formatted(date: .omitted, time: .shortened) }
        if index == slots.count - 1 { return "Today" }
        return period == .week
            ? date.formatted(.dateTime.weekday(.abbreviated)) : date.formatted(.dateTime.month(.abbreviated).day())
    }

    @ChartContentBuilder private func lines(_ p: Paint) -> some ChartContent {
        line("Download", p.accent, \.down)
        line("Upload", p.upload, \.up)
    }

    @ChartContentBuilder
    private func line(_ title: String, _ color: Color, _ key: KeyPath<Rates, Double>) -> some ChartContent {
        ForEach(0..<rates.count, id: \.self) { index in
            let x = index + 60 - rates.count, y = rates[index][keyPath: key]
            AreaMark(
                x: .value("Second", x), yStart: .value("Baseline", 0), yEnd: .value("Speed", y),
                series: .value("Direction", title)
            ).foregroundStyle(color.opacity(0.1)).interpolationMethod(.monotone)
            LineMark(x: .value("Second", x), y: .value("Speed", y), series: .value("Direction", title))
                .lineStyle(.init(lineWidth: 2)).foregroundStyle(color).interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private func bars(_ p: Paint) -> some ChartContent {
        let width: MarkDimension = .fixed(period == .week ? 28 : period == .today ? 14 : 11)
        ForEach(slots) { slot in
            if slot.amount.total > 0 {
                BarMark(
                    x: .value("Time", slot.id), yStart: .value("Start", 0), yEnd: .value("Download", slot.amount.down),
                    width: width
                ).foregroundStyle(p.accent)
                BarMark(
                    x: .value("Time", slot.id), yStart: .value("Download", slot.amount.down),
                    yEnd: .value("Upload", slot.amount.total), width: width
                ).foregroundStyle(p.upload)
                    .clipShape(UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3))
            }
        }
    }
}
