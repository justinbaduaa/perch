import SwiftUI

/// What to do in a System Settings pane. macOS 27.3 replaced dragging an app in with a list and a warning to confirm.
struct SettingsSteps: Equatable {
    var lines: [String]
    /// Whether the pane takes Perch dropped into its list.
    var drops = false

    static let confirmsOverride = ProcessInfo.processInfo.isOperatingSystemAtLeast(
        OperatingSystemVersion(majorVersion: 27, minorVersion: 3, patchVersion: 0))

    init(for access: Access, confirmsOverride: Bool = Self.confirmsOverride) {
        switch access {
        case .fullDisk where confirmsOverride:
            lines = ["Turn on \(perchName). If it’s missing, click + to add it.",
                     "Choose Bypass System Protections.",
                     "Confirm each item, then click Turn On Full Disk Access."]
        case .accessibility where confirmsOverride:
            lines = ["Click + and choose \(perchName).",
                     "Choose Override System Protections.",
                     "Confirm each item, then allow it."]
        case .fullDisk, .accessibility:
            lines = ["Drag \(perchName) into the list above"]
            drops = true
        case .messages: lines = ["Turn on Messages under \(perchName)"]
        case .notifications: lines = ["Turn on Allow Notifications"]
        case .contacts, .microphone, .screen: lines = ["Turn on \(perchName) in the list above"]
        }
    }
}

/// A small panel that sits against the System Settings window and says what to do there. It follows that window, and
/// shows only while System Settings is in front.
final class SettingsGuide {
    private static let settings = "com.apple.systempreferences"
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var following: Timer?

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    func show(_ access: Access) {
        hide()
        let host = NSHostingView(rootView: SettingsGuideView(steps: SettingsSteps(for: access)))
        panel.contentView = host
        panel.setContentSize(host.fittingSize)
        following = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
    }

    func hide() {
        following?.invalidate()
        following = nil
        panel.orderOut(nil)
    }

    private func follow() {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == Self.settings,
              let window = Self.window(of: app.processIdentifier),
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(window) }) else { return panel.orderOut(nil) }
        let origin = Self.origin(for: panel.frame.size, against: window, on: screen.visibleFrame)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    /// Centred on the pane, right of the sidebar. Under the window when there's room, otherwise over its bottom edge.
    static func origin(for size: NSSize, against window: NSRect, on screen: NSRect) -> NSPoint {
        let sidebar: CGFloat = 220, gap: CGFloat = 10
        let x = window.minX + sidebar + (window.width - sidebar - size.width) / 2
        let under = window.minY - gap - size.height
        return NSPoint(x: min(max(x, screen.minX + gap), screen.maxX - size.width - gap),
                       y: under >= screen.minY ? under : max(window.minY, screen.minY) + gap)
    }

    /// The app's front window, in AppKit's coordinates. Window bounds need no permission to read.
    private static func window(of pid: pid_t) -> NSRect? {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        for info in list ?? [] where info[kCGWindowOwnerPID as String] as? pid_t == pid && info[kCGWindowLayer as String] as? Int == 0 {
            guard let bounds = info[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: bounds),
                  r.width > 400, let primary = NSScreen.screens.first else { continue }
            return NSRect(x: r.minX, y: primary.frame.maxY - r.maxY, width: r.width, height: r.height)
        }
        return nil
    }
}

struct SettingsGuideView: View {
    let steps: SettingsSteps

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "arrowshape.up.fill").font(.system(size: 26)).foregroundStyle(Color.accentColor)
                .modifier(Nudge(height: 6))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: steps.drops ? 10 : 7) {
                if steps.lines.count == 1 {
                    Text(steps.lines[0]).font(.headline)
                } else {
                    ForEach(Array(steps.lines.enumerated()), id: \.offset) { i, line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("\(i + 1)").font(.callout.bold()).monospacedDigit().foregroundStyle(Color.accentColor)
                            Text(line).fontWeight(i == 0 ? .semibold : .regular)
                        }
                    }
                }
                if steps.drops {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 28, height: 28)
                        Text(perchName).fontWeight(.medium)
                        Spacer()
                        Image(systemName: "line.3.horizontal").accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10).frame(height: 42)
                    .background(.quaternary, in: .rect(cornerRadius: 10))
                    .overlay { FileDrag(file: Bundle.main.bundleURL, picture: NSApp.applicationIconImage, side: 48, to: .outsideApplication) }
                    Text("Already in the list? Just turn it on.").font(.callout)
                }
            }
        }
        .padding(16)
        .frame(width: 400, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)) }
    }
}

/// Bounces an arrow the way it points three times, then rests.
struct Nudge: ViewModifier {
    let height: CGFloat
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: shown) { arrow, y in
                arrow.offset(y: y)
            } keyframes: { _ in
                CubicKeyframe(-height, duration: 0.4)
                CubicKeyframe(0, duration: 0.45)
                CubicKeyframe(-height, duration: 0.4)
                CubicKeyframe(0, duration: 0.45)
                CubicKeyframe(-height, duration: 0.4)
                CubicKeyframe(0, duration: 0.45)
            }
            .onAppear { shown = !reduceMotion }
    }
}

/// Drags a file out from under the pointer, the way Finder would.
struct FileDrag: NSViewRepresentable {
    let file: URL
    let picture: NSImage?
    /// The size of `picture` under the pointer.
    let side: CGFloat
    /// Whether it can be dropped in Perch or in other apps.
    let to: NSDraggingContext
    var moving: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> Source { Source(self) }
    func updateNSView(_ view: Source, context: Context) { view.drag = self }

    final class Source: NSView, NSDraggingSource {
        var drag: FileDrag

        init(_ drag: FileDrag) {
            self.drag = drag
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used from nibs") }

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            let item = NSDraggingItem(pasteboardWriter: drag.file as NSURL)
            let at = convert(event.locationInWindow, from: nil)
            let side = drag.side
            item.setDraggingFrame(NSRect(x: at.x - side / 2, y: at.y - side / 2, width: side, height: side), contents: drag.picture)
            beginDraggingSession(with: [item], event: event, source: self)
            drag.moving(true)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            drag.moving(false)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == drag.to ? [.copy, .link, .generic] : []
        }
    }
}
