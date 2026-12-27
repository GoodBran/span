import SwiftUI

/// Turns while Span works on an update.
struct UpdateRing: View {
    let size: CGFloat
    @State private var turning = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = Paint(scheme)
        ZStack {
            Circle().stroke(p.accent.opacity(0.22), lineWidth: 2.2)
            Circle().trim(from: 0, to: 0.64).stroke(p.accent, style: .init(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(turning ? 270 : -90))
                .animation(reduceMotion ? nil : .linear(duration: 1).repeatForever(autoreverses: false), value: turning)
        }
        .frame(width: size, height: size).accessibilityHidden(true)
        .onAppear { turning = true }
    }
}

/// Beside the gear, only when there is something to do or to say.
struct UpdatePill: View {
    let model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL

    private enum Look: Hashable { case ready, working, failed, done(String) }
    private var look: Look? {
        let updates = model.updates
        if updates.installing { return .working }
        if updates.version != nil { return updates.trouble == nil ? .ready : .failed }
        return updates.finished.map(Look.done)
    }

    var body: some View {
        let p = Paint(scheme)
        ZStack {
            if let look {
                Button {
                    act(look)
                } label: {
                    HStack(spacing: 7) {
                        switch look {
                        case .ready: Text("Update").foregroundStyle(p.accent)
                        case .working:
                            UpdateRing(size: 14)
                            Text("Updating…")
                        case .failed: Text("Couldn’t Update")
                        case .done(let version):
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(p.green)
                            Text("Updated to \(version)")
                        }
                    }
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(p.title).fixedSize()
                    .padding(.horizontal, 13).frame(height: 31)
                    // A little lighter than the gear in dark mode, where the map would swallow it.
                    .background(p.dark ? .white.opacity(0.15) : .clear, in: Capsule())
                    .background(p.glass, in: Capsule()).hoverFill(Capsule())
                }
                .buttonStyle(Tap()).help(help(look)).allowsHitTesting(look != .working)
                .disabled(look == .ready && !model.canUpdate)
                .id(look).transition(.swap)
            }
        }
        .smoothly(Motion.settle, look)
        .task(id: model.updates.finished) {
            guard model.updates.finished != nil else { return }
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            model.updates.seen()
        }
    }

    private func act(_ look: Look) {
        switch look {
        case .ready: model.installUpdate()
        case .working: break
        case .failed: model.page = .settings
        case .done(let version):
            openURL(Release.notes(version))
            model.updates.seen()
        }
    }

    private func help(_ look: Look) -> String {
        switch look {
        case .ready: "Update to Span \(model.updates.version ?? ""). It takes a few seconds, then reconnects."
        case .working: ""
        case .failed: model.updates.trouble ?? ""
        case .done: "See what’s new"
        }
    }
}

/// One quiet row above the menu bar panel's links.
struct UpdateBar: View {
    let model: AppModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let p = Paint(scheme)
        let updates = model.updates
        if let version = updates.version {
            let failed = updates.trouble != nil
            VStack(spacing: 0) {
                let note = updates.installing ? "Updating…" : failed ? "The update didn’t finish" : "Takes a few seconds"
                HStack(spacing: 12) {
                    AppMark(size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Span \(version) is ready").font(.system(size: 14, weight: .medium))
                        ZStack(alignment: .leading) {
                            Text(note).font(.system(size: 12.5)).foregroundStyle(failed ? p.red : p.muted)
                                .id(note).transition(.swap)
                        }
                    }.lineLimit(1)
                    Spacer(minLength: 0)
                    if updates.installing {
                        UpdateRing(size: 18).padding(.trailing, 4)
                    } else {
                        Button {
                            model.installUpdate()
                        } label: {
                            Text(failed ? "Try Again" : "Update").font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(p.accent).padding(.horizontal, 13).frame(height: 29)
                                .background(p.wash, in: Capsule()).hoverFill(Capsule())
                        }.buttonStyle(Tap()).dimsWhenDisabled().disabled(!model.canUpdate)
                    }
                }.padding(.horizontal, 16).frame(height: 62)
                Line()
            }
        }
    }
}

struct UpdateSettings: View {
    let model: AppModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    private var updates: Updater { model.updates }

    var body: some View {
        let p = Paint(scheme)
        RowGroup {
            HStack(spacing: 11) {
                Image(systemName: "arrow.down.circle").frame(width: 20).foregroundStyle(p.muted)
                // One set of words leaves before the next arrives.
                ZStack {
                    HStack(spacing: 0) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title)
                            Text(note).font(.system(size: 13)).foregroundStyle(updates.trouble == nil ? p.muted : p.red)
                        }
                        Spacer()
                        controls
                    }.id(title + note).transition(.swap)
                }
            }.frame(height: 68).smoothly(Motion.settle, title + note)
            if updates.obstacle == nil {
                Line()
                Toggle(isOn: Binding(get: { updates.automatic }, set: { updates.automatic = $0 })) {
                    HStack(spacing: 11) {
                        Image(systemName: "sparkle.magnifyingglass").frame(width: 20).foregroundStyle(p.muted)
                        Text("Look for updates automatically")
                        Spacer()
                    }
                }.toggleStyle(.switch).frame(height: 47)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if updates.working {
            UpdateRing(size: 20).padding(.trailing, 4)
        } else if let version = updates.version {
            if updates.trouble == nil {
                Action(name: "What’s New", kind: .text, height: 32) { openURL(Release.notes(version)) }
                    .padding(.trailing, 5)
            }
            Action(
                name: updates.trouble == nil ? "Update" : "Try Again", kind: updates.trouble == nil ? .primary : .secondary,
                height: 32, enabled: model.canUpdate
            ) { model.installUpdate() }
        } else if updates.obstacle == nil {
            Action(name: updates.trouble == nil ? "Check Now" : "Try Again", kind: .text, height: 32) {
                Task { await updates.check() }
            }
        }
    }

    private var title: String {
        switch updates.step {
        case .idle, .checking: "Span \(updates.current)"
        case .downloading(let version): "Getting Span \(version) ready"
        case .ready(let version): "Span \(version) is ready"
        case .installing(let version): "Updating to Span \(version)"
        }
    }

    private var note: String {
        switch updates.obstacle {
        case .builtHere: return "Built on this Mac, so it doesn’t update itself"
        case .misplaced: return "Move Span to Applications and reopen it to get updates"
        case .locked: return "Updates need an account that can change Applications"
        case nil: break
        }
        if let trouble = updates.trouble { return trouble }
        switch updates.step {
        case .idle: return updates.checked.map { "Up to date. Checked \(Self.day($0))." } ?? "Not checked yet"
        case .checking: return "Checking for updates"
        case .downloading: return "You can keep using Span"
        case .ready: return "Takes a few seconds, then reconnects"
        case .installing: return "Span reopens and reconnects by itself"
        }
    }

    static func day(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        if calendar.isDate(date, inSameDayAs: now) { return "today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "yesterday"
        }
        return "on " + date.formatted(.dateTime.day().month(.wide))
    }
}
