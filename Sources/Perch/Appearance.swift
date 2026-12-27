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
    var showMyAvatar = true
    var showDirectAvatar = true

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        mode = try values.decode(Mode.self, forKey: .mode)
        opacity = try values.decode(Double.self, forKey: .opacity)
        customRing = try values.decodeIfPresent(RingColor.self, forKey: .customRing)
        showMyAvatar = try values.decodeIfPresent(Bool.self, forKey: .showMyAvatar) ?? true
        showDirectAvatar = try values.decodeIfPresent(Bool.self, forKey: .showDirectAvatar) ?? true
    }

    func showsAvatar(fromMe: Bool, isGroup: Bool) -> Bool {
        fromMe ? showMyAvatar : isGroup || showDirectAvatar
    }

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

/// Liquid Glass with the opacity setting's background color over it, or under it for the small floating controls.
final class PanelSurface: NSView {
    enum Kind { case chat, control }
    private let kind: Kind
    private let glass = NSGlassEffectView()
    private let cover = Cover()

    var cornerRadius: CGFloat = 0 {
        didSet {
            glass.cornerRadius = cornerRadius
            cover.layer?.cornerRadius = cornerRadius
        }
    }

    var opacity: Double = 0 {
        didSet {
            cover.alphaValue = kind == .chat ? Self.tint(opacity) : opacity
            if kind == .chat { glass.isHidden = opacity == 1 }  // nothing shows through, so don't draw it
        }
    }

    /// A chat always keeps some color over the glass, so its text reads over a window of the opposite brightness.
    /// Most of the way there by the default 30%.
    static func tint(_ opacity: Double) -> Double { 0.2 + 0.8 * opacity.squareRoot() }

    init(_ kind: Kind = .control) {
        self.kind = kind
        super.init(frame: .zero)
        cover.wantsLayer = true
        // At Solid the floating controls still need glass over their opaque background.
        for background in kind == .control ? [cover, glass] : [glass, cover] {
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
        let surface = PanelSurface(.chat)
        surface.cornerRadius = 20
        return surface
    }

    func updateNSView(_ surface: PanelSurface, context: Context) {
        surface.opacity = opacity
    }
}

struct AppearanceView: View {
    @Binding var appearance: PerchAppearance
    @Environment(\.colorScheme) private var scheme
    private static let presets: [Color] = [.blue, .teal, .green, .orange, .pink, .purple]

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            preview
            HStack(spacing: 16) {
                ForEach(PerchAppearance.Mode.allCases, id: \.self) { modeCard($0) }
            }
            HStack(spacing: 14) {
                Text("Glass opacity").fontWeight(.medium)
                Slider(value: $appearance.opacity, in: 0...1) {
                    Text("Glass opacity")
                } minimumValueLabel: { Text("Clear") } maximumValueLabel: { Text("Solid") }
                .labelsHidden()
                Text(appearance.opacity, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
            HStack(spacing: 10) {
                Text("Unread ring").fontWeight(.medium)
                Spacer()
                ForEach(Self.presets, id: \.self) { color in
                    let selected = appearance.matches(color)
                    Button { appearance.unreadColor = color } label: { swatch(color, selected: selected) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Use \(color.description) for unread chats"))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
                customColor
            }
            VStack(alignment: .leading, spacing: 7) {
                Toggle("Show my photo next to my messages", isOn: $appearance.showMyAvatar)
                Toggle("Show the other person’s photo in one-on-one chats", isOn: $appearance.showDirectAvatar)
            }
            .padding(.top, 6)
            Spacer(minLength: 0)
            Button("Restore Defaults") { appearance = PerchAppearance() }
                .disabled(appearance == PerchAppearance())
        }
        .padding(.bottom, 16)
    }

    // MARK: Preview

    /// Perch as it looks right now: two unread faces in the menu bar, and a chat hanging under one.
    private var preview: some View {
        ZStack(alignment: .topTrailing) {
            Sky()
            chat.padding(.top, 40).padding(.trailing, 60)
            HStack(spacing: 5) {
                Spacer()
                ForEach(0..<5) { i in
                    Face(index: i, size: 24).overlay {
                        if i == 0 || i == 3 {
                            RoundedRectangle(cornerRadius: 24 * 0.4, style: .continuous).strokeBorder(appearance.unreadColor, lineWidth: 2)
                        }
                    }
                }
                HStack(spacing: 12) {
                    Image(systemName: "wifi")
                    Image(systemName: "battery.75percent")
                }
                .padding(.leading, 12)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 14).frame(height: 36)
            .background(.black.opacity(scheme == .dark ? 0.28 : 0.12))
        }
        .frame(height: 180, alignment: .top)
        .clipShape(.rect(cornerRadius: 16))
        .accessibilityHidden(true).allowsHitTesting(false)  // the chat runs on under the mode pictures
    }

    private var chat: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Face(index: 1, size: 26)
                Text(Face.names[1]).fontWeight(.semibold)
            }
            .padding(.bottom, 4)
            HStack(spacing: 8) {
                if appearance.showDirectAvatar { Face(index: 1, size: 22) }
                Text("Coffee at 10?").padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.quaternary, in: .rect(cornerRadius: 15))
            }
            HStack(spacing: 8) {
                Text("Already in line. Oat latte?").foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Color.solidBlue, in: .rect(cornerRadius: 15))
                if appearance.showMyAvatar { Face(index: 2, size: 22) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(width: 262, height: 200)  // runs off the bottom, as the panel is taller than this
        .background { PreviewSurface(opacity: appearance.opacity) }
    }

    // MARK: Mode

    private func modeCard(_ mode: PerchAppearance.Mode) -> some View {
        let selected = appearance.mode == mode
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button { appearance.mode = mode } label: {
            VStack(spacing: 7) {
                ZStack {
                    ModePicture(dark: mode == .dark)
                    if mode == .system {
                        ModePicture(dark: true).mask(alignment: .trailing) { GeometryReader { g in
                            Rectangle().frame(width: g.size.width / 2).offset(x: g.size.width / 2)
                        } }
                    }
                }
                .frame(height: 74).clipShape(shape)
                .overlay { shape.strokeBorder(Color(nsColor: .separatorColor)) }
                .padding(4)
                .overlay {
                    if selected { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2.5) }
                }
                Text(mode.rawValue).fontWeight(selected ? .semibold : .regular)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(mode.rawValue) mode")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A tiny Perch in one mode.
    private struct ModePicture: View {
        let dark: Bool

        var body: some View {
            let ink = dark ? Color.white : .black
            ZStack(alignment: .top) {
                Color(white: dark ? 0.3 : 0.78)
                HStack(spacing: 3) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ink.opacity(0.5)).frame(width: 7, height: 7)
                    }
                }
                .frame(maxWidth: .infinity).frame(height: 13).background(Color(white: dark ? 0.16 : 0.93))
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(ink.opacity(0.25)).frame(width: 34, height: 9)
                    Capsule().fill(Color.solidBlue).frame(width: 42, height: 9).frame(maxWidth: .infinity, alignment: .trailing)
                    Capsule().fill(ink.opacity(0.25)).frame(width: 26, height: 9)
                }
                .padding(9).frame(width: 84, height: 80, alignment: .top)
                .background(Color(white: dark ? 0.13 : 1), in: .rect(cornerRadius: 9))
                .padding(.top, 19)
            }
            .frame(height: 74, alignment: .top)
        }
    }

    // MARK: Ring color

    private func swatch(_ fill: some ShapeStyle, selected: Bool) -> some View {
        Circle().fill(fill).frame(width: 22, height: 22)
            .overlay {
                if selected { Circle().strokeBorder(.primary, lineWidth: 2).padding(-4) }
            }
            .padding(2)
            .contentShape(.circle)
    }

    /// The system's color well under a color wheel, which shows the picked color once there is one.
    private var customColor: some View {
        let custom = !Self.presets.contains(where: appearance.matches)
        let wheel = AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red], center: .center)
        return swatch(custom ? AnyShapeStyle(appearance.unreadColor) : AnyShapeStyle(wheel), selected: custom)
            .accessibilityHidden(true).allowsHitTesting(false)  // its circle took the clicks meant for the well
            .overlay {
                ColorPicker("Custom unread color", selection: $appearance.unreadColor, supportsOpacity: false)
                    .labelsHidden().opacity(0.02).frame(width: 26, height: 26).clipped()
            }
            .help("Pick another color")
    }
}
