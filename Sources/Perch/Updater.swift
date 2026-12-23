import AppKit
import os
import Security

/// Keeps an installed Perch on the newest GitHub release. Thirty seconds after launch, then every 6 hours, it asks
/// GitHub for the latest release. When that's newer it downloads the release's Perch.zip and installs the app inside
/// only if it passes this copy's own designated requirement (same bundle id, same certificate), the check macOS uses
/// to carry Full Disk Access and the other grants over. It swaps the app in place once `idle`, then relaunches.
/// The strip's menu can also check right away (`checkNow`), which asks before it installs.
final class Updater {
    /// Whether a relaunch would lose nothing: no panel, send, staged file, capture or setup window.
    var idle: () -> Bool = { true }
    /// This copy's version, or nil for a build from a checkout, which keeps Info.plist's 0.1 and never updates. Only CI
    /// (and installs from a release) stamp a version.
    let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap { $0 == "0.1" ? nil : $0 }
    /// The release turned down in `checkNow`, which the timed check then leaves alone. A later one installs as usual.
    private var declined: String? {
        get { UserDefaults.standard.string(forKey: "declinedUpdate") }
        set { UserDefaults.standard.set(newValue, forKey: "declinedUpdate") }
    }
    private var installing: Task<Void, Error>?
    private let log = Logger(subsystem: "com.justinbadua.perch", category: "update")

    func start() {
        guard let version else { return }
        Task {
            try? await Task.sleep(for: .seconds(30))
            while true {
                do {
                    let tag = try await latest()
                    if Self.installsItself(tag, over: version, declined: declined) { try await install(tag) }
                } catch { log.error("Update failed: \(error, privacy: .public)") }
                try? await Task.sleep(for: .seconds(6 * 3600))
            }
        }
    }

    /// Check for Updates in the strip's menu: offers a newer release, or says this copy is the latest or what went wrong.
    func checkNow() {
        guard let version else { return }
        Task {
            do {
                let tag = try await latest()
                guard Self.isNewer(tag, than: version) else {
                    _ = show("Perch is up to date", "Version \(version) is the latest.")
                    return
                }
                let next = idle() ? "Perch will close and reopen by itself." : "Perch will update once its windows are closed and your drafts are sent or cleared."
                let wanted = show("Perch \(tag.trimmingPrefix("v")) is available", "You have \(version). \(next)", buttons: "Update", "Later")
                declined = wanted ? nil : tag
                if wanted { try await install(tag, poll: .seconds(1)) } else { installing?.cancel() }
            } catch {
                _ = show("Perch couldn't update", error.localizedDescription)
            }
        }
    }

    /// Shows an alert in front of every app. True for its first button.
    private func show(_ title: String, _ text: String, buttons: String...) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        for button in buttons { alert.addButton(withTitle: button) }
        NSApp.activate()
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// One install at a time: a second joins the one in flight, which may be waiting for `idle`. Returns if it's cancelled.
    private func install(_ tag: String, poll: Duration = .seconds(30)) async throws {
        let task = installing ?? Task { try await update(to: tag, poll: poll) }
        installing = task
        let result = await task.result
        if installing == task { installing = nil }
        if !task.isCancelled { try result.get() }
    }

    /// The newest release's tag, "v1.10".
    private func latest() async throws -> String {
        struct Release: Decodable { let tag_name: String }
        let url = URL(string: "https://api.github.com/repos/justinbaduaa/perch/releases/latest")!
        return try JSONDecoder().decode(Release.self, from: try await URLSession.shared.data(from: url).0).tag_name
    }

    /// Whether the timed check installs the release tagged `tag` without asking.
    static func installsItself(_ tag: String, over version: String, declined: String?) -> Bool {
        isNewer(tag, than: version) && tag != declined
    }

    /// Whether the release tagged `tag` ("v1.10") is later than `version` ("1.9").
    static func isNewer(_ tag: String, than version: String) -> Bool {
        String(tag.trimmingPrefix("v")).compare(version, options: .numeric) == .orderedDescending
    }

    /// Installs the release tagged `tag` over this copy and relaunches, looking for an `idle` moment every `poll`.
    private func update(to tag: String, poll: Duration) async throws {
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

        while !idle() { try await Task.sleep(for: poll) }
        try Task.checkCancellation()  // turned down while it downloaded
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
