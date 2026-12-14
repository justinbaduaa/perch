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
    let cover = try #require(surface.subviews.compactMap { $0 as? NSBox }.first)
    surface.opacity = 1
    #expect(material.isHidden && cover.alphaValue == 1)
    for mode in [NSAppearance.Name.darkAqua, .aqua, .darkAqua] {
        surface.appearance = NSAppearance(named: mode)
        surface.effectiveAppearance.performAsCurrentDrawingAppearance {
            #expect(cover.fillColor.usingColorSpace(.sRGB) == NSColor.textBackgroundColor.usingColorSpace(.sRGB))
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
