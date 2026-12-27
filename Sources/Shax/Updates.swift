import AppKit
import CryptoKit
import ShaxKit

/// What Span's website says about the newest version.
struct Release: Decodable, Equatable, Sendable {
    let version: String
    let sha256: String
    /// The earliest macOS it runs on.
    let system: String

    static let feed = URL(string: "https://span.goodbran.com/release.json")!
    private static let repo = "https://github.com/GoodBran/span/releases/"
    var download: URL { URL(string: Self.repo + "download/v\(version)/Span-\(version)-macOS-universal.zip")! }
    static func notes(_ version: String) -> URL { URL(string: repo + "tag/v\(version)")! }

    init(_ data: Data) throws {
        self = try JSONDecoder().decode(Release.self, from: data)
        // The version becomes part of a link and a folder name.
        guard version.wholeMatch(of: /\d{1,4}\.\d{1,4}\.\d{1,4}/) != nil, sha256.wholeMatch(of: /[0-9a-f]{64}/) != nil
        else { throw Problem("The website’s version details are invalid.") }
    }

    static func isNewer(_ version: String, than other: String) -> Bool {
        version.compare(other, options: .numeric) == .orderedDescending
    }

    var runsHere: Bool {
        let parts = system.split(separator: ".").compactMap { Int($0) }
        guard let major = parts.first else { return false }
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(
            .init(majorVersion: major, minorVersion: parts.dropFirst().first ?? 0, patchVersion: 0))
    }
}

/// Downloaded versions, unpacked and checked before anyone hears about them.
struct UpdateFolder: Sendable {
    static let limit = 300_000_000
    let root: URL
    /// Throws unless the app comes from Span's own developer.
    let verify: @Sendable (URL) throws -> Void

    private func app(_ version: String) -> URL { root.appending(path: "\(version)/Span.app") }

    private func check(_ app: URL, is version: String) throws {
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: app.appending(path: "Contents/Info.plist")), format: nil) as? [String: Any]
        guard info?["CFBundleShortVersionString"] as? String == version else {
            throw Problem("The download isn’t Span \(version).")
        }
        try verify(app)
    }

    /// The newest version waiting here. Anything else, such as one already installed, is removed.
    func waiting(after current: String) -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        let newest = names.filter { Release.isNewer($0, than: current) && (try? check(app($0), is: $0)) != nil }
            .max { Release.isNewer($1, than: $0) }
        keep(newest)
        return newest
    }

    func keep(_ version: String?) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [] where name != version {
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }

    func unpack(_ zip: URL, _ release: Release) throws {
        let files = FileManager.default
        let data = try Data(contentsOf: zip, options: .alwaysMapped)
        guard data.count <= Self.limit,
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == release.sha256
        else { throw Problem("The download was damaged.") }
        let work = root.appending(path: "incoming-" + UUID().uuidString)
        try files.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }
        let ditto = Process()
        ditto.executableURL = URL(filePath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, work.path]
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Problem("The download couldn’t be unpacked.") }
        try check(work.appending(path: "Span.app"), is: release.version)
        let home = root.appending(path: release.version)
        try? files.removeItem(at: home)
        try files.moveItem(at: work, to: home)
    }

    /// Exchanges the two apps in one step, so there is a complete Span in place at every moment.
    /// - Returns: The folder that now holds the earlier version.
    func install(_ version: String, over bundle: URL) throws -> URL {
        let files = FileManager.default
        // On the same disk as the app, which the exchange needs.
        let folder = try files.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        do {
            let copy = folder.appending(path: "Span.app")
            try files.copyItem(at: app(version), to: copy)
            try check(copy, is: version)
            guard renamex_np(copy.path, bundle.path, UInt32(RENAME_SWAP)) == 0 else {
                throw Problem("Span can’t change its copy in Applications.")
            }
            return folder
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }
}

/// Finds new versions, gets them ready in the background, and installs one when asked to.
@MainActor @Observable
final class Updater {
    enum Step: Equatable {
        case idle, checking
        case downloading(String), ready(String), installing(String)
    }
    /// Why this copy can't replace itself.
    enum Obstacle { case builtHere, misplaced, locked }

    private(set) var step = Step.idle
    /// Why the last thing someone asked for didn't work.
    private(set) var trouble: String?
    /// The version Span has just moved to, until that has been seen.
    private(set) var finished: String?
    private(set) var checked: Date?
    private(set) var current: String
    let obstacle: Obstacle?
    var automatic: Bool {
        didSet {
            defaults?.set(!automatic, forKey: "skipUpdateChecks")
            checkIfDue()
        }
    }
    var version: String? {
        switch step {
        case .ready(let version), .installing(let version): version
        default: nil
        }
    }
    var installing: Bool { if case .installing = step { true } else { false } }
    var working: Bool { step == .checking || installing || downloading }
    private var downloading: Bool { if case .downloading = step { true } else { false } }

    struct Place {
        var bundle: URL
        var folder: UpdateFolder
        var fetch: @Sendable (_ port: Int?, _ quiet: Bool) async throws -> Data = Updater.fetch
        var download: @Sendable (URL, _ port: Int?, _ quiet: Bool) async throws -> URL = Updater.download
        /// Starts whatever reopens Span, then quits.
        var reopen: @MainActor (URL) throws -> Void = Updater.reopen
    }
    private let place: Place?
    private let defaults: UserDefaults?
    private var due = Date.distantFuture
    private var launch: Task<Void, Never>?
    /// Span's own port while connected, so a check works on networks that block the site.
    @ObservationIgnored var port: () -> Int? = { nil }

    init(
        current: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev",
        place: Place? = nil, obstacle: Obstacle? = nil, defaults: UserDefaults? = nil
    ) {
        self.current = current
        self.place = obstacle == nil ? place : nil
        self.obstacle = obstacle
        self.defaults = defaults
        automatic = defaults?.bool(forKey: "skipUpdateChecks") != true
        checked = defaults?.object(forKey: "updatesChecked") as? Date
        settle()
    }

    static func live() -> Updater {
        let bundle = Bundle.main.bundleURL
        #if SHAX_DISTRIBUTION
            let obstacle: Obstacle? =
                if bundle.path.contains("/AppTranslocation/") { .misplaced }
                else if !FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path) { .locked }
                else { nil }
        #else
            let obstacle: Obstacle? = .builtHere
        #endif
        let folder = UpdateFolder(
            root: .cachesDirectory.appending(path: Distribution.Component.app.rawValue + "/Updates")
        ) { try Distribution.verifyUpdate($0) }
        return Updater(place: Place(bundle: bundle, folder: folder), obstacle: obstacle, defaults: .standard)
    }

    /// Notice how the last update ended, and remove the version it replaced.
    private func settle() {
        guard let defaults, let earlier = defaults.string(forKey: "updatedFrom") else { return }
        defaults.removeObject(forKey: "updatedFrom")
        if earlier == current { trouble = unfinished } else { finished = current }
        guard let old = defaults.string(forKey: "replacedCopy") else { return }
        defaults.removeObject(forKey: "replacedCopy")
        let folder = URL(filePath: old)
        // Only ever a folder macOS made for replacing something.
        guard folder.lastPathComponent.hasPrefix("NSIRD_") else { return }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: folder) }
    }

    private var unfinished: String { "The update didn’t finish. You still have \(current)." }

    /// Bring back a version that was ready when Span last quit.
    @discardableResult
    func start() -> Task<Void, Never> {
        let task = Task {
            guard let version = await waiting(), step == .idle else { return }
            step = .ready(version)
        }
        launch = task
        // Let the connection come back first.
        due = max(.now.addingTimeInterval(20), (checked ?? .distantPast).addingTimeInterval(86_400))
        return task
    }

    private func waiting() async -> String? {
        guard let place else { return nil }
        let current = current
        return await Task.detached(priority: .utility) { place.folder.waiting(after: current) }.value
    }

    /// Once a day, and an hour later if that didn't work.
    func checkIfDue() {
        guard automatic, place != nil, !working, Date.now >= due else { return }
        due = .now.addingTimeInterval(3_600)
        Task { await check(quietly: true) }
    }

    /// Finds the newest version and gets it ready. A quiet check keeps its problems to itself.
    func check(quietly: Bool = false) async {
        #if DEBUG
            if place == nil { return await pretendToCheck() }
        #endif
        guard let place, !working else { return }
        let before = step
        if !quietly { (step, trouble) = (.checking, nil) }
        var found: String?
        // Both work in the same folder.
        await launch?.value
        do {
            let release = try Release(await place.fetch(port(), quietly))
            // Someone may have started an update in the meantime.
            guard step == (quietly ? before : .checking) else { return }
            checked = .now
            due = .now.addingTimeInterval(86_400)
            defaults?.set(checked, forKey: "updatesChecked")
            guard Release.isNewer(release.version, than: current), release.runsHere else {
                step = .idle
                // Also drops a version that was withdrawn.
                await Task.detached(priority: .utility) { place.folder.keep(nil) }.value
                return
            }
            found = release.version
            if before != .ready(release.version) { step = .downloading(release.version) }
            if await waiting() == release.version {
                if !installing { step = .ready(release.version) }
                return
            }
            guard !installing else { return }
            step = .downloading(release.version)
            let zip = try await place.download(release.download, port(), quietly)
            try await Task.detached(priority: .utility) {
                defer { try? FileManager.default.removeItem(at: zip) }
                try place.folder.unpack(zip, release)
                place.folder.keep(release.version)
            }.value
            (step, trouble) = (.ready(release.version), nil)
        } catch {
            due = .now.addingTimeInterval(3_600)
            // Until it finds something, a quiet check leaves no trace.
            guard !installing, !quietly || found != nil else { return }
            step = await waiting().map(Step.ready) ?? .idle
            guard !quietly else { return }
            trouble =
                found.map { "Span couldn’t get \($0) ready. Try again later." }
                ?? "Span couldn’t check. Try again when you’re online."
        }
    }

    /// The one click. Span closes for a few seconds and comes back as the new version.
    func install() {
        #if DEBUG
            if place == nil { return pretend() }
        #endif
        guard case .ready(let version) = step, let place else { return }
        (step, trouble) = (.installing(version), nil)
        Task {
            do {
                let old = try await Task.detached(priority: .userInitiated) {
                    try place.folder.install(version, over: place.bundle)
                }.value
                defaults?.set(current, forKey: "updatedFrom")
                defaults?.set(old.path, forKey: "replacedCopy")
            } catch {
                // A copy that is no longer intact is gone now, and the next check gets another.
                step = await waiting().map(Step.ready) ?? .idle
                trouble = unfinished
                return
            }
            do { try place.reopen(place.bundle) } catch { trouble = "Quit Span and open it again to finish." }
        }
    }

    func seen() { finished = nil }

    #if DEBUG
        /// The demo and the exported images show each step without touching anything.
        func show(_ step: Step, trouble: String? = nil, finished: String? = nil, checked: Date? = nil) {
            (self.step, self.trouble, self.finished, self.checked) = (step, trouble, finished, checked)
        }
        private func pretendToCheck() async {
            guard !working else { return }
            var parts = current.split(separator: ".").compactMap { Int($0) }
            guard parts.count == 3 else { return }
            parts = [parts[0], parts[1] + 1, 0]
            let next = parts.map(String.init).joined(separator: ".")
            for step in [Step.checking, .downloading(next)] {
                show(step, checked: checked)
                try? await Task.sleep(for: .seconds(1.5))
            }
            show(.ready(next), checked: .now)
        }
        private func pretend() {
            guard case .ready(let version) = step else { return }
            step = .installing(version)
            Task {
                try? await Task.sleep(for: .seconds(2.5))
                current = version
                show(.idle, finished: version, checked: .now)
            }
        }
    #endif

    // MARK: Network

    private nonisolated static func session(_ port: Int?, quiet: Bool) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpAdditionalHeaders = ["User-Agent": "Span"]
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 1_800
        // Low Data Mode only gets what someone asks for.
        configuration.allowsConstrainedNetworkAccess = !quiet
        if let port {
            configuration.connectionProxyDictionary = [
                kCFNetworkProxiesHTTPSEnable: 1, kCFNetworkProxiesHTTPSProxy: "127.0.0.1",
                kCFNetworkProxiesHTTPSPort: port,
            ]
        }
        return URLSession(configuration: configuration, delegate: HTTPSOnly(), delegateQueue: nil)
    }

    private nonisolated static func accept(_ response: URLResponse) throws {
        guard (response as? HTTPURLResponse)?.statusCode == 200,
            response.expectedContentLength <= UpdateFolder.limit
        else { throw Problem("The download isn’t available.") }
    }

    nonisolated static func fetch(port: Int?, quiet: Bool) async throws -> Data {
        let session = session(port, quiet: quiet)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(from: Release.feed)
        try accept(response)
        return data
    }

    nonisolated static func download(_ url: URL, port: Int?, quiet: Bool) async throws -> URL {
        let session = session(port, quiet: quiet)
        defer { session.finishTasksAndInvalidate() }
        let (file, response) = try await session.download(from: url)
        do { try accept(response) } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
        return file
    }

    // MARK: Reopening

    /// Set while a new version takes over, so it comes back the way this one was.
    private static let hiddenKey = "reopenHidden"

    static func reopen(_ bundle: URL) throws {
        let hidden = !NSApp.windows.contains { $0.canBecomeMain && ($0.isVisible || $0.isMiniaturized) }
        UserDefaults.standard.set(hidden, forKey: hiddenKey)
        let shell = Process()
        shell.executableURL = URL(filePath: "/bin/sh")
        // Waits for this copy to quit. The paths are arguments, never part of the script.
        shell.arguments = [
            "-c",
            """
            tries=0
            while /bin/kill -0 "$1" 2>/dev/null && [ $tries -lt 300 ]; do /bin/sleep 0.1; tries=$((tries + 1)); done
            /bin/sleep 0.2
            exec /usr/bin/open $3 "$2"
            """, "sh", String(ProcessInfo.processInfo.processIdentifier), bundle.path, hidden ? "-g" : "",
        ]
        shell.standardInput = FileHandle.nullDevice
        shell.standardOutput = FileHandle.nullDevice
        shell.standardError = FileHandle.nullDevice
        try shell.run()
        NSApp.terminate(nil)
    }

    /// Whether Span was only in the menu bar when it updated. Answers once.
    static func reopenedHidden() -> Bool {
        defer { UserDefaults.standard.removeObject(forKey: hiddenKey) }
        return UserDefaults.standard.bool(forKey: hiddenKey)
    }
}
