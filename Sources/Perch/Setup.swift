import AppKit
import AVFoundation
import Contacts
import SwiftUI
import UserNotifications

/// Only reading conversations and sending messages belong in the first-run flow.
enum Access: CaseIterable, Identifiable {
    case fullDisk, contacts, messages, accessibility, notifications, microphone, screen

    var id: Self { self }

    var title: String {
        switch self {
        case .fullDisk: "Full Disk Access"
        case .contacts: "Contacts"
        case .messages: "Messages"
        case .accessibility: "Accessibility"
        case .notifications: "Notifications"
        case .microphone: "Microphone"
        case .screen: "Screen Recording"
        }
    }

    var symbol: String {
        switch self {
        case .fullDisk: "lock"
        case .contacts: "person.crop.circle"
        case .messages: "message"
        case .accessibility: "accessibility"
        case .notifications: "bell"
        case .microphone: "mic"
        case .screen: "record.circle"
        }
    }

    /// Asked for in Settings rather than in a prompt over the window.
    var inSettings: Bool { self == .fullDisk || self == .accessibility || self == .screen }

    /// Its pane in System Settings, where a refused grant can be changed.
    var settings: URL {
        let privacy = "x-apple.systempreferences:com.apple.preference.security?"
        let link = switch self {
        case .fullDisk: privacy + "Privacy_AllFiles"
        case .contacts: privacy + "Privacy_Contacts"
        case .messages: privacy + "Privacy_Automation"
        case .accessibility: privacy + "Privacy_Accessibility"
        case .notifications: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")"
        case .microphone: privacy + "Privacy_Microphone"
        case .screen: privacy + "Privacy_ScreenCapture"
        }
        return URL(string: link)!
    }
}

enum SetupStep {
    case read, send, ready

    init(granted: Set<Access>) {
        if !granted.contains(.fullDisk) { self = .read }
        else if !granted.contains(.messages) { self = .send }
        else { self = .ready }
    }

    func opensOnLaunch(dismissed: Bool) -> Bool {
        self == .read || self == .send && !dismissed
    }
}

@Observable final class Permissions {
    private(set) var granted: Set<Access> = []
    /// Contacts were just allowed, so names and photos can load.
    @ObservationIgnored var onContacts: () -> Void = {}
    /// Prompted for since launch.
    @ObservationIgnored private var asked: Set<Access> = []

    var available: [Access] { Access.allCases.filter { $0 != .screen || !Recorder.usesCleanShot } }

    var step: SetupStep { SetupStep(granted: granted) }
    private(set) var requesting = false
    private(set) var automationDenied = false
    @ObservationIgnored private var revision = 0

    func refresh() async {
        guard !requesting else { return }
        revision += 1
        let check = revision
        var now: Set<Access> = []
        if MessagesDB.readable { now.insert(.fullDisk) }
        if CNContactStore.authorizationStatus(for: .contacts) == .authorized { now.insert(.contacts) }
        let status = await Self.messages(ask: false)
        if status == noErr { now.insert(.messages) }
        if AXIsProcessTrusted() { now.insert(.accessibility) }
        if await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized { now.insert(.notifications) }
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized { now.insert(.microphone) }
        if !Recorder.usesCleanShot && CGPreflightScreenCaptureAccess() { now.insert(.screen) }
        guard check == revision else { return }
        automationDenied = status == OSStatus(errAEEventNotPermitted)
        if now.contains(.contacts), !granted.contains(.contacts) { onContacts() }
        if now != granted { withAnimation(.smooth(duration: 0.25)) { granted = now } }
    }

    /// The first press shows macOS's prompt. Settings opens instead for Full Disk Access, which has none, for a
    /// grant refused before, which macOS won't prompt for again, and for a second press on a grant whose prompt
    /// only points to Settings.
    func request(_ access: Access) async {
        guard !requesting else { return }
        requesting = true
        revision += 1
        let refused = await refused(access)
        if access == .fullDisk || asked.contains(access) && access.inSettings || refused {
            NSWorkspace.shared.open(access.settings)
        } else {
            asked.insert(access)
            switch access {
            case .fullDisk: break
            case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts)
            case .messages: _ = await Self.messages(ask: true)
            case .accessibility:
                let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary  // kAXTrustedCheckOptionPrompt, which Swift 6 flags as shared state
                _ = AXIsProcessTrustedWithOptions(prompt)  // also lists Perch in the pane, switched off
            case .notifications: _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
            case .screen: _ = CGRequestScreenCaptureAccess()
            }
        }
        requesting = false
        await refresh()
    }

    private func refused(_ access: Access) async -> Bool {
        switch access {
        case .contacts: CNContactStore.authorizationStatus(for: .contacts) == .denied
        case .messages: await Self.messages(ask: false) == OSStatus(errAEEventNotPermitted)
        case .notifications: await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        case .microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .denied
        default: false
        }
    }

    /// Whether Perch may control Messages, which is how plain sends go out. Asking needs Messages running.
    private static func messages(ask: Bool) async -> OSStatus {
        let id = "com.apple.MobileSMS"
        if ask, NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: config)
            }
        }
        return await Task.detached {  // blocks while the prompt is up
            var target = AEAddressDesc()
            _ = id.withCString { AECreateDesc(DescType(typeApplicationBundleID), $0, strlen($0), &target) }
            defer { AEDisposeDesc(&target) }
            return AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
        }.value
    }
}

struct SetupView: View {
    let permissions: Permissions
    let openChats: () -> Void

    var body: some View {
        SetupPage(step: permissions.step, automationDenied: permissions.automationDenied, granted: permissions.granted,
                  available: permissions.available, request: { access in Task { await permissions.request(access) } },
                  openChats: openChats)
            .disabled(permissions.requesting)
            .task {
                while !Task.isCancelled {
                    await permissions.refresh()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
    }
}

struct SetupPage: View {
    let step: SetupStep
    let automationDenied: Bool
    let granted: Set<Access>
    let available: [Access]
    let request: (Access) -> Void
    let openChats: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                Text("Perch").font(.headline)
                Spacer()
                if step != .ready {
                    Text(step == .read ? "1 of 2" : "2 of 2").monospacedDigit()
                }
            }

            switch step {
            case .read:
                Text("See your conversations").font(.title.weight(.semibold))
                Text("Open Full Disk Access and turn on Perch so it can read Messages on this Mac.")
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 32, height: 32)
                    Text("Perch missing? Drag this icon into the list.").font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .contentShape(.rect)
                .onDrag { NSItemProvider(object: Bundle.main.bundleURL as NSURL) }
                Spacer(minLength: 0)
                primary("Open Settings") { request(.fullDisk) }
            case .send:
                Text("Send with Messages").font(.title.weight(.semibold))
                Text(automationDenied
                     ? "In Automation, expand Perch and turn on Messages. This lets Perch send texts and files."
                     : "Allow Perch to control Messages so you can send texts and files from the menu bar.")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                primary(automationDenied ? "Open Settings" : "Allow Messages") { request(.messages) }
            case .ready:
                Text("You're ready").font(.title.weight(.semibold))
                Text("Click a face in the menu bar to open a chat. Click ••• to search your conversations.")
                    .fixedSize(horizontal: false, vertical: true)
                if !granted.contains(.contacts) {
                    Button("Allow Contacts for names and photos (optional)") { request(.contacts) }
                        .buttonStyle(.link)
                }
                Spacer(minLength: 0)
                HStack {
                    Menu("Permissions") {
                        ForEach(available) { access in
                            Button {
                                if granted.contains(access) { NSWorkspace.shared.open(access.settings) }
                                else { request(access) }
                            } label: {
                                Label(access.title, systemImage: granted.contains(access) ? "checkmark" : access.symbol)
                            }
                        }
                    }
                    .fixedSize()
                    primary("Open Chats", action: openChats)
                }
            }
        }
        .lineSpacing(2)
        .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 24)
        .frame(width: 400, height: 312, alignment: .topLeading)
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        HStack {
            Spacer()
            Button(title, action: action).buttonStyle(.borderedProminent).controlSize(.large)
                .keyboardShortcut(.defaultAction)
        }
    }
}
