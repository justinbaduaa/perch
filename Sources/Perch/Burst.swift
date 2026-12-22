import SwiftUI

extension View {
    /// Messages' Undo Send: the bubble swells and lightens, then shatters. `ready` while Messages is asked, `gone` once
    /// it has taken the message back.
    func bursts(ready: Bool, gone: Bool) -> some View { modifier(Bursts(ready: ready, gone: gone)) }

    /// Closes up the space a message leaves once it has burst.
    func collapses(_ gone: Bool) -> some View { modifier(Collapse(gone: gone)) }

    /// Messages' Notify Anyway: the bubble grows from its right edge, wobbles and settles.
    func shouts(_ on: Bool) -> some View { modifier(Shouts(on: on)) }
}

private struct Bursts: ViewModifier {
    let ready: Bool, gone: Bool
    /// The picture has taken the bubble's place.
    @State private var replaced = false

    func body(content: Content) -> some View {
        content.opacity(gone && replaced ? 0 : 1).overlay {
            if ready {
                BurstPicture(gone: gone) { replaced = true }.padding(-BurstView.margin).allowsHitTesting(false)
            }
        }
    }
}

/// Lays the thread out again on every frame. Animating the row's removal instead has the scroll view take the new height
/// at once, which jumped the whole chat down before it slid back.
struct Collapse: ViewModifier {
    private static let start = BurstView.duration + 0.05, length = 0.25
    static let end = start + length
    /// Between the thread's rows, and part of each so that it closes up too.
    static let gap: CGFloat = 6
    let gone: Bool
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content.padding(.bottom, Self.gap).fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .modifier(Shrink(by: gone ? 1 : 0, height: height))
            .animation(.smooth(duration: Self.length).delay(Self.start), value: gone)
    }

    private struct Shrink: ViewModifier, Animatable {
        var by: Double
        let height: CGFloat
        var animatableData: Double { get { by } set { by = newValue } }

        func body(content: Content) -> some View {
            content.frame(height: by > 0 ? max(0, height * (1 - by)) : nil, alignment: .top)
                .clipShape(Rectangle().inset(by: by > 0 ? 0 : -60))  // the burst itself runs past the row
                .opacity(1 - by)
        }
    }
}

private struct BurstPicture: NSViewRepresentable {
    let gone: Bool
    let started: () -> Void

    func makeNSView(context: Context) -> BurstView { BurstView() }
    func updateNSView(_ view: BurstView, context: Context) {
        guard gone, !view.started else { return }
        view.started = true
        // After this update: it takes a picture of the bubble under it.
        DispatchQueue.main.async {
            view.start()
            started()
        }
    }
}

final class BurstView: NSView {
    static let margin: CGFloat = 14
    private static let swell = 0.25
    static let duration = swell + Shatter.duration

    var started = false
    private let picture = CALayer()
    private var shatter: Shatter?
    private var link: CADisplayLink?
    private var begun: CFTimeInterval = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        picture.magnificationFilter = .nearest
        layer?.addSublayer(picture)
    }
    required init?(coder: NSCoder) { fatalError() }

    func start() {
        guard let root = sequence(first: self as NSView, next: \.superview).filter({ "\(type(of: $0))".hasPrefix("NSHostingView") }).last,
              bounds.width > 2 * Self.margin, bounds.height > 2 * Self.margin else { return }
        let bubble = root.convert(bounds.insetBy(dx: Self.margin, dy: Self.margin), from: self)
        guard let shot = root.bitmapImageRepForCachingDisplay(in: bubble) else { return }
        root.cacheDisplay(in: bubble, to: shot)
        guard let image = shot.cgImage else { return }
        // A photo is worked out at a lower resolution, so it costs about as much as a text.
        let scale = min(window?.backingScaleFactor ?? 2, sqrt(120_000 / (bounds.width * bounds.height)))
        let width = Int(bounds.width * scale), height = Int(bounds.height * scale)
        var pixels = [UInt32](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = Self.context(buffer.baseAddress, width, height) else { return }
            let area = CGRect(x: Self.margin * scale, y: Self.margin * scale, width: bubble.width * scale, height: bubble.height * scale)
            context.draw(image, in: area)
            context.setBlendMode(.sourceAtop)
            context.setFillColor(CGColor(gray: 1, alpha: 0.1))
            context.fill(area)
        }
        // Core Animation would otherwise grow the picture from nothing.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        shatter = Shatter(pixels: pixels, width: width, height: height, scale: Float(scale))
        picture.frame = bounds
        show(pixels)
        begun = CACurrentMediaTime()
        link = displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    override func viewDidMoveToWindow() { if window == nil { link?.invalidate() } }

    @objc private func tick() {
        let time = CACurrentMediaTime() - begun
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let swelled = min(1, time / Self.swell)
        picture.transform = CATransform3DMakeScale(1 + 0.07 * swelled * swelled, 1 + 0.07 * swelled * swelled, 1)
        guard time > Self.swell, let shatter else { return }
        guard time < Self.duration else {
            picture.contents = nil
            link?.invalidate()
            return
        }
        show(shatter.pixels(at: time - Self.swell))
    }

    private func show(_ pixels: [UInt32]) {
        guard let shatter else { return }
        var pixels = pixels
        picture.contents = pixels.withUnsafeMutableBytes { Self.context($0.baseAddress, shatter.width, shatter.height)?.makeImage() }
    }

    private static func context(_ data: UnsafeMutableRawPointer?, _ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}

private struct Shouts: ViewModifier {
    let on: Bool
    @State private var width: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var still

    private struct Pose { var size = 0.0, tilt = 0.0 }

    func body(content: Content) -> some View {
        // Long messages have less room to grow.
        let growth = still ? 0 : max(0.06, min(1.2, 270 / max(1, width) - 1))
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .keyframeAnimator(initialValue: Pose(), trigger: on) { view, pose in
                view.scaleEffect(1 + (on ? pose.size * growth : 0), anchor: .bottomTrailing)
                    .shadow(color: .black.opacity(on ? 0.45 * pose.size : 0), radius: 10)
                    .rotationEffect(.degrees(on ? pose.tilt * min(1, growth) : 0), anchor: .trailing)
            } keyframes: { _ in
                KeyframeTrack(\.size) {
                    CubicKeyframe(0.8, duration: 0.25)
                    CubicKeyframe(1, duration: 0.2)
                    LinearKeyframe(1, duration: 0.3)
                    CubicKeyframe(0, duration: 0.4)
                }
                KeyframeTrack(\.tilt) {
                    CubicKeyframe(4, duration: 0.18)  // left side down
                    CubicKeyframe(-4, duration: 0.12)
                    CubicKeyframe(1, duration: 0.1)
                    CubicKeyframe(-2, duration: 0.12)
                    CubicKeyframe(1, duration: 0.12)
                    CubicKeyframe(0, duration: 0.2)
                }
            }
    }
}
