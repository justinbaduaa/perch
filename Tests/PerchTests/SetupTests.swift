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
    let material = try #require(surface.subviews.compactMap { $0 as? NSVisualEffectView }.first)
    let cover = try #require(surface.subviews.last)
    surface.opacity = 1
    #expect(material.isHidden && cover.alphaValue == 1)
    for mode in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
        surface.appearance = NSAppearance(named: mode)
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
            cover.updateLayer()
            #expect(cover.layer?.backgroundColor == NSColor.textBackgroundColor.cgColor)
        }
    }

    surface.opacity = 0
    #expect(!material.isHidden && cover.alphaValue == 0)

    let control = PanelSurface(.control)
    control.opacity = 1
    let glass = try #require(control.subviews.last as? NSGlassEffectView)
    #expect(!glass.isHidden)
}

@Test func appearanceRestoresCustomColorAndSolidMode() throws {
    let suite = "perch-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    var style = PerchAppearance.load(from: defaults)
    #expect(style.mode == .system && style.matches(.blue))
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
    #expect(OnboardingPage.atLaunch(saved: nil, step: .read, dismissed: false) == .welcome)
    #expect(OnboardingPage.atLaunch(saved: .access, step: .send, dismissed: false) == .access)
    #expect(OnboardingPage.atLaunch(saved: .access, step: .ready, dismissed: false) == .access)
    #expect(OnboardingPage.atLaunch(saved: .click, step: .ready, dismissed: false) == .click)
    // Access was taken away partway through, or after setup.
    #expect(OnboardingPage.atLaunch(saved: .click, step: .read, dismissed: false) == .access)
    #expect(OnboardingPage.atLaunch(saved: nil, step: .read, dismissed: true) == .access)
    // Set up already, including everyone updating.
    #expect(OnboardingPage.atLaunch(saved: nil, step: .ready, dismissed: false) == nil)
    #expect(OnboardingPage.atLaunch(saved: nil, step: .send, dismissed: true) == nil)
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
