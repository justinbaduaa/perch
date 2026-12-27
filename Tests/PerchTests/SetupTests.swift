import SwiftUI
import Testing
@testable import Perch

@Test func optionalPermissionsWorkBeforeAndAfterChatSetup() {
    var state = SetupState()
    #expect(state.action(for: .fullDisk) == .settings)
    #expect(state.action(for: .accessibility) == .allow)
    state.granted.insert(.contacts)
    state.needsSettings.insert(.accessibility)
    #expect(state.step == .read)
    #expect(state.action(for: .contacts) == .granted)
    #expect(state.action(for: .accessibility) == .settings)

    state.granted.formUnion(Access.required)
    #expect(state.step == .ready)
    #expect(state.action(for: .microphone) == .allow)
    state.granted.insert(.accessibility)
    #expect(state.action(for: .accessibility) == .granted)
    #expect(state.action(for: .screen) == .allow)
    state.usesCleanShot = true
    #expect(state.action(for: .screen) == .cleanShot)
}

@Test func panelUpdatesAnOpenSurfaceWhenOnlyTheModeChanges() throws {
    _ = NSApplication.shared
    let surface = PanelSurface(.chat)
    let behind = try #require(surface.subviews.first as? NSGlassEffectView)
    let cover = try #require(surface.subviews.last)
    surface.opacity = 1
    #expect(behind.isHidden && cover.alphaValue == 1)
    for mode in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
        surface.appearance = NSAppearance(named: mode)
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.updateLayer()
            #expect(cover.layer?.backgroundColor == NSColor.textBackgroundColor.cgColor)
        }
    }

    surface.opacity = 0
    #expect(!behind.isHidden && cover.alphaValue == PanelSurface.tint(0) && cover.alphaValue < 0.25)  // Clear is clear

    let control = PanelSurface(.control)
    control.opacity = 1
    let glass = try #require(control.subviews.last as? NSGlassEffectView)
    #expect(!glass.isHidden)
}

@Test func messagePhotosUpgradeAndToggleIndependently() throws {
    let old = Data(#"{"mode":"Dark","opacity":0.7}"#.utf8)
    var style = try JSONDecoder().decode(PerchAppearance.self, from: old)
    #expect(style.mode == .dark && style.opacity == 0.7)
    #expect(style.showMyAvatar && style.showDirectAvatar)

    for mine in [true, false] {
        for theirs in [true, false] {
            style.showMyAvatar = mine
            style.showDirectAvatar = theirs
            #expect(style.showsAvatar(fromMe: true, isGroup: false) == mine)
            #expect(style.showsAvatar(fromMe: true, isGroup: true) == mine)
            #expect(style.showsAvatar(fromMe: false, isGroup: false) == theirs)
            #expect(style.showsAvatar(fromMe: false, isGroup: true))
        }
    }
}

@Test func appearanceRestoresCustomColorAndSolidMode() throws {
    let suite = "perch-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var style = PerchAppearance.load(from: defaults)
    #expect(style.mode == .system && style.matches(.blue))
    style.showMyAvatar = false
    style.showDirectAvatar = false
    style.mode = .light
    style.opacity = 1
    style.unreadColor = Color(red: 0.3, green: 0.6, blue: 0.9)
    style.save(to: defaults)
    #expect(PerchAppearance.load(from: defaults) == style)
    #expect(!style.matches(.blue))

    PerchAppearance().save(to: defaults)
    #expect(PerchAppearance.load(from: defaults) == PerchAppearance())
}

@Test func onboardingResumesAfterFullDiskAccessRestartsPerch() {
    func launch(_ saved: OnboardingPage?, _ step: SetupStep, dismissed: Bool = false, offered: Bool = false) -> OnboardingPage? {
        OnboardingPage.atLaunch(saved: saved, step: step, dismissed: dismissed, offered: offered)
    }
    // macOS's Quit & Reopen, partway through any page.
    for page in OnboardingPage.allCases { #expect(launch(page.kept(quitting: true, step: .ready), .ready) == page) }
    #expect(launch(OnboardingPage.access.kept(quitting: true, step: .send), .send) == .access)

    // Closed by hand: comes back until Perch can read and send, then leaves them alone.
    #expect(launch(OnboardingPage.access.kept(quitting: false, step: .send), .send, dismissed: true) == .access)
    #expect(launch(OnboardingPage.click.kept(quitting: false, step: .ready), .ready, dismissed: true, offered: true) == nil)

    #expect(launch(OnboardingPage.welcome.kept(quitting: false, step: .ready), .ready, dismissed: true, offered: true) == nil)  // a replay

    #expect(launch(nil, .read) == .welcome)
    // Access was taken away partway through, or after setup.
    #expect(launch(.click, .read) == .access)
    #expect(launch(nil, .read, dismissed: true) == .access)
    #expect(launch(nil, .send, dismissed: true) == nil)
    // 1.10 forgot their place, so they never saw the optional access. Asked once.
    #expect(launch(nil, .ready, dismissed: true) == .extras)
    #expect(launch(nil, .ready, dismissed: true, offered: true) == nil)
}

@Test func settingsGuideMatchesThePaneAndStaysOnScreen() {
    #expect(SettingsSteps(for: .fullDisk, confirmsOverride: false).drops)
    #expect(SettingsSteps(for: .accessibility, confirmsOverride: false).drops)
    #expect(!SettingsSteps(for: .fullDisk, confirmsOverride: true).drops)
    #expect(!SettingsSteps(for: .messages, confirmsOverride: false).drops)

    let screen = NSRect(x: 0, y: 0, width: 1512, height: 944), size = NSSize(width: 400, height: 120)
    let high = SettingsGuide.origin(for: size, against: NSRect(x: 300, y: 300, width: 720, height: 600), on: screen)
    #expect(high == NSPoint(x: 570, y: 170))  // under the window
    let tall = SettingsGuide.origin(for: size, against: NSRect(x: 1100, y: 40, width: 720, height: 880), on: screen)
    #expect(tall == NSPoint(x: 1102, y: 50))  // over its bottom edge, and pulled back from the side
}

@Test func practicePhotoLeavesEveryMessageBoxAndOnlyThat() {
    let store = Store(menuBar: MenuBarSettings()), mine = URL(filePath: "/tmp/mine.jpg")
    store.stage([mine, OnboardingPage.photo], for: 1)
    store.stage([OnboardingPage.photo], for: 2)
    store.unstage(OnboardingPage.photo)
    #expect(store.drafts[1] == [mine])
    #expect(store.drafts.values.flatMap(\.self) == [mine])  // so an update isn't held up either
}

@Test func rightClickMenuKeepsToTheChatThenPerch() throws {
    func items(_ store: Store, _ chat: Chat?) -> [String] {
        let menu = NSHostingMenu(rootView: StripMenu(store: store, chat: chat, openChats: {}, checkForUpdates: {}))
        menu.update()
        return menu.items.drop(while: \.isSeparatorItem).map { $0.isSeparatorItem ? "-" : $0.title }  // macOS hides a first divider
    }
    let theo = Chat(id: 1, guid: "any;-;Theo", identifier: "Theo", groupName: nil, handles: ["Theo"])
    let store = Store(chats: [theo], menuBar: MenuBarSettings())
    #expect(items(store, theo) == ["Theo", "Open in Messages", "Mark as Unread", "Hide Alerts", "-", "Pin", "Hide from Menu Bar",
                                   "Show Only Theo", "-", "Settings…", "Check for Updates…", "Quit \(perchName)"])
    #expect(items(store, nil) == ["Open Chats", "-", "Settings…", "Check for Updates…", "Quit \(perchName)"])
    store.replaceMenuBar(with: store.menuBar.showingOnly(theo))
    #expect(items(store, theo).contains("Show Everyone Again"))
}

@Test func stackedAndFloatingFacesLineUp() {
    for count in 1...10 {
        let stack = AvatarStrip.stackWidth(count)
        #expect(stack.truncatingRemainder(dividingBy: 2) == 0 && AvatarStrip.width(count).truncatingRemainder(dividingBy: 2) == 0)
        let xs = AvatarStrip.layout(count, spread: false)
        #expect(xs[0] == xs[0].rounded() && xs[count - 1] + AvatarStrip.size - xs[0] <= stack)  // on whole points, and inside the item
    }
}

/// A preview's picture is bigger than it looks, and once covered the tabs above it.
@Test func previewsLeaveTheControlsAroundThemClickable() async throws {
    _ = NSApplication.shared
    let chats = (1...7).map { Chat(id: Int64($0), guid: "any;-;\($0)", identifier: "\($0)", groupName: nil, handles: ["\($0)"]) }
    let store = Store(chats: chats, menuBar: MenuBarSettings())
    let host = NSHostingView(rootView: SetupPage(state: SetupState(), store: store, request: { _ in }, replay: {}, openChats: {}))
    host.safeAreaRegions = []
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .fullSizeContentView],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    func controls(in view: NSView) -> [NSSegmentedControl] { [view as? NSSegmentedControl].compactMap(\.self) + view.subviews.flatMap(controls) }
    for (tab, count) in [(SetupTab.menuBar, 2), (.appearance, 1)] {
        store.setupTab = tab
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let found = controls(in: host)
        #expect(found.count == count)
        for control in found {
            for part in [0.1, 0.5, 0.9] {
                let point = control.convert(NSPoint(x: control.bounds.width * part, y: control.bounds.midY), to: host.superview)
                #expect(host.hitTest(point) is NSSegmentedControl, "\(tab) at \(part)")
            }
        }
    }
}
