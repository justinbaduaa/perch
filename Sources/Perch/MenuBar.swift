import SwiftUI

/// Who shows in the menu bar.
struct MenuBarSettings: Equatable {
    enum Choice { case pinned, recent, hidden }

    static let limits = 1...9
    var limit = 5
    /// Off, only pinned chats show, and the other spots stay empty.
    var showsRecent = true
    var markReadInMessages = false
    /// Pinned chats, by guid, in the order they were pinned.
    private(set) var pins: [String] = []
    private(set) var hidden: Set<String> = []

    static func load(from defaults: UserDefaults = .standard) -> Self {
        var settings = Self()
        let limit = defaults.integer(forKey: "menuBarLimit")
        if limits.contains(limit) { settings.limit = limit }
        settings.showsRecent = !defaults.bool(forKey: "menuBarSelectedOnly")
        settings.markReadInMessages = defaults.bool(forKey: "markReadInMessages")
        settings.pins = defaults.stringArray(forKey: "pins") ?? []
        settings.hidden = Set(defaults.stringArray(forKey: "menuBarHidden") ?? [])
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(limit, forKey: "menuBarLimit")
        defaults.set(!showsRecent, forKey: "menuBarSelectedOnly")
        defaults.set(markReadInMessages, forKey: "markReadInMessages")
        defaults.set(pins, forKey: "pins")
        defaults.set(Array(hidden), forKey: "menuBarHidden")
    }

    /// Hiding a pinned chat keeps its pin for when it's shown again, which setting `.recent` on it does.
    subscript(chat: Chat) -> Choice {
        get { hidden.contains(chat.guid) ? .hidden : pins.contains(chat.guid) ? .pinned : .recent }
        set {
            let now = self[chat]
            guard newValue != now else { return }
            hidden.remove(chat.guid)
            switch newValue {
            case .pinned: if !pins.contains(chat.guid) { pins.append(chat.guid) }
            case .recent: if now == .pinned { pins.removeAll { $0 == chat.guid } }
            case .hidden: hidden.insert(chat.guid)
            }
            let showing = pins.count { !hidden.contains($0) }
            limit = max(limit, min(showing, Self.limits.upperBound))  // a pinned chat always shows
        }
    }

    func isOnly(_ chat: Chat) -> Bool { !showsRecent && pins == [chat.guid] }

    func showingOnly(_ chat: Chat) -> Self {
        var new = self
        new.pins = [chat.guid]
        new.hidden.remove(chat.guid)
        new.showsRecent = false
        return new
    }

    /// The chats in the menu bar, given all of them newest first. One you're recording for goes first, so the recording
    /// is a click away after the panel closes.
    func visible(in chats: [Chat], recording: Chat.ID?) -> [Chat] {
        var shown = pins.compactMap { guid in chats.first { $0.guid == guid } }
        if showsRecent { shown = chats.filter { $0.id == recording } + shown + chats }
        var ids = Set<Chat.ID>()
        return Array(shown.filter { !hidden.contains($0.guid) && ids.insert($0.id).inserted }.prefix(limit))
    }
}

struct MenuBarView: View {
    @Bindable var store: Store
    @State private var query = ""
    @State private var spread = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bar: MenuBarSettings { store.menuBar }
    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.2) }

    var body: some View {
        let matches = store.chats.filter { query.isEmpty || store.name($0).localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 12) {
            preview
            HStack(spacing: 8) {
                Picker("Show", selection: $store.menuBar.showsRecent.animation(motion)) {
                    Text("Pinned and Recent").tag(true)
                    Text("Only Pinned").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text("Up to \(bar.limit)").monospacedDigit()
                Stepper("Most chats to show", value: $store.menuBar.limit.animation(motion), in: MenuBarSettings.limits).labelsHidden()
            }
            VStack(alignment: .leading, spacing: 3) {
                Toggle("Mark as Read in Messages", isOn: $store.menuBar.markReadInMessages)
                Text("When you view a chat in Perch. Requires \(Access.accessibility.title). Read receipts follow your Messages settings.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            search
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let pinned = store.chats.count { bar[$0] == .pinned }
                    section("Pinned", note: pinned > bar.limit ? "\(bar.limit) of \(pinned) fit" : nil,
                            bar.pins.compactMap { guid in matches.first { $0.guid == guid && bar[$0] == .pinned } })
                    if bar.showsRecent {
                        section("Hidden", note: "Still in search and Messages", matches.filter { bar[$0] == .hidden })
                        section("Recent", matches.filter { bar[$0] == .recent })
                    } else {
                        section("Everyone else", matches.filter { bar[$0] != .pinned })
                    }
                }
                .padding(.trailing, 22)
            }
            .padding(.trailing, -22)  // keeps the scroll bar in the window's margin, off the pins and eyes
            .overlay {
                if matches.isEmpty { Text(query.isEmpty ? "No chats available" : "No matching chats").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                Button("Restore Defaults") { withAnimation(motion) { store.replaceMenuBar(with: MenuBarSettings()) } }
                    .disabled(bar == MenuBarSettings())
                if let undo = store.menuBarUndo {
                    Button("Undo") { withAnimation(motion) { store.menuBar = undo } }
                }
                Spacer()
                Text("Hold ⌘ and drag the faces to move them.").font(.callout)
            }
        }
        .padding(.bottom, 16)
    }

    /// The right end of the menu bar as it is right now: faces stacked as in the real one, spreading under the pointer.
    private var preview: some View {
        let visible = store.barChats, size: CGFloat = 28, dark = scheme == .dark
        let scale = size / AvatarStrip.size, shape = RoundedRectangle(cornerRadius: AvatarStrip.corner * scale, style: .continuous)
        return HStack(spacing: 18) {
            if visible.isEmpty { Text("Pin a chat to show it here.").font(.callout) }
            Spacer()
            if visible.isEmpty {
                Image(systemName: "bubble.left.and.bubble.right").accessibilityLabel("Perch icon")
            } else {
                HStack(spacing: (spread ? AvatarStrip.gap : AvatarStrip.rest - AvatarStrip.size) * scale) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { i, chat in
                        Avatar(image: store.photo(chat), name: store.name(chat), size: size, cornerRadius: AvatarStrip.corner * scale,
                               members: store.members(chat))
                            .overlay { shape.strokeBorder(AvatarStrip.rim(dark: dark), lineWidth: 1) }
                            .help(store.name(chat))
                            .accessibilityElement().accessibilityLabel(store.name(chat))
                            .zIndex(Double(-i))
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                    }
                    if store.chats.count > visible.count {
                        Image(systemName: "ellipsis").font(.system(size: 9 * scale, weight: .heavy)).foregroundStyle(.primary)
                            .frame(width: size, height: size).background(AvatarStrip.moreTile(spread ? 1 : 0, dark: dark), in: shape)
                            .zIndex(-10).accessibilityHidden(true)
                    }
                }
                .onHover { over in withAnimation(motion) { spread = over } }
            }
            HStack(spacing: 12) {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
            .accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 52)
        // The middle of it, since the whole sky is too much for a strip. Clipping doesn't stop it taking clicks meant for
        // the tabs above and the buttons below.
        .background { Sky().frame(height: 160).allowsHitTesting(false) }
        .clipShape(.rect(cornerRadius: 16))
    }

    private var search: some View {
        HStack(spacing: 4) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search chats", text: $query).textFieldStyle(.plain)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8).frame(height: 28)
        .background(.quaternary, in: .rect(cornerRadius: 8))
    }

    @ViewBuilder private func section(_ title: String, note: String? = nil, _ chats: [Chat]) -> some View {
        if !chats.isEmpty {
            HStack {
                Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                if let note { Text(note).foregroundStyle(.secondary) }
            }
            .font(.callout).frame(height: 28)
            ForEach(chats) { MenuBarRow(store: store, chat: $0, motion: motion) }
        }
    }
}

/// A chat with its pin and its eye. A view of its own, so it redraws when it moves to another section: drawn by the list,
/// it kept the icons and actions it had before the move.
private struct MenuBarRow: View {
    let store: Store
    let chat: Chat
    let motion: Animation?

    var body: some View {
        let bar = store.menuBar, name = store.name(chat), choice = bar[chat]
        let pinned = choice == .pinned, hidden = choice == .hidden && bar.showsRecent
        return HStack(spacing: 10) {
            Avatar(image: store.photo(chat), name: name, size: 28, cornerRadius: 28 * AvatarStrip.corner / AvatarStrip.size,
                   members: store.members(chat))
                .opacity(hidden ? 0.45 : 1)
            Text(name).lineLimit(1).help(name).opacity(hidden ? 0.6 : 1)
            Spacer()
            toggle("pin", on: pinned, help: pinned ? "Unpin" : store.canPin(chat) ? "Pin, so it always shows" : "Nine chats are pinned already",
                   label: "Pin \(name)") { store.menuBar[chat] = pinned ? .recent : .pinned }
                .disabled(!store.canPin(chat))
            if bar.showsRecent {  // with only pinned chats showing, there's nothing to hide
                toggle(hidden ? "eye.slash" : "eye", on: hidden, help: hidden ? "Show in the menu bar again" : "Hide from the menu bar",
                       label: "Hide \(name)") { store.menuBar[chat] = hidden ? .recent : .hidden }
                    .padding(.trailing, -4)  // lines the eye itself up with the edge, which clips past it
            }
        }
        .frame(height: 36)
    }

    /// An icon that fills with the accent color while it's on.
    private func toggle(_ symbol: String, on: Bool, help: String, label: String, action: @escaping () -> Void) -> some View {
        Button { withAnimation(motion, action) } label: {
            Image(systemName: symbol).symbolVariant(on ? .fill : .none).font(.system(size: 13, weight: .medium))
                .foregroundStyle(on ? Color.accentColor : .primary.opacity(0.55))
                .frame(width: 28, height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(label).accessibilityAddTraits(on ? .isSelected : [])
    }
}
