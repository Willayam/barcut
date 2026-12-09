import AppKit
import OSLog
import Security

private let updateLogger = Logger(subsystem: "com.williamlarsten.BarCut", category: "update")

/// A dotted release number such as 1.2.3. Git tags carry a leading v.
struct ReleaseVersion: Comparable, CustomStringConvertible {
    private let parts: [Int]

    init?(_ text: String) {
        let fields = (text.hasPrefix("v") ? text.dropFirst() : Substring(text))
            .split(separator: ".", omittingEmptySubsequences: false)
        let parts = fields.compactMap { field in
            field.allSatisfy { ("0"..."9").contains($0) } ? Int(field) : nil
        }
        guard !fields.isEmpty, parts.count == fields.count else { return nil }
        self.parts = parts
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    /// A missing field counts as zero, so 1.2 and 1.2.0 are the same release.
    private func part(_ index: Int) -> Int { index < parts.count ? parts[index] : 0 }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) where lhs.part(index) != rhs.part(index) {
            return lhs.part(index) < rhs.part(index)
        }
        return false
    }

    static func == (lhs: Self, rhs: Self) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// The fields BarCut reads from GitHub's description of the latest release.
struct LatestRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let url: URL

        enum CodingKeys: String, CodingKey {
            case name
            case url = "browser_download_url"
        }
    }

    let tag: String
    let assets: [Asset]

    enum CodingKeys: String, CodingKey {
        case tag = "tag_name"
        case assets
    }

    var version: ReleaseVersion? { ReleaseVersion(tag) }
    /// The same zip that install.sh downloads.
    var archive: URL? { assets.first { $0.name == "BarCut.zip" }?.url }
}

enum UpdateError: Error {
    case feedUnavailable
    case releaseUnreadable
    case unpackFailed
    case archiveHasNoApp
    case signedBySomeoneElse
    case notNewer
    case needsNewerSystem
}

/// Replaces BarCut with the latest release while nothing is open, then starts the new copy.
///
/// The trust check is the code signature. A download is installed only when it satisfies the
/// running app's own designated requirement, which for a release names the bundle identifier and
/// the Developer ID team, and is notarized if the running app is. The feed and the download
/// location decide nothing.
@MainActor
final class Updater {
    private static let releaseFeed = URL(string: "https://api.github.com/repos/Willayam/barcut/releases/latest")!
    private static let checkInterval: TimeInterval = 24 * 60 * 60
    private static let idleRetryInterval: TimeInterval = 20

    private let feed: URL
    private let app = Bundle.main.bundleURL
    private let isIdle: () -> Bool
    /// Set while updates are on. Every download must satisfy all of them.
    private var trust: [SecRequirement] = []
    private var scheduler: NSBackgroundActivityScheduler?
    private var check: Task<Void, Never>?
    /// A verified newer BarCut, waiting for a moment when replacing the app interrupts nothing.
    private var staged: URL?
    private var idleRetry: Timer?

    init(isIdle: @escaping () -> Bool) {
        self.isIdle = isIdle
        feed = ProcessInfo.processInfo.environment["BARCUT_UPDATE_FEED"].flatMap(URL.init(string:)) ?? Self.releaseFeed
    }

    func start() {
        guard scheduler == nil else { return }
        trust = CodeSignature.requirementsForUpdates()
        guard !trust.isEmpty, Self.version(of: app) != nil else {
            updateLogger.notice("updates are off for this build because it has no release signature")
            return
        }
        guard canReplaceApp else {
            updateLogger.notice("updates are off because \(self.app.path, privacy: .public) cannot be replaced")
            return
        }

        let scheduler = NSBackgroundActivityScheduler(identifier: "com.williamlarsten.BarCut.update")
        scheduler.repeats = true
        scheduler.interval = Self.checkInterval
        scheduler.schedule { [weak self] completion in
            Task { @MainActor in
                self?.checkForUpdate()
                await self?.check?.value
                completion(.finished)
            }
        }
        self.scheduler = scheduler
        // The scheduler waits a day before its first run.
        checkForUpdate()
    }

    func stop() {
        scheduler?.invalidate()
        scheduler = nil
        check?.cancel()
        check = nil
        discardStaged()
    }

    /// False for a copy macOS runs from a read-only quarantine location, or one another user installed.
    private var canReplaceApp: Bool {
        !app.path.contains("/AppTranslocation/")
            && FileManager.default.isWritableFile(atPath: app.path)
            && FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path)
    }

    private static func version(of app: URL) -> ReleaseVersion? {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return (info?["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init)
    }

    private func checkForUpdate() {
        guard check == nil, staged == nil, let current = Self.version(of: app) else { return }
        let trust = trust
        check = Task { [weak self] in
            guard let self else { return }
            // A cancelled check has already been let go of, and a later one may be in its place.
            defer { if !Task.isCancelled { self.check = nil } }
            do {
                guard let update = try await self.downloadUpdate(newerThan: current, trusting: trust) else { return }
                guard !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: update.deletingLastPathComponent())
                    return
                }
                self.staged = update
                self.installWhenIdle()
            } catch is CancellationError {
            } catch {
                updateLogger.notice("update check failed: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Returns the unpacked, verified app, or nil when the latest release is not newer.
    private func downloadUpdate(newerThan current: ReleaseVersion, trusting trust: [SecRequirement]) async throws -> URL? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: feed)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (description, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.feedUnavailable }
        let release = try JSONDecoder().decode(LatestRelease.self, from: description)
        guard let version = release.version, let archive = release.archive else { throw UpdateError.releaseUnreadable }
        guard version > current else { return nil }
        updateLogger.notice("downloading \(version.description, privacy: .public) to replace \(current.description, privacy: .public)")

        // A folder on the app's own volume, so the replacement is a rename.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let (download, _) = try await session.download(from: archive)
            let zip = work.appendingPathComponent("BarCut.zip")
            try FileManager.default.moveItem(at: download, to: zip)
            try await Self.unpack(zip, into: work)
            try FileManager.default.removeItem(at: zip)

            let candidate = work.appendingPathComponent("BarCut.app")
            try Self.verify(candidate, newerThan: current, trusting: trust)
            return candidate
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private static func unpack(_ zip: URL, into folder: URL) async throws {
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            ditto.terminationHandler = { finished in
                if finished.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: UpdateError.unpackFailed)
                }
            }
            do {
                try ditto.run()
            } catch {
                ditto.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    private static func verify(_ candidate: URL, newerThan current: ReleaseVersion, trusting trust: [SecRequirement]) throws {
        // A link would let the archive point the check at a signed app somewhere else on disk.
        let kind = try candidate.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard kind.isDirectory == true, kind.isSymbolicLink != true else { throw UpdateError.archiveHasNoApp }
        guard CodeSignature.app(at: candidate, satisfies: trust) else { throw UpdateError.signedBySomeoneElse }
        // Info.plist is under the signature just checked. An older signed release must not come back as an update.
        guard let version = version(of: candidate), version > current else { throw UpdateError.notNewer }
        // The old copy is gone once the new one is in place, so the new one has to be able to start.
        let info = NSDictionary(contentsOf: candidate.appendingPathComponent("Contents/Info.plist"))
        if let minimum = (info?["LSMinimumSystemVersion"] as? String).flatMap(ReleaseVersion.init) {
            let system = ProcessInfo.processInfo.operatingSystemVersion
            guard let running = ReleaseVersion("\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"),
                  minimum <= running else { throw UpdateError.needsNewerSystem }
        }
    }

    private func installWhenIdle() {
        guard let staged else { return }
        guard isIdle() else {
            if idleRetry == nil {
                idleRetry = Timer.scheduledTimer(withTimeInterval: Self.idleRetryInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.installWhenIdle() }
                }
            }
            return
        }
        do {
            // The wait can be long. The staged copy sits in a temporary folder, and the app on
            // disk may have been replaced by hand since, so both are checked again.
            guard let onDisk = Self.version(of: app) else { throw UpdateError.notNewer }
            try Self.verify(staged, newerThan: onDisk, trusting: trust)
            _ = try FileManager.default.replaceItemAt(app, withItemAt: staged)
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
            self.staged = nil
            try relaunch()
        } catch {
            updateLogger.notice("update could not be installed: \(String(describing: error), privacy: .public)")
            discardStaged()
        }
    }

    private func discardStaged() {
        idleRetry?.invalidate()
        idleRetry = nil
        if let staged {
            try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
        }
        staged = nil
    }

    /// Only one BarCut runs at a time, so the new copy starts after this one has gone.
    private func relaunch() throws {
        let overrides = ProcessInfo.processInfo.environment
            .filter { $0.key.hasPrefix("BARCUT_") }
            .flatMap { ["--env", "\($0.key)=\($0.value)"] }
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        // -n starts the new copy even if the system still lists the old one, and -g keeps it from
        // taking the keyboard from the app in front.
        waiter.arguments = [
            "-c",
            #"pid=$1; shift; while kill -0 "$pid" 2>/dev/null; do sleep 0.2; done; /usr/bin/open -n -g "$@" || { sleep 2; /usr/bin/open -n -g "$@"; }"#,
            "sh",
            String(ProcessInfo.processInfo.processIdentifier),
            app.path
        ] + overrides
        try waiter.run()
        updateLogger.notice("installed an update, restarting")
        NSApplication.shared.terminate(nil)
    }
}

private enum CodeSignature {
    private static let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        .union(.enforceRevocationChecks)

    /// What an update must satisfy: the running app's own designated requirement, and notarization
    /// if the running app has it, so an update is never trusted less than the copy it replaces.
    /// Empty for an ad hoc build, whose requirement names one exact binary and can never match an update.
    static func requirementsForUpdates() -> [SecRequirement] {
        var running: SecCode?
        var onDisk: SecStaticCode?
        var information: CFDictionary?
        var designated: SecRequirement?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess,
              let flags = (information as? [String: Any])?[kSecCodeInfoFlags as String] as? NSNumber,
              flags.uint32Value & SecCodeSignatureFlags.adhoc.rawValue == 0,
              SecCodeCopyDesignatedRequirement(onDisk, [], &designated) == errSecSuccess, let designated
        else { return [] }

        var notarized: SecRequirement?
        guard SecRequirementCreateWithString("notarized" as CFString, [], &notarized) == errSecSuccess, let notarized,
              SecStaticCodeCheckValidity(onDisk, [], notarized) == errSecSuccess
        else { return [designated] }
        return [designated, notarized]
    }

    static func app(at url: URL, satisfies requirements: [SecRequirement]) -> Bool {
        var code: SecStaticCode?
        guard !requirements.isEmpty,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return requirements.allSatisfy { SecStaticCodeCheckValidity(code, strict, $0) == errSecSuccess }
    }
}
