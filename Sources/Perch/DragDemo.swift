import SwiftUI

/// Shows how to drop the practice photo: a hand carries a copy of it out of the welcome window to a real face in the
/// menu bar. It draws in a clear window of its own, which clicks pass through.
final class DragDemo {
    private let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private var end: () -> Void = {}

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = true
        panel.level = NSWindow.Level(NSWindow.Level.statusBar.rawValue + 3)  // over the spread faces
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    /// Both points are on screen. `over` hears when the photo reaches the face and leaves it again.
    func show(from photo: NSPoint, to face: NSPoint, over: @escaping (Bool) -> Void) {
        hide()
        guard NSScreen.screens.contains(where: { $0.frame.contains(photo) && $0.frame.contains(face) }) else { return }
        end = { over(false) }
        let frame = NSRect(x: min(photo.x, face.x), y: min(photo.y, face.y), width: abs(photo.x - face.x), height: abs(photo.y - face.y))
            .insetBy(dx: -120, dy: -120)
        func local(_ p: NSPoint) -> CGPoint { CGPoint(x: p.x - frame.minX, y: frame.maxY - p.y) }
        panel.contentView = NSHostingView(rootView: DragDemoView(from: local(photo), to: local(face), over: over))
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()
    }

    func hide() {
        panel.orderOut(nil)
        panel.contentView = nil
        end()
        end = {}
    }
}

struct DragDemoView: View {
    let from: CGPoint
    let to: CGPoint
    let over: (Bool) -> Void
    private enum Beat: Int { case away, reach, grab, carry, drop }
    @State private var beat = Beat.away
    private static let picture = NSImage(contentsOf: OnboardingPage.photo)

    private func at(_ other: Beat) -> Bool { beat.rawValue >= other.rawValue }

    var body: some View {
        // It waits under the face, which would be hidden behind the photo otherwise, then drops in.
        let hand = at(.drop) ? to : at(.carry) ? CGPoint(x: to.x, y: to.y + 52) : at(.reach) ? from : CGPoint(x: from.x + 80, y: from.y + 70)
        ZStack {
            Image(nsImage: Self.picture ?? NSImage()).resizable().frame(width: 72, height: 72)
                .clipShape(.rect(cornerRadius: 8))
                .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
                .scaleEffect(at(.drop) ? 0.25 : at(.grab) ? 1 : 1.5)
                .opacity(at(.grab) && !at(.drop) ? 1 : 0)
                .position(hand)
            Image(nsImage: at(.grab) && !at(.drop) ? NSCursor.closedHand.image : NSCursor.openHand.image)
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
                .scaleEffect(2)
                .opacity(beat == .away || beat == .drop ? 0 : 1)
                .position(hand)
        }
        .accessibilityHidden(true)
        .task {
            for _ in 0..<5 {
                for (next, wait, length) in [(Beat.reach, 0.9, 0.5), (.grab, 0.65, 0.18), (.carry, 0.4, 1.1), (.drop, 1.6, 0.25), (.away, 0.8, 0)] {
                    guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
                    withAnimation(.timingCurve(0.45, 0.05, 0.2, 1, duration: length)) { beat = next }
                    if next == .carry {
                        guard (try? await Task.sleep(for: .seconds(0.55))) != nil else { return }
                        over(true)
                    }
                    if next == .away { over(false) }
                }
                guard (try? await Task.sleep(for: .seconds(1.2))) != nil else { return }
            }
        }
    }
}
