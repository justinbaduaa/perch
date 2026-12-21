import SwiftUI

struct PerchAppearance: Codable, Equatable {
    enum Mode: String, CaseIterable, Codable {
        case system = "System", light = "Light", dark = "Dark"

        var appearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    var mode: Mode = .system
    var opacity = 0.3
    private var customRing: RingColor?

    /// Keep the linear components so saving a preset doesn't change its value on reload.
    private struct RingColor: Codable, Equatable {
        let red, green, blue: Double

        init(_ color: Color) {
            let value = color.resolve(in: EnvironmentValues())
            red = Double(value.linearRed)
            green = Double(value.linearGreen)
            blue = Double(value.linearBlue)
        }

        var color: Color { Color(.sRGBLinear, red: red, green: green, blue: blue) }
    }

    var unreadColor: Color {
        get { customRing?.color ?? .blue }
        set { customRing = newValue == .blue ? nil : RingColor(newValue) }
    }

    func matches(_ color: Color) -> Bool {
        if let customRing { return customRing == RingColor(color) }
        return color == .blue
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: "appearance"),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              (0...1).contains(value.opacity) else { return Self() }
        return value
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: "appearance") }
    }
}

/// The chat and its preview use the same window material. Floating controls use Liquid Glass.
final class PanelSurface: NSView {
    enum Kind { case chat, preview, control }
    private let effect: NSView
    private let cover = Cover()

    var cornerRadius: CGFloat = 0 {
        didSet {
            if let glass = effect as? NSGlassEffectView {
                glass.cornerRadius = cornerRadius
            } else {
                effect.layer?.cornerRadius = cornerRadius
            }
            cover.layer?.cornerRadius = cornerRadius
        }
    }

    var opacity: Double = 0 {
        didSet {
            cover.alphaValue = opacity
            if effect is NSVisualEffectView { effect.isHidden = opacity == 1 }
        }
    }

    init(_ kind: Kind = .control) {
        switch kind {
        case .control:
            effect = NSGlassEffectView()
        case .chat, .preview:
            let material = NSVisualEffectView()
            material.material = .underWindowBackground
            material.blendingMode = kind == .chat ? .behindWindow : .withinWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.masksToBounds = true
            effect = material
        }
        super.init(frame: .zero)
        cover.wantsLayer = true
        cover.alphaValue = opacity
        // At Solid the floating controls still need glass over their opaque background.
        let layers = kind == .control ? [cover, effect] : [effect, cover]
        for background in layers {
            background.frame = bounds
            background.autoresizingMask = [.width, .height]
            addSubview(background)
        }
    }

    required init?(coder: NSCoder) { fatalError("not used from nibs") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The solid background. An NSBox never drew its fill below full alpha on macOS 27, so the opacity slider did
    /// nothing and dragging it to Solid left the panel with no background.
    private final class Cover: NSView {
        override var wantsUpdateLayer: Bool { true }

        override func updateLayer() {
            layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.borderWidth = 1
        }
    }
}

private struct PreviewSurface: NSViewRepresentable {
    let opacity: Double

    func makeNSView(context: Context) -> PanelSurface {
        let surface = PanelSurface(.preview)
        surface.cornerRadius = 20
        return surface
    }

    func updateNSView(_ surface: PanelSurface, context: Context) {
        surface.opacity = opacity
    }
}

/// The wallpaper behind the previews in settings.
struct PreviewBackdrop: View {
    var body: some View {
        LinearGradient(colors: [.indigo, .teal, .orange], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct AppearanceView: View {
    @Binding var appearance: PerchAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            preview
            HStack {
                Text("Mode").fontWeight(.medium)
                Spacer()
                Picker("Mode", selection: $appearance.mode) {
                    ForEach(PerchAppearance.Mode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 230)
            }
            Divider()
            VStack(spacing: 8) {
                HStack {
                    Text("Glass opacity").fontWeight(.medium)
                    Spacer()
                    Text(appearance.opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Slider(value: $appearance.opacity, in: 0...1) {
                    Text("Glass opacity")
                } minimumValueLabel: { Text("Clear") } maximumValueLabel: { Text("Solid") }
                .labelsHidden()
            }
            Divider()
            HStack {
                Text("Unread ring color").fontWeight(.medium)
                Spacer()
                ForEach([Color.blue, .teal, .green, .orange, .pink, .purple], id: \.self) { color in
                    let selected = appearance.matches(color)
                    Button { appearance.unreadColor = color } label: {
                        Circle().fill(color).frame(width: 20, height: 20)
                            .overlay {
                                if selected { Circle().strokeBorder(.primary, lineWidth: 1.5).padding(-3) }
                            }
                            .padding(2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Use \(color.description) for unread chats"))
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                ColorPicker("Custom unread color", selection: $appearance.unreadColor, supportsOpacity: false)
                    .labelsHidden().fixedSize()
            }
            Spacer(minLength: 0)
            Button("Restore Defaults") { appearance = PerchAppearance() }
                .disabled(appearance == PerchAppearance())
        }
        .padding(.bottom, 16)
    }

    private var preview: some View {
        ZStack {
            PreviewBackdrop().overlay(Color.black.opacity(0.14))
            HStack(spacing: 12) {
                Avatar(image: nil, name: "Jamie", size: 34, cornerRadius: 14)
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(appearance.unreadColor, lineWidth: 2.5)
                    }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Jamie").fontWeight(.semibold)
                    Text("Coffee at 10?").foregroundStyle(.secondary)
                }
                Spacer()
                Text("now").font(.caption).foregroundStyle(.secondary)
            }
            .padding(18)
            .frame(width: 262)
            .background { PreviewSurface(opacity: appearance.opacity) }
        }
        .frame(height: 144)
        .clipShape(.rect(cornerRadius: 16))
        .accessibilityHidden(true)
    }
}
