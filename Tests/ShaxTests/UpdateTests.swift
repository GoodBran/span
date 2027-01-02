import CryptoKit
import Foundation
import ShaxKit
import Testing

@testable import Shax

/// Exercises the real download folder, archive and exchange with small stand-ins for Span.
@MainActor
struct UpdateTests {
    private final class Lab {
        let root = FileManager.default.temporaryDirectory.appending(path: "span-updates-" + UUID().uuidString)
        let name = "span-updates-" + UUID().uuidString
        let defaults: UserDefaults
        var bundle: URL { root.appending(path: "Applications/Span.app") }
        var store: URL { root.appending(path: "Updates") }
        init() { defaults = UserDefaults(suiteName: name)! }
        deinit {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }

        func app(_ version: String, at place: URL, signed: Bool = true) throws {
            let contents = place.appending(path: "Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0
            ).write(to: contents.appending(path: "Info.plist"))
            if signed { try Data().write(to: contents.appending(path: "signed")) }
        }
        func zip(_ version: String, signed: Bool = true) throws -> URL {
            let folder = root.appending(path: "zip-" + UUID().uuidString)
            try app(version, at: folder.appending(path: "Span.app"), signed: signed)
            let zip = folder.appending(path: "Span.zip")
            let ditto = Process()
            ditto.executableURL = URL(filePath: "/usr/bin/ditto")
            ditto.arguments = ["-c", "-k", "--keepParent", folder.appending(path: "Span.app").path, zip.path]
            try ditto.run()
            ditto.waitUntilExit()
            return zip
        }
        static func version(_ app: URL) -> String? {
            NSDictionary(contentsOf: app.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String
        }
        var folder: UpdateFolder {
            UpdateFolder(root: store) {
                guard FileManager.default.fileExists(atPath: $0.appending(path: "Contents/signed").path) else {
                    throw Problem("Not signed")
                }
            }
        }
    }

    nonisolated private static func feed(_ version: String, _ zip: URL, system: String = "15.0") throws -> Data {
        let hash = SHA256.hash(data: try Data(contentsOf: zip)).map { String(format: "%02x", $0) }.joined()
        return Data(#"{"version":"\#(version)","sha256":"\#(hash)","system":"\#(system)"}"#.utf8)
    }

    private func updater(
        _ lab: Lab, current: String = "0.7.1", offering version: String, _ zip: URL, feed: Data? = nil,
        downloads: Counter = Counter(), reopened: @escaping @MainActor (URL) throws -> Void = { _ in }
    ) throws -> Updater {
        let feed = try feed ?? Self.feed(version, zip)
        let place = Updater.Place(
            bundle: lab.bundle, folder: lab.folder, fetch: { _, _ in feed },
            download: { _, _, _ in
                await downloads.add()
                let copy = zip.deletingLastPathComponent().appending(path: UUID().uuidString)
                try FileManager.default.copyItem(at: zip, to: copy)
                return copy
            }, reopen: reopened)
        return Updater(current: current, place: place, defaults: lab.defaults)
    }
    actor Counter {
        private(set) var count = 0
        func add() { count += 1 }
    }
    private func settle(_ updates: Updater) async throws {
        for _ in 0..<200 where updates.installing { try await Task.sleep(for: .milliseconds(20)) }
    }

    @Test func oneClickReplacesTheAppAndSaysSoAfterwards() async throws {
        let lab = Lab()
        try lab.app("0.7.1", at: lab.bundle)
        var reopened = [String?]()
        let updates = try updater(lab, offering: "0.8.0", lab.zip("0.8.0")) { reopened.append(Lab.version($0)) }
        await updates.check()
        #expect(updates.step == .ready("0.8.0") && updates.trouble == nil && updates.checked != nil)
        #expect(Lab.version(lab.bundle) == "0.7.1", "Nothing changes before the click")
        updates.install()
        for _ in 0..<200 where reopened.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(reopened == ["0.8.0"])

        let old = try #require(lab.defaults.string(forKey: "replacedCopy"))
        #expect(Lab.version(URL(filePath: old).appending(path: "Span.app")) == "0.7.1")
        let next = Updater(
            current: "0.8.0", place: .init(bundle: lab.bundle, folder: lab.folder), defaults: lab.defaults)
        #expect(next.finished == "0.8.0" && next.trouble == nil)
        await next.start().value
        #expect(next.step == .idle)
        for _ in 0..<100 where FileManager.default.fileExists(atPath: old) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!FileManager.default.fileExists(atPath: old))
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.store.path).isEmpty)
        // Said once.
        #expect(Updater(current: "0.8.0", defaults: lab.defaults).finished == nil)
    }

    @Test func aReadyVersionSurvivesQuittingAndIsntDownloadedAgain() async throws {
        let lab = Lab()
        let downloads = Counter()
        let zip = try lab.zip("0.8.0")
        try await updater(lab, offering: "0.8.0", zip, downloads: downloads).check(quietly: true)
        let later = try updater(lab, offering: "0.8.0", zip, downloads: downloads)
        await later.start().value
        #expect(later.step == .ready("0.8.0"))
        await later.check()
        #expect(later.step == .ready("0.8.0"))
        #expect(await downloads.count == 1)
        // A newer one takes its place, and a withdrawn one goes away.
        let newer = try updater(lab, offering: "0.8.1", lab.zip("0.8.1"))
        await newer.start().value
        await newer.check(quietly: true)
        #expect(newer.step == .ready("0.8.1"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.store.path) == ["0.8.1"])
        let withdrawn = try updater(lab, offering: "0.7.1", zip)
        await withdrawn.start().value
        await withdrawn.check(quietly: true)
        #expect(withdrawn.step == .idle)
        #expect(try FileManager.default.contentsOfDirectory(atPath: lab.store.path).isEmpty)
    }

    @Test func badDownloadsAreThrownAway() async throws {
        let lab = Lab()
        let good = try lab.zip("0.8.0")
        let wrongHash = Data(#"{"version":"0.8.0","sha256":"\#(String(repeating: "0", count: 64))","system":"15.0"}"#.utf8)
        let unsigned = try lab.zip("0.8.0", signed: false)
        for updates in [
            try updater(lab, offering: "0.8.0", good, feed: wrongHash),
            try updater(lab, offering: "0.8.0", unsigned),
            // The archive holds another version than the website said.
            try updater(lab, offering: "0.9.0", good),
        ] {
            await updates.check(quietly: true)
            #expect(updates.step == .idle && updates.trouble == nil, "A quiet check keeps problems to itself")
            await updates.check()
            #expect(updates.step == .idle && updates.trouble != nil)
            #expect((try? FileManager.default.contentsOfDirectory(atPath: lab.store.path)) ?? [] == [])
        }
    }

    @Test func anUpdateCanCrossIntoDoubleDigitMinorVersions() async throws {
        let lab = Lab()
        let updates = try updater(lab, current: "0.9.1", offering: "0.10.0", lab.zip("0.10.0"))
        await updates.check()
        #expect(updates.step == .ready("0.10.0") && updates.trouble == nil)
    }

    @Test func olderOrUnsupportedVersionsAreIgnored() async throws {
        let lab = Lab()
        let zip = try lab.zip("0.8.0")
        for (current, system) in [("0.8.0", "15.0"), ("0.10.0", "15.0"), ("0.7.1", "99.0")] {
            let updates = try updater(
                lab, current: current, offering: "0.8.0", zip, feed: Self.feed("0.8.0", zip, system: system))
            await updates.check()
            #expect(updates.step == .idle && updates.trouble == nil && updates.checked != nil)
        }
        for version in ["../0.8.0", "0.8", "0.8.0/..", "v0.8.0"] {
            #expect(throws: (any Error).self) { try Release(Self.feed(version, zip)) }
        }
    }

    @Test func aFailedExchangeLeavesTheAppAlone() async throws {
        let lab = Lab()
        try lab.app("0.7.1", at: lab.bundle)
        let updates = try updater(lab, offering: "0.8.0", lab.zip("0.8.0")) { _ in Issue.record("Must not reopen") }
        await updates.check()
        let parent = lab.bundle.deletingLastPathComponent().path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent)
        updates.install()
        try await settle(updates)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent)
        #expect(updates.step == .ready("0.8.0"))
        #expect(updates.trouble == "The update didn’t finish. You still have 0.7.1.")
        #expect(Lab.version(lab.bundle) == "0.7.1")
        #expect(lab.defaults.string(forKey: "updatedFrom") == nil)

        // A copy changed after its download is never installed.
        try FileManager.default.removeItem(at: lab.store.appending(path: "0.8.0/Span.app/Contents/signed"))
        updates.install()
        try await settle(updates)
        #expect(updates.step == .idle && updates.trouble != nil && Lab.version(lab.bundle) == "0.7.1")
    }

    @Test func checksFollowTheSwitch() async throws {
        let lab = Lab()
        let updates = try updater(lab, offering: "0.8.0", lab.zip("0.8.0"))
        updates.checkIfDue()
        #expect(updates.step == .idle, "Waits for the start")
        updates.automatic = false
        #expect(Updater(defaults: lab.defaults).automatic == false)
        let built = Updater(place: .init(bundle: lab.bundle, folder: lab.folder), obstacle: .builtHere)
        await built.start().value
        built.install()
        #expect(built.step == .idle)
        #expect(UpdateSettings.day(.now) == "today")
        #expect(UpdateSettings.day(.now.addingTimeInterval(-86_400)) == "yesterday")
    }

    @Test func sharingAsksNothingDuringAnUpdate() {
        let model = AppModel(settings: samplePrefs())
        model.updates.show(.ready("0.8.0"))
        model.panel = .details
        model.installUpdate()
        #expect(model.updates.step == .ready("0.8.0"), "An open sheet would keep Span from quitting")
        model.panel = nil
        model.installUpdate()
        #expect(model.updates.installing)
    }
}
