import SwiftUI

struct ConnectionDetails: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var correcting = false
    @Environment(\.colorScheme) private var scheme
    private var p: Paint { Paint(scheme) }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Text(correcting ? "Location Label" : "Connection Details").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(p.strong).accessibilityAddTraits(.isHeader)
                Spacer()
                if !correcting {
                    Button("Show Activity") {
                        dismiss()
                        model.page = .activity
                    }
                }
                Button(correcting ? "Cancel" : "Done") {
                    if correcting { correcting = false } else { dismiss() }
                }.keyboardShortcut(.defaultAction)
            }
            if correcting, let server = model.selected {
                RegionPicker(model: model, server: server) { correcting = false }
            } else {
                serverHeader
                VStack(spacing: 0) {
                    if let server = model.selected { speedEstimate(server) }
                    if model.connected {
                        Line()
                        metrics
                    }
                }.padding(.horizontal, 18).paper()
                settings
            }
        }.padding(22).frame(width: 612)
            .background(p.background)
            .task {
                while !Task.isCancelled {
                    model.speed.refreshNetwork(model)
                    try? await Task.sleep(for: .seconds(5))
                }
            }
    }

    private var serverHeader: some View {
        HStack(spacing: 12) {
            MapArea(code: model.regionCode, w: 64, h: 48).clipShape(RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                Text(Regions.name(model.regionCode)).font(.system(size: 21, weight: .semibold)).foregroundStyle(p.strong)
                Text(model.serverLine).foregroundStyle(p.muted).help(model.serverLine).textSelection(.enabled)
            }.lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    MergeMark(state: model.linkState, size: 20)
                    Text(model.menuStatus).fontWeight(.medium).foregroundStyle(p.strong)
                }
                if let server = model.selected, let latency = server.latency {
                    Text(latency > 0 ? "\(server.delayText) latency" : server.delayText)
                        .font(.system(size: 12.5)).monospacedDigit().foregroundStyle(latency > 0 ? p.muted : p.red)
                        .help(server.checkHint ?? "Last latency check")
                }
            }.fixedSize()
        }
    }

    private func speedEstimate(_ server: Server) -> some View {
        let meter = model.speed
        return TimelineView(.everyMinute) { tick in
            let now = max(Date.now, tick.date)
            let sample = model.prefs.speeds(on: meter.network, at: now)[server.id]
            let failure = meter.failedID == server.id ? meter.message : nil
            HStack(spacing: 12) {
                if meter.running {
                    ProgressView().controlSize(.small)
                    testNote(meter.progress ?? "Preparing download…")
                } else if let sample {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(sample.observed ? "Observed download" : "Estimated download").fontWeight(.medium)
                            Text("·")
                            Text(sample.age(at: now))
                            if let failure {
                                Text("Last test failed").foregroundStyle(p.red).help(failure)
                            }
                        }.font(.system(size: 13)).foregroundStyle(p.muted)
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(sample.number).font(.system(size: 32, weight: .semibold)).monospacedDigit()
                                .contentTransition(.numericText())
                            Text("Mbps").font(.system(size: 16, weight: .medium))
                        }.foregroundStyle(p.accent)
                    }
                    .accessibilityElement(children: .combine)
                    .help(sample.observed ? "Based on sustained downloads through this server." : "Measured with a speed test.")
                } else if let failure {
                    Image(systemName: "exclamationmark.circle").font(.title2).foregroundStyle(p.red)
                    testNote(failure)
                } else {
                    Image(systemName: "gauge.with.dots.needle.50percent").font(.system(size: 23)).foregroundStyle(p.accent)
                    testNote("Downloads a test file for up to 3 seconds.")
                }
                Spacer(minLength: 0)
                VStack(spacing: 4) {
                    Action(
                        name: meter.running ? "Cancel" : meter.actionTitle(for: server.id, sample: sample),
                        kind: meter.running || sample != nil ? .secondary : .primary, wide: 110, height: 32,
                        enabled: meter.running || (!model.busy && model.hasEngine)
                    ) {
                        if meter.running { meter.cancel() } else { meter.start(model, servers: [server]) }
                    }
                    if !meter.running {
                        Text("Up to 8 MB").font(.system(size: 12)).foregroundStyle(p.muted)
                    }
                }.help(meter.running ? "Cancel testing" : "Download up to 8 MB over this server for up to 3 seconds.")
            }.frame(minHeight: 84)
        }
    }

    private func testNote(_ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Download speed").font(.system(size: 15, weight: .semibold)).foregroundStyle(p.strong)
            Text(subtitle).font(.system(size: 12.5)).foregroundStyle(p.muted).lineLimit(2).help(subtitle)
        }
    }

    private func metric(_ title: String, _ value: String, _ icon: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: icon).foregroundStyle(color)
                Text(title).foregroundStyle(p.muted)
            }.font(.system(size: 12.5, weight: .medium))
            Text(value).font(.system(size: 19, weight: .semibold)).foregroundStyle(p.strong).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private var metrics: some View {
        let latest = model.rates.last ?? .zero
        return VStack(spacing: 0) {
            HStack {
                metric("Live download", Rates.speed(latest.down), "arrow.down.circle.fill", p.accent)
                metric("Live upload", Rates.speed(latest.up), "arrow.up.circle.fill", p.upload)
                TimelineView(.everyMinute) { time in
                    metric(
                        "Duration", model.started.map { QuickControls.elapsed(time.date.timeIntervalSince($0)) } ?? "—",
                        "clock", p.muted)
                }
                SymbolButton(
                    symbol: model.trafficExpanded ? "chevron.up" : "chevron.down",
                    label: model.trafficExpanded ? "Hide graph" : "Show graph", size: 12, background: p.wash
                ) {
                    model.trafficExpanded.toggle()
                }
            }.padding(.vertical, 12)
            if model.trafficExpanded {
                ZStack {
                    VStack(spacing: 0) {
                        Line()
                        Spacer()
                        Line()
                        Spacer()
                        Line()
                    }
                    TrafficPlot(rates: model.rates)
                }.frame(height: 64)
                HStack {
                    Text("60 seconds ago")
                    Spacer()
                    Text("Now")
                }.font(.system(size: 12)).foregroundStyle(p.muted).padding(.bottom, 11).padding(.top, 5)
            }
        }
    }

    private var settings: some View {
        let custom = model.selected.flatMap { model.prefs.regionOverrides?[$0.id] } != nil
        return VStack(spacing: 0) {
            Detail(
                name: "Connection", value: "\(model.wholeMac ? "Whole Mac" : "Local proxy")  ·  \(model.prefs.policy.rawValue)",
                symbol: "network", height: 36)
            Line()
            Detail(name: "Protocol", value: model.selected?.transport ?? "—", symbol: "waveform.path.ecg", height: 36)
            Line()
            HStack(spacing: 11) {
                Image(systemName: "point.3.connected.trianglepath.dotted").frame(width: 20).foregroundStyle(p.muted)
                Text("HTTP / SOCKS5")
                Spacer()
                CopyAddress(address: model.localAddress)
            }
            .frame(height: 36)
            if model.sharing {
                Line()
                Detail(name: "Gateway", value: model.address, symbol: "personalhotspot", height: 36)
            }
            Line()
            Button {
                correcting = true
            } label: {
                HStack {
                    Detail(
                        name: "Location label",
                        value: "\(Regions.name(model.regionCode))  ·  \(custom ? "Custom":"Provider")", symbol: "map",
                        height: 36)
                    NextArrow()
                }
            }.buttonStyle(Tap()).disabled(model.selected == nil)
                .help("Edit the map label. Span doesn’t check your exit location with an IP location service.")
                .accessibilityHint("Edit the label on the map. The exit location is unverified.")
        }.padding(.horizontal, 18).paper()
    }
}

struct RegionPicker: View {
    let model: AppModel
    let server: Server
    let done: () -> Void
    @State private var query = ""
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let p = Paint(scheme)
        let label = server.original ?? server.city
        let original = Regions.infer(label)
        let codes = ([Regions.unknown] + Regions.codes).filter {
            query.isEmpty || Regions.name($0).localizedStandardContains(query) || $0.localizedStandardContains(query)
        }
        VStack(alignment: .leading, spacing: 14) {
            Headline(
                title: "Where should this server appear?", sub: "Changing the map and label leaves the route unchanged."
            )
            HStack {
                MapArea(code: original, w: 73, h: 51).clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Provider label").font(.system(size: 12)).foregroundStyle(p.muted)
                    Text(label).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(label)
                }
                Spacer()
                Action(name: "Use Provider Label", kind: .text) {
                    model.prefs.setRegion(nil, for: server.id)
                    done()
                }
            }.padding(12).paper()
            Field(hint: "Search countries or regions", value: $query, icon: "magnifyingglass")
            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 9) {
                    ForEach(codes, id: \.self) { code in
                        Button {
                            model.prefs.setRegion(code, for: server.id)
                            done()
                        } label: {
                            HStack {
                                Flag(code: code)
                                Text(Regions.name(code)).lineLimit(1)
                                Spacer()
                                if code == model.prefs.region(for: server) {
                                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(p.accent)
                                }
                            }.padding(.horizontal, 12).frame(height: 42).paper(12)
                        }.buttonStyle(Tap())
                    }
                }
                if codes.isEmpty { Text("No matching regions").foregroundStyle(p.muted) }
            }.frame(height: 218)
        }
    }
}
