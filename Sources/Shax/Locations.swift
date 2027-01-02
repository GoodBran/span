import SwiftUI

/// One line in a list of locations or servers. The Locations list and menu bar panel share it.
struct LocationRow<Detail: View, Trailing: View>: View {
    var code: String?
    let name: String
    let latency: Int?
    var failure: CheckFailure?
    var selected = false
    var height: CGFloat?
    let action: () -> Void
    @ViewBuilder var detail: () -> Detail
    /// Extra controls beside the row. They get their own clicks.
    @ViewBuilder var trailing: (_ hovering: Bool) -> Trailing
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let height {
            row.frame(height: height)
        } else {
            // Allow six complete rows in a compact window, including the five 2-point gaps.
            row.containerRelativeFrame(.vertical) { length, _ in
                min(54, max(48, floor((length - 10) / 6)))
            }
        }
    }

    private var row: some View {
        let p = Paint(scheme)
        return HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 11) {
                    if let code { Flag(code: code, size: 20) }
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(name).font(.system(size: 14.5, weight: .semibold)).foregroundStyle(p.strong)
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(p.accent).accessibilityHidden(true)
                            }
                        }
                        detail().font(.system(size: 12.5)).foregroundStyle(p.muted)
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.frame(maxHeight: .infinity).padding(.leading, 12)
            }.buttonStyle(Tap()).accessibilityAddTraits(selected ? .isSelected : [])
            HStack(spacing: 6) {
                trailing(hovering)
                if let latency {
                    Text(latency > 0 ? "\(latency) ms" : failure?.label ?? "Failed").monospacedDigit().font(.system(size: 13))
                        .foregroundStyle(latency > 0 ? p.muted : p.red).fixedSize().allowsHitTesting(false)
                        .contentTransition(.numericText()).smoothly(Motion.settle, latency)
                }
            }.padding(.trailing, 12)
        }
        .background(
            selected ? p.accent.opacity(p.dark ? 0.2 : 0.13) : hovering ? p.wash : .clear,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(Rectangle()).onHover { hovering = $0 }
        .animation(Motion.hover, value: hovering)
    }
}

/// The list floats over a map of the location being viewed.
struct ServersView: View {
    static let panelWidth: CGFloat = 356
    let model: AppModel
    let searchRequest: Int
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var search = ""
    @State private var favorites = false
    @State private var arrived = false
    @State private var now = Date.now
    private var p: Paint { Paint(scheme) }

    var body: some View {
        let speeds = model.prefs.speeds(on: model.speed.network, at: max(now, Date.now))
        let groups = model.prefs.locations(search: search, onlyFavorites: favorites)
        let results = model.speed.order.sorted(groups, speeds: speeds)
        Group {
            if model.empty {
                VStack(spacing: 0) {
                    TitleBar(model: model, title: "Locations")
                    AddPrompt(model: model)
                }
            } else {
                let group = results.first { $0.id == model.browsingCode }
                ZStack(alignment: .topLeading) {
                    map(group?.id ?? model.regionCode)
                    // The list glides in over a map that is already there.
                    panel(results, group, speeds).offset(x: arrived || reduceMotion ? 0 : -26)
                        .onAppear { withAnimation(.smooth(duration: 0.32)) { arrived = true } }
                }
                .overlay(alignment: .top) { TitleStrip() }
                .overlay(alignment: .topTrailing) {
                    SymbolButton(symbol: "xmark", label: "Return to connection", size: 13, background: p.glass) {
                        model.page = .connection
                    }.padding(.trailing, 19).padding(.top, 12)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                model.speed.refreshNetwork(model)
                now = .now
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: searchRequest) { focused = true }
        .onChange(of: results.map(\.id)) {
            if let code = model.browsingCode, !results.contains(where: { $0.id == code }) { model.browsingCode = nil }
        }
    }

    private func map(_ code: String) -> some View {
        GeometryReader { geo in
            ZStack {
                MapArea(code: code, w: geo.size.width, h: geo.size.height, large: true, fog: false)
                    .id(code).transition(.opacity)
            }.smoothly(Motion.map, code)
        }
    }

    private func panel(_ results: [LocationGroup], _ group: LocationGroup?, _ speeds: [String: SpeedSample]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                if group != nil {
                    SymbolButton(symbol: "chevron.left", label: "All locations", size: 13, background: p.wash) {
                        model.browsingCode = nil
                    }.padding(.trailing, 4).transition(.swap)
                }
                Text(group?.name ?? "Locations").font(.system(size: 21, weight: .bold)).lineLimit(1)
                    .foregroundStyle(p.strong)
                    .minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    .id(group?.id).transition(.swap)
                Spacer(minLength: 4)
                if group == nil {
                    SymbolButton(
                        symbol: favorites ? "star.fill" : "star", label: favorites ? "Show all" : "Show favorites",
                        size: 14, background: p.wash
                    ) { favorites.toggle() }
                    .foregroundStyle(favorites ? Color.favorite : p.strong).transition(.swap)
                }
                if model.testingLatency {
                    SymbolButton(
                        symbol: "stop.fill", label: "Stop Testing", size: 12, background: p.wash, action: model.testLatency
                    )
                } else if model.busy {
                    ProgressView().controlSize(.small).frame(width: 31, height: 31)
                        .accessibilityLabel(model.operation ?? "")
                } else {
                    SymbolButton(
                        symbol: "waveform.path.ecg", label: "Test Latency", size: 14, background: p.wash,
                        action: model.testLatency
                    ).dimsWhenDisabled().disabled(!model.hasEngine || model.speed.running)
                }
            }.frame(height: 34).padding(.leading, group == nil ? 12 : 4).padding(.trailing, 6)
            searchField.padding(.horizontal, 2).padding(.top, 10).padding(.bottom, 8)
            Tabs(names: ["Lowest latency", "Fastest download"], selected: model.speed.order.rawValue, width: 161.5) {
                model.speed.order = $0 == 0 ? .latency : .download
            }.padding(.bottom, 8)
            // Servers come in from the right, and the way back leads left.
            ZStack {
                if let group {
                    scroll(selected: group.servers.first { $0.id == model.selected?.id }?.id, first: group.servers.first?.id) {
                        ForEach(group.servers) { serverRow($0, speeds: speeds) }
                    }.transition(.swap(x: 30))
                } else if results.isEmpty {
                    nothing.transition(.swap)
                } else {
                    scroll(selected: model.regionCode, first: results.first?.id) { ForEach(results) { locationRow($0, speeds: speeds) } }
                        .smoothly(search.isEmpty ? Motion.settle : nil, results.map(\.id))
                        .transition(.swap(x: -30))
                }
            }.padding(.horizontal, 10).clipped().padding(.horizontal, -10)
            if !results.isEmpty || model.speed.running {
                Line().padding(.horizontal, 4).padding(.top, 4)
                speedFooter(group?.servers ?? results.flatMap(\.servers))
            }
        }
        .smoothly(Motion.settle, group?.id).smoothly(Motion.settle, favorites)
        .padding(.top, 40).padding(.horizontal, 10).padding(.bottom, 8)
        .frame(width: Self.panelWidth).frame(maxHeight: .infinity)
        .background(p.background.opacity(0.94), in: shape)
        .overlay(shape.strokeBorder(p.line, lineWidth: 0.7))
        .shadow(color: .black.opacity(p.dark ? 0.35 : 0.16), radius: 14, y: 6)
        .padding(10)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(p.muted)
            TextField("Search", text: $search).textFieldStyle(.plain)
                .accessibilityLabel("Search locations, servers or subscriptions")
                .focused($focused)
                .onAppear { if searchRequest > 0 { focused = true } }
                .onKeyPress(.escape) {
                    search = ""
                    focused = false
                    return .handled
                }
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(p.muted.opacity(0.78))
                }.buttonStyle(.plain).accessibilityLabel("Clear")
            }
        }
        .font(.system(size: 14)).padding(.horizontal, 12).frame(height: 36)
        .background(p.wash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func scroll<Rows: View>(
        selected: String?, first: String?, @ViewBuilder rows: @escaping () -> Rows
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2, content: rows)
            }
            .scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onAppear { if model.speed.order == .latency, let selected { proxy.scrollTo(selected) } }
            .onChange(of: model.speed.order) { if let first { proxy.scrollTo(first, anchor: .top) } }
        }
    }

    private func locationRow(_ group: LocationGroup, speeds: [String: SpeedSample]) -> some View {
        let count = group.servers.count
        let current = group.id == model.regionCode
        let star = model.prefs.favorites?.contains(group.id) == true
        let starLabel = star ? "Remove \(group.name) from favorites" : "Add \(group.name) to favorites"
        return LocationRow(
            code: group.id, name: group.name, latency: nil, selected: current
        ) {
            // With one server there is nothing to choose between.
            if count == 1, let server = group.servers.first { choose(server) } else { model.browsingCode = group.id }
        } detail: {
            if let best = group.servers.first {
                subtitle(count == 1 ? best.transport : "\(count) servers", server: best)
            }
        } trailing: { hovering in
            Button { model.prefs.toggleFavorite(group.id) } label: {
                Image(systemName: star ? "star.fill" : "star").font(.system(size: 12.5, weight: .medium))
                    .contentTransition(.symbolEffect(.replace)).smoothly(Motion.page, star)
                    .foregroundStyle(star ? Color.favorite : p.muted).frame(width: 24, height: 30)
                    .contentShape(Rectangle())
            }.buttonStyle(Tap()).opacity(star || hovering ? 1 : 0).help(starLabel).accessibilityLabel(starLabel)
            if let best = group.servers.first { measurement(best, sample: speeds[best.id], hovering: hovering) }
        }
        .id(group.id)
        .help(count == 1 ? group.servers.first?.checkHint ?? "\(verb) \(group.name)" : "See servers in \(group.name)")
        .disabled(count == 1 && model.busy)
    }

    private func serverRow(_ server: Server, speeds: [String: SpeedSample]) -> some View {
        let provider = model.prefs.feeds.first { server.id.hasPrefix($0.prefix) }?.name
        let edit = "Edit location label for " + server.city
        return LocationRow(
            name: server.city, latency: nil, selected: server.id == model.selected?.id
        ) {
            choose(server)
        } detail: {
            subtitle(server.transport, server: server, provider: provider)
        } trailing: { hovering in
            Button { model.panel = .region(server.id) } label: {
                Image(systemName: "map").font(.system(size: 12.5, weight: .medium)).foregroundStyle(p.muted)
                    .frame(width: 26, height: 30).contentShape(Rectangle())
            }.buttonStyle(Tap()).opacity(hovering ? 1 : 0).help(edit).accessibilityLabel(edit)
            measurement(server, sample: speeds[server.id], hovering: hovering)
        }
        .id(server.id)
        .help([model.quickTitle(for: server), server.checkHint].compactMap { $0 }.joined(separator: "\n"))
        .disabled(model.busy)
        .contextMenu { ServerActions(model: model, server: server) }
    }

    private func subtitle(_ title: String, server: Server, provider: String? = nil) -> some View {
        HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                if let provider { Text("\(provider) · \(title)").fixedSize() }
                Text(title)
            }
            if model.speed.order == .download, server.latency != nil {
                Text("·")
                Text(server.delayText).monospacedDigit().fixedSize()
                    .foregroundStyle(server.latency == 0 ? p.red : p.muted)
            }
        }
    }

    /// Keep the number used to sort the list in the same column on every row.
    private func measurement(_ server: Server, sample: SpeedSample?, hovering: Bool) -> some View {
        let meter = model.speed
        let latencyFirst = meter.order == .latency && server.latency != nil
        let testing = meter.serverID == server.id
        let retry = meter.failedID == server.id
        let enabled = testing || (!model.busy && !meter.running && model.hasEngine)
        let action = testing ? "Cancel" : meter.actionTitle(for: server.id, sample: sample)
        let value = sample.map { "\($0.display) · \($0.caption(at: now))" }
        let hint = "\(action) for \(server.city) · Up to 8 MB"
        return VStack(alignment: .trailing, spacing: 0) {
            if latencyFirst {
                Text(server.delayText).monospacedDigit().font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(server.latency == 0 ? p.red : p.strong)
                    .help(server.checkHint ?? "Last latency check")
            }
            Button {
                if testing { meter.cancel() } else { meter.start(model, servers: [server]) }
            } label: {
                Group {
                    if testing || sample == nil {
                        Text(testing && !hovering ? "Testing…" : action)
                            .font(.system(size: latencyFirst ? 12 : 13, weight: .medium))
                            .foregroundStyle(testing || retry || hovering ? p.accent : p.muted)
                            .opacity(enabled ? 1 : 0.5)
                    } else if let sample {
                        if latencyFirst {
                            Text(sample.display).font(.system(size: 12, weight: .medium))
                                .foregroundStyle(hovering && enabled ? p.accent : p.muted)
                        } else {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(sample.display).font(.system(size: 14, weight: .semibold)).foregroundStyle(p.accent)
                                Text(sample.caption(at: now)).font(.system(size: 12)).foregroundStyle(p.muted)
                            }
                        }
                    }
                }
                .monospacedDigit().frame(minWidth: 72, minHeight: latencyFirst ? 21 : 40, alignment: .trailing)
                .contentShape(Rectangle())
            }
            .buttonStyle(Tap()).disabled(!enabled)
            .help(testing ? "Cancel testing" : [value, hint].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityLabel(testing ? "Cancel testing" : hint)
            .accessibilityValue(value ?? "")
        }.fixedSize().padding(.top, latencyFirst ? 3 : 0)
    }

    private func speedFooter(_ servers: [Server]) -> some View {
        let meter = model.speed
        let count = min(servers.count, 3)
        return HStack(spacing: 8) {
            if meter.running {
                ProgressView().controlSize(.small)
                Text(meter.progress ?? "Testing…").lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    if let message = meter.message {
                        Text(message).foregroundStyle(meter.failedID == nil ? p.strong : p.red)
                            .lineLimit(1).help(message)
                    }
                    Text(count > 1 ? "8 MB each · \(8 * count) MB max" : "Up to 8 MB per test")
                }
                Spacer(minLength: 0)
            }
            if count > 1 || meter.running {
                Button {
                    if meter.running { meter.cancel() } else { meter.start(model, servers: servers, compare: true) }
                } label: {
                    Text(meter.running ? "Cancel" : "Test top \(count)")
                        .font(.system(size: 13, weight: .semibold)).foregroundStyle(p.accent)
                        .frame(width: 94, height: 29).background(p.accent.opacity(0.1), in: Capsule())
                        .hoverFill(Capsule())
                }.buttonStyle(Tap()).dimsWhenDisabled().disabled(!meter.running && (model.busy || !model.hasEngine))
                    .help(meter.running ? "Cancel testing" : "Check latency in this list, then test up to \(count) servers with the lowest latency.")
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(p.muted)
        .padding(.leading, 12).padding(.trailing, 4).frame(height: 36).padding(.top, 5)
    }

    private var verb: String { model.connected ? "Switch to" : "Connect to" }

    /// Switch or connect, then show it happening on the home screen.
    private func choose(_ server: Server) {
        if !model.connected || server.id != model.selected?.id { model.connect(to: server.id) }
        model.page = .connection
    }

    private var nothing: some View {
        VStack(spacing: 12) {
            Image(systemName: favorites ? "star" : "magnifyingglass").font(.system(size: 30)).foregroundStyle(p.muted)
            Text(favorites && search.isEmpty ? "Star a location to add it here" : "No matching locations")
                .font(.system(size: 15, weight: .medium)).multilineTextAlignment(.center)
            Action(name: "Show all locations", kind: .text) {
                search = ""
                favorites = false
            }
            if !search.isEmpty {
                ForEach(Page.allCases.filter { $0 != .servers && model.matches($0, search: search) }) { page in
                    Button("Open \(page.rawValue)") { model.page = page }.buttonStyle(.link)
                }
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
