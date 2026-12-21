import AppKit
import AVFoundation
import Contacts
import KeyboardShortcuts
import SwiftUI
import UserNotifications

enum Access: CaseIterable, Identifiable {
    case fullDisk, messages, contacts, accessibility, microphone, notifications, screen

    static let required: [Access] = [.fullDisk, .messages]
    static let optional = allCases.filter { !required.contains($0) }

    var id: Self { self }

    var title: String {
        switch self {
        case .fullDisk: "Full Disk Access"
        case .contacts: "Contacts"
        case .messages: "Messages"
        // Apple has renamed this pane twice, and it's the name to look for in System Settings.
        case .accessibility:
            if SettingsSteps.confirmsOverride { "System & App Protection Override" }
            else if #available(macOS 27, *) { "Device Control and Data Access" }
            else { "Accessibility" }
        case .notifications: "Notifications"
        case .microphone: "Microphone"
        case .screen: "Screen Recording"
        }
    }

    var purpose: String {
        switch self {
        case .fullDisk: "Read conversations on this Mac"
        case .messages: "Send messages and files"
        case .contacts: "Show names and photos"
        case .accessibility: "React, reply and manage chats"
        case .microphone: "Record voice notes"
        case .notifications: "Get message reminders"
        case .screen: "Take screenshots and record your screen"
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

struct SetupState: Equatable {
    enum Action { case allow, settings, granted, cleanShot }

    var granted: Set<Access> = []
    var needsSettings: Set<Access> = []
    var usesCleanShot = false

    var step: SetupStep { SetupStep(granted: granted) }

    func action(for access: Access) -> Action {
        if access == .screen && usesCleanShot { return .cleanShot }
        if granted.contains(access) { return .granted }
        return access == .fullDisk || needsSettings.contains(access) ? .settings : .allow
    }
}

@Observable final class Permissions {
    private(set) var state = SetupState(usesCleanShot: Recorder.usesCleanShot)
    /// After the first prompt, these permissions can only be changed in Settings.
    @ObservationIgnored private var promptedInSettings: Set<Access> = []

    var step: SetupStep { state.step }
    private(set) var requesting = false
    /// What was last sent to System Settings to turn on, until it's on or the window closes.
    private(set) var waiting: Access? { didSet { if waiting != oldValue { waitingChanged(waiting) } } }
    @ObservationIgnored var waitingChanged: (Access?) -> Void = { _ in }
    @ObservationIgnored private var revision = 0

    func refresh() async {
        guard !requesting else { return }
        revision += 1
        let check = revision
        var now = SetupState(needsSettings: promptedInSettings, usesCleanShot: Recorder.usesCleanShot)
        if MessagesDB.readable { now.granted.insert(.fullDisk) }
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: now.granted.insert(.contacts)
        case .notDetermined: break
        default: now.needsSettings.insert(.contacts)
        }
        let status = await Self.messages(ask: false)
        if status == noErr { now.granted.insert(.messages) }
        if status == OSStatus(errAEEventNotPermitted) { now.needsSettings.insert(.messages) }
        if AXIsProcessTrusted() { now.granted.insert(.accessibility) }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized: now.granted.insert(.notifications)
        case .denied: now.needsSettings.insert(.notifications)
        default: break
        }
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: now.granted.insert(.microphone)
        case .notDetermined: break
        default: now.needsSettings.insert(.microphone)
        }
        if !now.usesCleanShot && CGPreflightScreenCaptureAccess() { now.granted.insert(.screen) }
        guard check == revision else { return }
        if now != state { state = now }
        if let waiting, now.granted.contains(waiting) { self.waiting = nil }
    }

    /// Notices changes made in System Settings, which sends nothing when they happen.
    func watch() async {
        while !Task.isCancelled {
            await refresh()
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    func stopWaiting() { waiting = nil }

    func request(_ access: Access) async {
        guard !requesting else { return }
        let action = state.action(for: access)
        guard action == .allow else {
            NSWorkspace.shared.open(access.settings)
            if action == .settings { waiting = access }
            return
        }
        requesting = true
        revision += 1
        switch access {
        case .fullDisk: break
        case .contacts: _ = try? await CNContactStore().requestAccess(for: .contacts)
        case .messages: _ = await Self.messages(ask: true)
        case .accessibility:
            promptedInSettings.insert(access)
            let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(prompt)
        case .notifications: _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .screen:
            promptedInSettings.insert(access)
            _ = CGRequestScreenCaptureAccess()
        }
        requesting = false
        if promptedInSettings.contains(access) { waiting = access }
        await refresh()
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

enum SetupTab { case permissions, menuBar, appearance, shortcuts }

struct SetupView: View {
    let permissions: Permissions
    let store: Store
    let replay: () -> Void
    let openChats: () -> Void

    var body: some View {
        SetupPage(state: permissions.state, store: store, request: { access in
            Task {
                await permissions.request(access)
                if access == .contacts { store.contacts.refresh() }
            }
        }, replay: replay, openChats: openChats)
        .disabled(permissions.requesting)
        .task(id: store.setupTab) {
            guard store.setupTab == .permissions else { return }
            await permissions.watch()
        }
    }
}

struct SetupPage: View {
    @State private var defaultShortcuts = ChatShortcut.usingDefaults
    @State private var openShortcut = KeyboardShortcuts.Name.openChats.shortcut
    let state: SetupState
    @Bindable var store: Store
    let request: (Access) -> Void
    let replay: () -> Void
    let openChats: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 38, height: 38)
                Text(perchName).font(.title2.bold()).fixedSize()
                Spacer(minLength: 0)
                Picker("Settings", selection: $store.setupTab) {
                    Text("Permissions").tag(SetupTab.permissions)
                    Text("Menu Bar").tag(SetupTab.menuBar)
                    Text("Appearance").tag(SetupTab.appearance)
                    Text("Shortcuts").tag(SetupTab.shortcuts)
                }
                .pickerStyle(.segmented).controlSize(.small).labelsHidden().fixedSize()
            }
            .padding(.bottom, 18)

            switch store.setupTab {
            case .permissions:
                section("Required")
                ForEach(Access.required) { row($0) }
                section("Optional").padding(.top, 12)
                ForEach(Access.optional) { row($0) }
                Spacer(minLength: 8)
                Divider()
                footer.frame(height: 58, alignment: .leading)
            case .menuBar:
                MenuBarView(store: store)
            case .appearance:
                AppearanceView(appearance: $store.appearance)
            case .shortcuts:
                section("From any app")
                shortcutRow(ChatShortcut.global)
                if openShortcut != nil, !KeyboardShortcuts.isEnabled(for: .openChats) {
                    Text("Shortcut unavailable. Choose another combination.").foregroundStyle(.red)
                }
                section("In Perch").padding(.top, 14)
                ForEach(ChatShortcut.navigation) { shortcutRow($0) }
                section("Menu bar avatars, left to right").padding(.top, 14)
                LazyVGrid(columns: [GridItem(spacing: 32), GridItem()], spacing: 0) {
                    ForEach(ChatShortcut.avatars) { shortcutRow($0) }
                }
                Spacer(minLength: 0)
                Button("Restore Defaults") {
                    KeyboardShortcuts.reset(ChatShortcut.all.map(\.id))
                    openShortcut = KeyboardShortcuts.Name.openChats.shortcut
                    defaultShortcuts = true
                }
                .disabled(defaultShortcuts)
                .padding(.bottom, 16)
            }
        }
        .padding(.horizontal, 26).padding(.top, 30).padding(.bottom, 8)
        .frame(width: 534, height: 564, alignment: .topLeading)
    }

    private func shortcutRow(_ shortcut: ChatShortcut) -> some View {
        HStack {
            Text(shortcut.title).fontWeight(.medium)
            Spacer()
            KeyboardShortcuts.Recorder(for: shortcut.id) { keys in
                if shortcut.id == .openChats { openShortcut = keys }
                defaultShortcuts = ChatShortcut.usingDefaults
            }
            .shortcutValidation(shortcut.validate)
            .accessibilityLabel(shortcut.title)
        }
        .frame(height: 36)
    }

    private func section(_ title: String) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Rectangle().fill(Color(nsColor: .separatorColor)).frame(height: 1)
        }
        .padding(.bottom, 4)
    }

    private func row(_ access: Access) -> some View {
        let action = state.action(for: access)
        let next = (access == .fullDisk && state.step == .read) || (access == .messages && state.step == .send)
        let label = action == .allow ? "Allow" : "Open Settings"
        return HStack(spacing: 12) {
            Image(systemName: access.symbol)
                .font(.system(size: 17, weight: .medium)).foregroundStyle(Color.accentColor)
                .frame(width: 24).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(access.title).font(.body.weight(.semibold))
                Text(action == .cleanShot ? "Captures use CleanShot X" : access.purpose)
                    .font(.callout).foregroundStyle(.primary.opacity(0.72))
            }
            Spacer(minLength: 4)
            if access == .contacts && action == .granted {
                Button {
                    store.contacts.refresh(force: true)
                } label: {
                    if store.contacts.failed { Text("Retry") }
                    else { Image(systemName: "arrow.clockwise") }
                }
                .help("Reload contact names and photos")
                .accessibilityLabel("Reload Contacts")
            }
            Group {
                if action == .granted {
                    Button { request(access) } label: {
                        Label("Allowed", systemImage: "checkmark").font(.callout.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(scheme == .dark ? Color.green : Color(red: 0.03, green: 0.42, blue: 0.22))
                    .accessibilityLabel("\(access.title) allowed. Open Settings")
                    .help("Manage \(access.title) in System Settings")
                } else if next {
                    Button(label) { request(access) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .accessibilityLabel("\(label) for \(access.title)")
                } else {
                    Button(label) { request(access) }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("\(label) for \(access.title)")
                }
            }
            .fixedSize()
        }
        .frame(height: 47)
    }

    @ViewBuilder private var footer: some View {
        switch state.step {
        case .read:
            VStack(alignment: .leading, spacing: 3) {
                Text("Turn on \(perchName) in Full Disk Access.").fontWeight(.medium)
                Text("If it’s missing, click + and select it from Applications.")
                    .font(.callout).foregroundStyle(.primary.opacity(0.72))
            }
        case .send:
            Text(state.action(for: .messages) == .settings
                 ? "In Automation, expand \(perchName) and turn on Messages."
                 : "Click Allow next to Messages, then approve the macOS prompt.")
        case .ready:
            HStack {
                Button("Replay Welcome", action: replay).controlSize(.large)
                Spacer()
                Button("Open Chats", action: openChats)
                    .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
            }
        }
    }
}
