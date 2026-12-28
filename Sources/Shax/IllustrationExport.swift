#if DEBUG
    import SwiftUI
    import ScreenCaptureKit
    import ShaxKit

    /// Export this preview's own windows only. This code isn't part of the release app.
    @MainActor
    enum IllustrationExport {
        static let isRunning = CommandLine.arguments.contains("--illustrate")
        static let exampleNetwork = Link(
            service: "example", interface: "en0", address: "192.168.1.20", mask: "255.255.255.0", router: "192.168.1.1")

        static var exampleProfiles: Preferences {
            var prefs = Preferences()
            func profile(
                _ name: String, _ age: TimeInterval, notes: [String] = [], _ servers: [(String, String, Int)]
            ) -> Subscription {
                let host = "\(name.lowercased()).example.com"
                let entries = servers.enumerated().map { i, server in
                    "  - {name: \(server.0), type: trojan, server: s\(i + 1).\(host), port: 443, password: example, sni: \(host)}"
                }
                var feed = Subscription(
                    name: name, url: URL(string: "https://\(host)"),
                    payload: Data(("proxies:\n" + entries.joined(separator: "\n")).utf8),
                    updated: .now.addingTimeInterval(-age))
                feed.provided =
                    notes.map { Server(id: feed.prefix + $0, city: $0, transport: "Trojan") }
                    + servers.map { Server(id: feed.prefix + $0.0, city: $0.0, transport: $0.1, latency: $0.2) }
                feed.arrange()
                return feed
            }
            prefs.feeds = [
                profile(
                    "Pacific", 720, notes: ["Expires: 2027-06-10", "Traffic left: 182 GB"],
                    [
                        ("Tokyo", "Trojan", 24), ("Osaka", "Shadowsocks", 31),
                        ("Singapore", "VLESS", 42), ("Hong Kong", "ShadowsocksR", 55),
                    ]),
                profile(
                    "Atlas", 10800,
                    [
                        ("San Francisco", "Hysteria 2", 106), ("London", "WireGuard", 179),
                        ("Frankfurt", "TUIC", 192),
                    ]),
            ]
            prefs.feeds[1].refresh = .sixHours
            prefs.preferredID = prefs.servers.first?.id
            prefs.rules = [
                Rule(domain: "icloud.com", destination: .direct), Rule(domain: "github.com", destination: .proxy),
                Rule(domain: "ads.example.org", destination: .block),
            ]
            func list(_ name: String, _ route: Destination, _ count: Int, _ unit: RuleList.Unit) -> RuleList {
                RuleList(
                    name: name, url: URL(string: "https://example.org/list.txt"), destination: route,
                    updated: .now.addingTimeInterval(-7200), count: count, unit: unit)
            }
            prefs.ruleLists = [list("Ads and Trackers", .block, 184_206, .domains)]
            prefs.deviceNetwork = exampleNetwork
            prefs.devices = [Device(name: "iPhone", id: "192.168.1.31"), Device(name: "iPad Air", id: "192.168.1.42")]
            prefs.deviceNames = ["d0:03:4b:10:22:9e": "Living Room TV"]
            return prefs
        }

        static let exampleAddresses = [
            "d0:03:4b:10:22:9e": "192.168.1.50", "a4:83:e7:51:0c:27": "192.168.1.31",
            "3c:06:30:7a:91:b4": "192.168.1.42", "8e:21:5f:c0:3d:68": "192.168.1.73",
        ]
        /// How a second of traffic falls to each device. Without sharing it's all this Mac's.
        static func split(_ rates: Rates, shared: Bool) -> [String: Amount] {
            func part(_ down: Double, _ up: Double) -> Amount {
                Amount(down: Int64(rates.down * down), up: Int64(rates.up * up))
            }
            if !shared { return [Usage.mac: part(1, 1)] }
            return [
                Usage.mac: part(0.34, 0.28), "d0:03:4b:10:22:9e": part(0.55, 0.08),
                "a4:83:e7:51:0c:27": part(0.1, 0.63), "8e:21:5f:c0:3d:68": part(0.01, 0.01),
            ]
        }
        /// Thirty days for a small household, the busiest hours in the evening.
        static func exampleUsage(_ now: Date = .now) -> Usage {
            var usage = Usage()
            let calendar = Calendar.current, midnight = calendar.startOfDay(for: now)
            func add(_ hour: Date, _ scale: Double, _ day: Int) {
                func part(_ down: Double, _ up: Double) -> Amount {
                    Amount(down: Int64(down * scale * 1e9), up: Int64(up * scale * 1e9))
                }
                var parts = [
                    Usage.mac: part(3.1, 0.6), "d0:03:4b:10:22:9e": part(4.6, 0.14), "a4:83:e7:51:0c:27": part(1.1, 0.7),
                    "3c:06:30:7a:91:b4": part(0.5, 0.07),
                ]
                if day < 3 { parts["8e:21:5f:c0:3d:68"] = part(0.12, 0.014) }
                usage.add(parts, addresses: exampleAddresses, at: hour)
            }
            for day in (1..<Usage.kept).reversed() {
                guard let noon = calendar.date(byAdding: .hour, value: 12 - day * 24, to: midnight) else { continue }
                add(noon, 0.85 + 0.24 * sin(Double(day) * 1.7) + 0.1 * cos(Double(day) * 0.6), day)
            }
            let hours = calendar.component(.hour, from: now)
            for hour in 0...hours {
                let shape = hour < 7 ? 0.004 : 0.05 + 0.05 * abs(sin(Double(hour) * 0.9)) + (hour > 18 ? 0.09 : 0)
                // The last one is a little while ago, so a device that went quiet shows it.
                add(min(midnight.addingTimeInterval(Double(hour) * 3600 + 1800), now.addingTimeInterval(-1200)), shape, 0)
            }
            usage.add(split(Rates(down: 6e6, up: 1e6), shared: true), addresses: exampleAddresses, at: now)
            return usage
        }

        static var exampleTraffic: [Rates] {
            (0..<60).map { i in
                let t = Double(i)
                let down = 3.1 + 1.3 * sin(t / 4.3) + sin(t * 0.85) + 0.54 * sin(t * 1.5)
                let burst = 3.8 * exp(-pow((t - 37) / 5, 2)) + 2 * exp(-pow((t - 58) / 3, 2))
                let up = 0.9 + 0.4 * sin(t / 2.7) + 0.32 * cos(t) + 0.25 * burst
                return Rates(down: (down + burst) * 1e6, up: up * 1e6)
            }
        }
        private static let project = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

        static func run(_ model: AppModel) async {
            NSApp.setActivationPolicy(.regular)
            try? await Task.sleep(for: .milliseconds(450))
            guard let window = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) else {
                print("No main window")
                NSApp.terminate(nil)
                return
            }
            let size = NSSize(width: 694, height: 618)
            window.setFrame(NSRect(origin: window.frame.origin, size: size), display: true)
            window.center()
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            do {
                try await Task.sleep(for: .milliseconds(550))
                for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    try await screens(model, window, appearance == .aqua ? "" : "Dark")
                }
            } catch {
                print("AppModel export failed: \(error)")
            }
            NSApp.terminate(nil)
        }

        private static func screens(_ model: AppModel, _ window: NSWindow, _ suffix: String) async throws {
            let scheme: ColorScheme = suffix.isEmpty ? .light : .dark
            model.prefs = Preferences()
            model.page = .connection
            try await capture(window, as: "Welcome" + suffix)
            model.prefs = exampleProfiles
            model.prefs.wholeMac = true
            for index in [4, 3, 2, 0] { model.prefs.rememberServer(model.servers[index].id) }
            try await capture(window, as: "Ready" + suffix)
            try await panel(model, "PanelReady" + suffix, scheme)
            if !forWebsite {
                model.showExampleRecovery(true)
                try await capture(window, as: "Recovering" + suffix)
                try await panel(model, "PanelRecovering" + suffix, scheme)
                model.showExampleRecovery(true, waiting: true)
                try await capture(window, as: "Waiting" + suffix)
                model.showExampleRecovery(false)
            }
            model.showExampleLoss("The network session stopped.")
            try await capture(window, as: "Lost" + suffix)
            try await panel(model, "PanelLost" + suffix, scheme)
            model.showExampleLoss(nil)
            model.showExampleSession(exampleTraffic)
            if !forWebsite {
                let updates = model.updates
                updates.show(.ready("0.8.0"))
                try await capture(window, as: "Update" + suffix)
                try await panel(model, "PanelUpdate" + suffix, scheme)
                updates.show(.ready("0.8.0"), trouble: "The update didn’t finish. You still have 0.7.1.")
                try await panel(model, "PanelUpdateFailed" + suffix, scheme)
                try await capture(window, as: "UpdateFailed" + suffix)
                model.page = .settings
                try await capture(window, as: "SettingsFailed" + suffix)
                updates.show(.ready("0.8.0"))
                try await capture(window, as: "SettingsUpdate" + suffix)
                updates.show(.installing("0.8.0"))
                try await capture(window, as: "SettingsUpdating" + suffix)
                model.page = .connection
                try await capture(window, as: "Updating" + suffix)
                updates.show(.idle, finished: "0.8.0", checked: .now)
                try await capture(window, as: "Updated" + suffix)
                updates.show(.idle, checked: .now)
            }
            try await capture(window, as: "Connection" + suffix)
            try await panel(model, "Panel" + suffix, scheme)
            model.page = .servers
            try await capture(window, as: "Locations" + suffix)
            model.browse("JP")
            try await capture(window, as: "Servers" + suffix)
            model.showExampleSession([])
            for page in Page.allCases.dropFirst(2) {
                model.page = page
                try await capture(window, as: page.rawValue + suffix)
            }
            guard forWebsite else {
                model.showExampleSession(exampleTraffic)
                model.page = .gateway
                try await capture(window, as: "Share" + suffix)
                model.gatewayStep = .review
                try await capture(window, as: "Review" + suffix)
                model.showExampleSharing(model.prefs.devices.map(\.id).dropLast())
                try await capture(window, as: "Sharing" + suffix)
                model.allowAllDevices = true
                try await capture(window, as: "SharingAll" + suffix)
                model.page = .activity
                for period in Usage.Period.allCases {
                    model.period = period
                    try await capture(window, as: "Activity \(period.rawValue)" + suffix)
                }
                model.period = .now
                model.namingDevice = "8e:21:5f:c0:3d:68"
                try await capture(window, as: "Naming" + suffix)
                model.page = .gateway
                model.allowAllDevices = false
                model.showExampleSharing([])
                model.showExampleSession([])
                return
            }
            for code in ["JP", "SG", "HK", "US", "GB", "DE"] {
                let map = MapArea(code: code, w: 1280, h: 720, large: true, fog: false).environment(\.colorScheme, scheme)
                try render(map, scale: 2, to: siteArt.appending(path: "Map-\(code)\(suffix).png"))
            }
        }

        private static let forWebsite = CommandLine.arguments.contains("--website")
        private static let siteArt = project.appending(path: ".build/site-art")

        /// The menu bar panel, in a window of its own.
        private static func panel(_ model: AppModel, _ name: String, _ scheme: ColorScheme) async throws {
            let host = NSHostingView(
                rootView: QuickCard(model: model, options: MenuBarOptions(), toggle: {}, open: { _ in }))
            let window = NSWindow(
                contentRect: NSRect(origin: .init(x: 80, y: 80), size: host.fittingSize), styleMask: .borderless,
                backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            try await capture(window, as: name)
        }

        @discardableResult
        private static func capture(_ window: NSWindow, as name: String) async throws -> CGImage {
            try await Task.sleep(for: .milliseconds(670))
            let image = try await screenshot(of: window.windowNumber)
            if forWebsite {
                try FileManager.default.createDirectory(at: siteArt, withIntermediateDirectories: true)
                let file = siteArt.appending(path: name + ".png")
                guard let bytes = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                else { throw CocoaError(.fileWriteUnknown) }
                try bytes.write(to: file)
                return image
            }
            let dark = name.hasSuffix("Dark")
            try FileManager.default.createDirectory(
                at: project.appending(path: "Design/Native"), withIntermediateDirectories: true)
            let plate = ZStack {
                Backdrop(dark: dark)
                Image(decorative: image, scale: 2)
                    .shadow(color: .black.opacity(0.12), radius: 2.5, y: 2)
                    .shadow(
                        color: Color(red: 0.01, green: 0.05, blue: 0.19).opacity(dark ? 0.68 : 0.24), radius: 20, y: 12)
            }
            .frame(width: CGFloat(image.width) / 2 + 128, height: CGFloat(image.height) / 2 + 112)
            .clipped()
            try render(plate, scale: 2, to: project.appending(path: "Design/Native/\(name).png"))
            print("Exported \(name), active: \(NSApp.isActive)")
            return image
        }

        private nonisolated static func screenshot(of number: Int) async throws -> CGImage {
            let content = try await SCShareableContent.currentProcess
            guard let own = content.windows.first(where: { $0.windowID == number }) else {
                throw CocoaError(.fileNoSuchFile)
            }
            let filter = SCContentFilter(desktopIndependentWindow: own)
            let config = SCStreamConfiguration()
            config.width = Int(own.frame.width * 2)
            config.height = Int(own.frame.height * 2)
            config.showsCursor = false
            config.ignoreShadowsSingleWindow = true
            config.includeChildWindows = true
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }

        private static func render(_ view: some View, scale: CGFloat, to url: URL) throws {
            let renderer = ImageRenderer(content: view)
            var bitmap: CGImage?
            renderer.render(rasterizationScale: scale) { size, draw in
                guard
                    let context = CGContext(
                        data: nil, width: Int(size.width * scale),
                        height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                else { return }
                context.scaleBy(x: scale, y: scale)
                draw(context)
                bitmap = context.makeImage()
            }
            guard let image = bitmap,
                let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: url)
        }
    }

    private struct Backdrop: View {
        let dark: Bool
        var body: some View {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.89, green: 0.95, blue: 1),
                        Color(red: 0.66, green: 0.81, blue: 1),
                        Color(red: 0.58, green: 0.66, blue: 0.98),
                    ],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                Ellipse()
                    .fill(
                        .linearGradient(
                            colors: [.white.opacity(0.96), .cyan.opacity(0.42), .indigo.opacity(0.1)],
                            startPoint: .top, endPoint: .bottomTrailing)
                    )
                    .frame(width: 1820, height: 900)
                    .rotationEffect(.degrees(-30))
                    .offset(x: 200, y: 305)
                    .blur(radius: 10)
                Ellipse()
                    .fill(
                        .linearGradient(
                            colors: [.white.opacity(0.81), .blue.opacity(0.2), .cyan],
                            startPoint: .bottomLeading, endPoint: .topTrailing)
                    )
                    .frame(width: 1450, height: 900)
                    .rotationEffect(.degrees(-30))
                    .offset(x: -230, y: -400)
                    .blur(radius: 16)
            }
            .frame(width: 1100, height: 840)
            .overlay(Color(red: 0.02, green: 0.04, blue: 0.16).opacity(dark ? 0.77 : 0))
            .clipped()
        }
    }
#endif
