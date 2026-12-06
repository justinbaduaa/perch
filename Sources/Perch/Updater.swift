import AppKit
import os
import Security

/// Keeps an installed Perch on the newest GitHub release. Thirty seconds after launch, then every 6 hours, it asks
/// GitHub for the latest release. When that's newer it downloads the release's Perch.zip and installs the app inside
/// only if it passes this copy's own designated requirement (same bundle id, same certificate), the check macOS uses
/// to carry Full Disk Access and the other grants over. It swaps the app in place once `idle`, then relaunches.
/// The strip's menu can also check right away (`checkNow`).
final class Updater {
    /// Whether a relaunch would lose nothing: no panel, send, staged file, capture or setup window.
    var idle: () -> Bool = { true }
    /// This copy's version, or nil for a build from a checkout, which keeps Info.plist's 0.1 and never updates. Only CI
    /// (and installs from a release) stamp a version.
    let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0 == "0.1" ? nil : $0 }
    private var checking: Task<Void, Error>?
    private let log = Logger(subsystem: "com.justinbadua.perch", category: "update")

    func start() {
        guard version != nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(30))
            while true {
                do { try await check() } catch { log.error("Update failed: \(error, privacy: .public)") }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// Check for Updates in the strip's menu. A newer release installs and relaunches as the timed check does, otherwise
    /// an alert says this copy is the latest or why the update failed.
    func checkNow() {
        guard let version else { return }
        Task {
            let alert = NSAlert()
            do {
                try await check()
                alert.messageText = "Perch is up to date"
                alert.informativeText = "Version \(version) is the latest."
            } catch {
                alert.messageText = "Perch couldn't update"
                alert.informativeText = error.localizedDescription
            }
            NSApp.activate()
            alert.runModal()
        }
    }

    /// One check at a time: a second joins the one in flight, which may be waiting for `idle`.
    private func check() async throws {
        if let checking { return try await checking.value }
        guard let version else { return }
        let task = Task { try await update(from: version) }
        checking = task
        defer { checking = nil }
        try await task.value
    }

    /// Whether the release tagged `tag` ("v1.10") is later than `version` ("1.9").
    static func isNewer(_ tag: String, than version: String) -> Bool {
        String(tag.trimmingPrefix("v")).compare(version, options: .numeric) == .orderedDescending
    }

    /// Installs the latest release over this copy and relaunches, or returns when this copy is the latest.
    private func update(from current: String) async throws {
        struct Release: Decodable { let tag_name: String }
        let latest = URL(string: "https://api.github.com/repos/justinbaduaa/perch/releases/latest")!
        let tag = try JSONDecoder().decode(Release.self, from: try await URLSession.shared.data(from: latest).0).tag_name
        guard Self.isNewer(tag, than: current) else { return }

        let here = Bundle.main.bundleURL
        // On the app's own volume, so the swap is a rename.
        let work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: here, create: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let zip = URL(string: "https://github.com/justinbaduaa/perch/releases/download/\(tag)/Perch.zip")!
        let (download, _) = try await URLSession.shared.download(from: zip)
        defer { try? FileManager.default.removeItem(at: download) }
        try await Self.run("/usr/bin/ditto", "-x", "-k", download.path, work.path)
        let app = work.appending(path: "Perch.app")
        try Self.checkSigner(of: app)

        while !idle() { try await Task.sleep(for: .seconds(30)) }
        _ = try FileManager.default.replaceItemAt(here, withItemAt: app)
        log.notice("Updated to \(tag, privacy: .public)")
        try? FileManager.default.removeItem(at: work)  // the defers don't run past terminate
        // Opens the new copy once this process has exited, so two Perches never share the menu bar.
        let relaunch = Process()
        relaunch.executableURL = URL(filePath: "/bin/sh")
        relaunch.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.2; done; open \"$0\"", here.path]
        try relaunch.run()
        NSApp.terminate(nil)
    }

    /// Throws unless `app` meets this running copy's designated requirement.
    private static func checkSigner(of app: URL) throws {
        var me: SecCode?, mine: SecStaticCode?, requirement: SecRequirement?, theirs: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(app as CFURL, [], &theirs) == errSecSuccess, let theirs else {
            throw Failure(errorDescription: "Couldn't read the code signatures.")
        }
        let status = SecStaticCodeCheckValidity(theirs, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement)
        guard status == errSecSuccess else { throw Failure(errorDescription: "The download isn't signed by Perch (\(status)).") }
    }

    private static func run(_ tool: String, _ arguments: String...) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(filePath: tool)
            p.arguments = arguments
            p.terminationHandler = { p in
                p.terminationStatus == 0 ? done.resume() : done.resume(throwing: Failure(errorDescription: "\(tool) exited \(p.terminationStatus)."))
            }
            do { try p.run() } catch { done.resume(throwing: error) }
        }
    }

    struct Failure: LocalizedError { let errorDescription: String? }
}
