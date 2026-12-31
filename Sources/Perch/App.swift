import AppKit
import KeyboardShortcuts
import Quartz
import SwiftUI

let perchName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Perch"

/// SwiftUI owns the lifecycle so the app gets a standard main menu (Cmd-C/V/Q work in the panel).
@main struct PerchApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) { Button("Settings…") { delegate.openSettings() }.keyboardShortcut(",") }
            }
    }
}

/// Clicking an avatar in the strip shows its name in a pill, which grows into a glass panel with the conversation.
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let store = Store()
    private let permissions = Permissions()
    private let updater = Updater()
    private let guide = SettingsGuide()
    private let dragDemo = DragDemo()
    /// Settings, or the first-launch pages when `onboarding`.
    private var setup: NSWindow?
    private var onboarding = false
    private var quitting = false
    private lazy var strip = AvatarStrip(store: store)
    private lazy var panel = makePanel()
    private lazy var dropZone = DropZone(strip: strip, store: store)
    private let pill = AppDelegate.floatingPanel()
    private let panelSurface = PanelSurface(.chat)
    private let pillSurface = PanelSurface()
    /// The pill's beat before it grows into the panel, which another click or a close cancels.
    private var opening: Task<Void, Never>?
    private var mouseDownAt = NSPoint.zero
    /// Whether that press came while a modal of ours was up. The file picker is one: macOS draws it in another
    /// process, so clicks in it arrive here as clicks elsewhere.
    private var downInModal = false
    /// Clear room around the glass for its own shadow, which the window edge would otherwise cut square.
    private static let margin: CGFloat = 24

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        guard let button = strip.item.button else { return }
        button.target = self
        button.action = #selector(clicked)
        button.setAccessibilityHelp("Hold Command and drag to move Perch in the menu bar.")
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        strip.onClick = { [unowned self] in clicked() }
        pill.ignoresMouseEvents = true
        store.showPanel = { [unowned self] chat in if !store.panelShown || store.panelChat?.id != chat.id { show(chat) } }
        store.hidePanel = { [unowned self] in hidePanel() }
        store.showSetup = { [unowned self] in showSetup($0) }
        store.followDrag = { [unowned self] in dropZone.pressed() }
        store.showDragDemo = { [unowned self] on in
            guard on, onboarding, let window = setup, window.isKeyWindow, !strip.bar.isEmpty else { return dragDemo.hide() }
            let slot = min(2, strip.bar.count - 1), anchor = strip.anchor(under: slot)
            dragDemo.show(from: NSPoint(x: window.frame.midX, y: window.frame.maxY - DropScene.photoY),
                          to: NSPoint(x: anchor.x, y: strip.rect.midY)) { [unowned self] over in strip.dropTarget = over ? slot : nil }
        }
        store.applyAppearance = { [unowned self] appearance in
            if NSApp.appearance?.name != appearance.mode.appearance?.name {
                NSApp.appearance = appearance.mode.appearance
            }
            panelSurface.opacity = appearance.opacity
            pillSurface.opacity = appearance.opacity
            dropZone.pill.opacity = appearance.opacity
        }
        store.applyAppearance(store.appearance)
        store.start()
        strip.update()
        KeyboardShortcuts.onKeyDown(for: .openChats) { [weak self] in self?.toggleChats() }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [unowned self] event in
            guard store.panelShown, panel.isKeyWindow, event.window === panel,
                  !store.needsAccess, store.readError == nil, NSApp.modalWindow == nil, panel.attachedSheet == nil,
                  (panel.firstResponder as? NSTextView)?.hasMarkedText() != true,
                  let action = ChatShortcut.action(for: event) else { return event }
            navigate(action)
            return nil
        }
        updater.idle = { [unowned self] in
            !store.panelShown && setup == nil && store.pending.isEmpty && !store.reactions.busy
                && store.textDrafts.isEmpty && store.savingEdits.isEmpty && store.unsending.isEmpty && store.newChat == nil && store.drafts.values.allSatisfy(\.isEmpty) && store.recorder.kind == nil
        }
        updater.start()
        Task {
            await permissions.refresh()
            let dismissed = UserDefaults.standard.bool(forKey: "setUp")
            let offered = UserDefaults.standard.offeredExtras || permissions.state.granted.isSuperset(of: [.contacts, .accessibility])
            if let page = OnboardingPage.atLaunch(saved: UserDefaults.standard.onboarding, step: permissions.step,
                                                  dismissed: dismissed, offered: offered) {
                showOnboarding(page)
            }
        }
        permissions.waitingChanged = { [unowned self] access in
            if let access { return guide.show(access) }
            guide.hide()
            guard let setup else { return }
            setup.orderFrontRegardless()  // back from System Settings
            NSApp.activate()
        }

        // The status button is drawn outside this process, so tracking areas on it never fire; watch the pointer instead.
        let tracking: NSEvent.EventTypeMask = [.mouseMoved, .flagsChanged, .leftMouseUp]
        NSEvent.addGlobalMonitorForEvents(matching: tracking) { [unowned self] event in pointerMoved(event) }
        NSEvent.addLocalMonitorForEvents(matching: tracking) { [unowned self] event in pointerMoved(event); return event }

        dropZone.onDrop = { [unowned self] chat, files in
            store.stage(files, for: chat.id)  // into the message box; Send sends
            show(chat)
        }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [unowned self] event in
            if event.modifierFlags.contains(.command), strip.rect.contains(NSEvent.mouseLocation) { return }
            dropZone.pressed()
        }

        // Close on a click elsewhere, but not on a drag: dragging files in from Finder is how you drop them.
        // Nor on a click in the file picker. Clicks on the strip arrive here too (another process draws it);
        // `clicked` handles those.
        NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [unowned self] event in
            let at = NSEvent.mouseLocation
            guard !strip.rect.contains(at) else { return }
            switch event.type {
            case .leftMouseDown: (mouseDownAt, downInModal) = (at, NSApp.modalWindow != nil)
            case .leftMouseUp where !downInModal && hypot(at.x - mouseDownAt.x, at.y - mouseDownAt.y) < 4: hidePanel()
            case .rightMouseDown where NSApp.modalWindow == nil: hidePanel()
            default: break
            }
        }
    }

    /// A screen capture outlives the app otherwise, recording with nothing in Perch to stop it.
    func applicationWillTerminate(_ notification: Notification) {
        quitting = true  // the windows close after this
        store.recorder.discard()
    }

    /// A click on the Dock icon, or opening Perch from Applications while it runs, goes back to the open window or an
    /// unfinished onboarding.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if setup != nil { bringSetupForward() }
        else if let page = UserDefaults.standard.onboarding { showOnboarding(page) }
        return false
    }

    /// Names the hovered avatar in a pill under it, which grows into the panel on click. With the panel open,
    /// its composer says "Switch to …" instead.
    private func pointerMoved(_ event: NSEvent) {
        let positioning = strip.positioning
        if event.type == .leftMouseUp && !positioning { return }
        let changed = strip.pointerMoved(to: NSEvent.mouseLocation, command: event.modifierFlags.contains(.command),
                                         mouseDown: NSEvent.pressedMouseButtons & 1 != 0)
        if positioning, !strip.positioning, store.panelShown {
            let slot = store.panelChat.flatMap(strip.slot) ?? strip.moreSlot ?? 0
            panel.setFrame(Self.padded(strip.frame(under: slot, size: PanelRoot.size)), display: true)
        }
        guard changed else { return }
        store.hoverChat = strip.chat(in: strip.hovered)
        guard !store.panelShown else { return }
        if let slot = strip.hovered { _ = showPill(label(store.hoverChat), under: slot) } else { pill.orderOut(nil) }
    }

    /// "Oliver · 2 hrs ago" for a chat, "Chats" for the list behind "•••".
    private func label(_ chat: Chat?) -> String {
        guard let chat else { return "Chats" }
        return "\(store.shortName(chat)) · \(chat.lastActive.formatted(.relative(presentation: .numeric, unitsStyle: .narrow)))"
    }

    @objc private func clicked() {
        guard let button = strip.item.button, !strip.positioning else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            pill.orderOut(nil)
            let chat = strip.chat(in: strip.slot(at: NSEvent.mouseLocation))
            let menu = NSHostingMenu(rootView: StripMenu(store: store, chat: chat, openChats: openChats,
                                                        checkForUpdates: updater.version.map { _ in updater.checkNow }))
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
            return
        }
        let slot = strip.slot(at: NSEvent.mouseLocation) ?? 0  // VoiceOver presses have no pointer over the strip
        let chat = strip.chat(in: slot)  // "•••" opens the searchable list of every chat
        if store.panelShown && store.panelChat?.id == chat?.id { return hidePanel() }
        show(chat, under: slot)
    }

    // MARK: Setup

    private func showSetup(_ tab: SetupTab = .permissions) {
        if tab == .permissions, permissions.step != .ready { return showOnboarding(.access) }
        hidePanel()
        store.setupTab = tab
        if setup == nil || onboarding {
            setup?.close()
            setup = makeSetupWindow(SetupView(permissions: permissions, store: store, replay: { [unowned self] in
                showOnboarding(.welcome)
            }) { [unowned self] in
                setup?.close()
                show(nil)
            })
        }
        bringSetupForward()
    }

    private func showOnboarding(_ page: OnboardingPage) {
        hidePanel()
        if !onboarding {
            setup?.close()
            UserDefaults.standard.onboarding = page
            let window = makeSetupWindow(OnboardingView(permissions: permissions, store: store, aim: { [unowned self] in
                guard let window = setup?.frame else { return .zero }
                let bar = strip.rect, middle = window.maxY - OnboardingView.sceneHeight / 2
                return .radians(atan2(bar.midX - window.midX, bar.midY - middle))
            }, crowdedOut: { [unowned self] in strip.crowdedOut }, done: { [unowned self] in setup?.close() }, page: page))
            for button in [NSWindow.ButtonType.miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
            setup = window
            onboarding = true
        }
        bringSetupForward()
    }

    func openSettings() { showSetup(store.setupTab) }

    /// Perch lives in the menu bar, except while this window is open: then it's in the Dock and ⌘-Tab too, so there's a
    /// way back to it.
    private func bringSetupForward() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        setup?.makeKeyAndOrderFront(nil)
    }

    private func makeSetupWindow(_ content: some View) -> NSWindow {
        let host = NSHostingView(rootView: content)
        host.safeAreaRegions = []  // The content leaves room for the title bar.
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.delegate = self
        window.center()
        return window
    }

    /// Remember an explicit dismissal once chats are readable. A restart during the first step resumes setup.
    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === setup else { return }
        let place = onboarding ? UserDefaults.standard.onboarding?.kept(quitting: quitting, step: permissions.step) : nil
        if onboarding {
            if place == nil { UserDefaults.standard.offeredExtras = true }
            UserDefaults.standard.onboarding = place
            store.unstage(OnboardingPage.photo)
        }
        if onboarding || store.setupTab == .permissions, !quitting, permissions.step != .read {
            UserDefaults.standard.set(true, forKey: "setUp")
        }
        onboarding = false
        dragDemo.hide()
        setup = nil  // its view's refresh loop ends with it
        permissions.stopWaiting()
        guard !quitting else { return }
        Task {  // on the next turn, since another setup window may be taking this one's place
            guard setup == nil else { return }
            NSApp.setActivationPolicy(.accessory)
            guard store.panelShown else { return }
            NSApp.activate()  // leaving the Dock can take the keyboard from the chat that just opened
            panel.makeKey()
        }
    }

    // MARK: Panel

    private func toggleChats() {
        guard NSApp.modalWindow == nil, panel.attachedSheet == nil else { return }
        if store.panelShown, store.panelChat == nil, panel.isKeyWindow {
            hidePanel(immediately: true)
        } else {
            openChats()
        }
    }

    private func openChats() {
        show(nil, under: strip.moreSlot, immediately: true)
    }

    private func navigate(_ action: ChatShortcut.Action) {
        switch action {
        case .search:
            if store.panelChat != nil {
                openChats()
            } else if let editor = panel.firstResponder as? NSTextView {
                editor.selectAll(nil)
            } else {
                panel.selectNextKeyView(nil)
            }
        case .move(let step):
            guard let current = store.panelChat else {
                store.moveSearchSelection(by: step)
                return
            }
            if let chat = store.chats.adjacent(to: current.id, by: step), chat.id != current.id {
                show(chat, immediately: true)
            }
        case .avatar(let slot):
            if let chat = strip.chat(in: slot), chat.id != store.panelChat?.id {
                show(chat, under: slot, immediately: true)
            }
        }
    }

    /// Grows the panel out of a name pill under the chat's slot, or slides it over when already open.
    /// No chat shows the list of every chat.
    private func show(_ chat: Chat?, under slot: Int? = nil, immediately: Bool = false) {
        let slot = slot ?? chat.flatMap(strip.slot) ?? 0
        let target = strip.frame(under: slot, size: PanelRoot.size)
        opening?.cancel()
        if !immediately { NSApp.activate() }
        if immediately || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            pill.orderOut(nil)
            store.panelChat = chat
            store.panelShown = true
            // Replace any in-flight shrink. A direct setFrame lets the old animator finish afterward.
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0
                panel.animator().setFrame(Self.padded(target), display: true)
                panel.animator().alphaValue = 1
            }
            return panel.makeKeyAndOrderFront(nil)
        }
        if store.panelShown {
            withAnimation(.smooth(duration: 0.3)) { store.panelChat = chat }
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.3
                panel.animator().setFrame(Self.padded(target), display: true)
            }
            return panel.makeKey()
        }
        store.panelChat = chat
        let start = showPill(label(chat), under: slot)
        opening = Task {
            guard (try? await Task.sleep(for: .milliseconds(80))) != nil else { return }  // the pill holds a beat
            panel.setFrame(Self.padded(start), display: false)
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            withAnimation(.smooth(duration: 0.3)) { store.panelShown = true }
            await NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.28  // opened dozens of times a day: keep it under 300ms
                ctx.timingFunction = .strongEaseOut
                panel.animator().setFrame(Self.padded(target), display: true)
                panel.animator().alphaValue = 1
                pill.animator().alphaValue = 0
            }
            if !Task.isCancelled { pill.orderOut(nil) }
        }
    }

    private static func padded(_ glass: NSRect) -> NSRect { glass.insetBy(dx: -margin, dy: -margin) }

    /// `content` on glass, inset in a clear view so the glass's shadow has room inside the window.
    private static func glassBox(_ content: NSView, on glass: PanelSurface, size: NSSize, radius: CGFloat) -> NSView {
        let box = NSView(frame: padded(NSRect(origin: .zero, size: size)).offsetBy(dx: margin, dy: margin))
        glass.frame = NSRect(x: margin, y: margin, width: size.width, height: size.height)
        glass.cornerRadius = radius
        glass.autoresizingMask = [.width, .height]
        box.addSubview(glass)
        content.frame = glass.frame
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        content.layer?.cornerRadius = radius
        content.layer?.masksToBounds = true
        box.addSubview(content)
        return box
    }

    /// The name in a glass capsule under the menu bar. Returns its frame, which the panel grows from.
    private func showPill(_ name: String, under slot: Int) -> NSRect {
        let label = NSHostingView(rootView: Text(name).font(.callout.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 12).padding(.vertical, 6).fixedSize())
        let size = label.fittingSize
        pill.contentView = Self.glassBox(label, on: pillSurface, size: size, radius: size.height / 2)
        let frame = strip.frame(under: slot, size: size)
        pill.setFrame(Self.padded(frame), display: true)
        pill.alphaValue = 1
        pill.orderFront(nil)
        return frame
    }

    /// Blurs the content out while the window shrinks back toward the menu bar.
    private func hidePanel(immediately: Bool = false) {
        if let opening {  // clicked away before the pill grew
            opening.cancel()
            self.opening = nil
            pill.orderOut(nil)
        }
        guard store.panelShown else { return }
        nowPlaying?.stop()
        if immediately {
            store.panelShown = false
            return panel.orderOut(nil)
        }
        withAnimation(.smooth(duration: 0.18)) { store.panelShown = false }
        let f = panel.frame.insetBy(dx: Self.margin, dy: Self.margin)
        let end = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? f : NSRect(x: f.midX - 60, y: f.maxY - 30, width: 120, height: 30)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            panel.animator().setFrame(Self.padded(end), display: true)
            panel.animator().alphaValue = 0
        } completionHandler: { [self] in
            Task { @MainActor in
                if !store.panelShown { panel.orderOut(nil); pill.orderOut(nil) }
            }
        }
    }

    private func makePanel() -> NSPanel {
        // The shortcut needs keyboard focus even when another app stays active.
        let panel = Self.floatingPanel(styleMask: [.borderless, .nonactivatingPanel])
        let host = NSHostingView(rootView: PanelRoot(store: store))
        host.sizingOptions = []
        // Keep the thread full size and pinned top-centre as the window grows out of the pill.
        let bounds = NSRect(origin: .zero, size: PanelRoot.size)
        let container = NSView(frame: bounds)
        host.frame = bounds
        host.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin]
        container.addSubview(host)
        panel.contentView = Self.glassBox(container, on: panelSurface, size: bounds.size, radius: 26)
        Preview.shared.host = host
        return panel
    }

    /// Borderless, clear, above Finder (so files can be dragged in), on every Space.
    private static func floatingPanel(styleMask: NSWindow.StyleMask = [.borderless]) -> KeyablePanel {
        let panel = KeyablePanel(contentRect: NSRect(origin: .zero, size: PanelRoot.size),
                                 styleMask: styleMask, backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false  // the window shadow follows the square frame
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }
}

extension Color {
    /// Solid blue on the panel's glass. The glass blends SwiftUI's own `.blue` with what's behind it, which turns
    /// it a pale cyan; a color made from an NSColor draws as is.
    static let solidBlue = Color(nsColor: .systemBlue)
}

extension CAMediaTimingFunction {
    /// Fast out of the gate, settling softly: things that open many times a day.
    static let strongEaseOut = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
}

/// Borderless panels refuse key status by default, which would block typing.
/// It also takes control of Quick Look, so previews know which thumbnail they zoom out of.
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    /// The pill and panel hang right under the menu bar, with their clear shadow margin reaching into it. AppKit
    /// keeps floating windows below the menu bar, which pushed them down and left a gap under the strip.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        MainActor.assumeIsolated { Preview.shared.begin(panel) }
    }
    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {}
}
