import SwiftUI

/// Who shows in the menu bar.
struct MenuBarSettings: Equatable {
    enum Choice { case pinned, recent, hidden }

    static let limits = 1...9
    var limit = 5
    /// Off, only pinned chats show, and the other spots stay empty.
    var showsRecent = true
    /// Pinned chats, by guid, in the order they were pinned.
    private(set) var pins: [String] = []
    private(set) var hidden: Set<String> = []

    static func load(from defaults: UserDefaults = .standard) -> Self {
        var settings = Self()
        let limit = defaults.integer(forKey: "menuBarLimit")
        if limits.contains(limit) { settings.limit = limit }
        settings.showsRecent = !defaults.bool(forKey: "menuBarSelectedOnly")
        settings.pins = defaults.stringArray(forKey: "pins") ?? []
        settings.hidden = Set(defaults.stringArray(forKey: "menuBarHidden") ?? [])
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(limit, forKey: "menuBarLimit")
        defaults.set(!showsRecent, forKey: "menuBarSelectedOnly")
        defaults.set(pins, forKey: "pins")
        defaults.set(Array(hidden), forKey: "menuBarHidden")
    }

    subscript(chat: Chat) -> Choice {
        get { hidden.contains(chat.guid) ? .hidden : pins.contains(chat.guid) ? .pinned : .recent }
        set {
            guard newValue != self[chat] else { return }
            pins.removeAll { $0 == chat.guid }
            hidden.remove(chat.guid)
            switch newValue {
            case .pinned:
                pins.append(chat.guid)
                limit = max(limit, min(pins.count, Self.limits.upperBound))  // a pinned chat always shows
            case .recent: break
            case .hidden: hidden.insert(chat.guid)
            }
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bar: MenuBarSettings { store.menuBar }
    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.2) }

    var body: some View {
        let matches = store.chats.filter { query.isEmpty || store.name($0).localizedCaseInsensitiveContains(query) }
        VStack(alignment: .leading, spacing: 12) {
            preview
            HStack {
                Text("Show up to").fontWeight(.medium)
                Spacer()
                Text("\(bar.limit) \(bar.limit == 1 ? "chat" : "chats")").monospacedDigit()
                Stepper("Show up to", value: $store.menuBar.limit.animation(motion), in: MenuBarSettings.limits).labelsHidden()
            }
            HStack {
                Text("Fill empty spots with recent chats").fontWeight(.medium)
                Spacer()
                Toggle("Fill empty spots with recent chats", isOn: $store.menuBar.showsRecent.animation(motion))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            search.padding(.top, 4)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let pinned = store.chats.count { bar[$0] == .pinned }
                    section("Pinned", note: pinned > bar.limit ? "\(bar.limit) of \(pinned) fit" : nil,
                            bar.pins.compactMap { guid in matches.first { $0.guid == guid } })
                    if bar.showsRecent {
                        section("Hidden", note: "Still in search and Messages", matches.filter { bar[$0] == .hidden })
                        section("When recent", matches.filter { bar[$0] == .recent })
                    } else {
                        section("Not shown", matches.filter { bar[$0] != .pinned })
                    }
                }
            }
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
            }
        }
        .padding(.bottom, 16)
    }

    /// The right end of a menu bar, with the chats that show right now.
    private var preview: some View {
        let visible = store.barChats
        return HStack(spacing: 6) {
            if visible.isEmpty {
                Text("Pin a chat to show it here.").font(.callout)
                Spacer()
                Image(systemName: "bubble.left.and.bubble.right").accessibilityLabel("Perch icon")
            } else {
                Spacer()
                ForEach(visible) { chat in
                    Avatar(image: store.photo(chat), name: store.name(chat), size: 28, cornerRadius: 11, members: store.members(chat))
                        .help(store.name(chat))
                        .accessibilityElement().accessibilityLabel(store.name(chat))
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            HStack(spacing: 12) {
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
            .padding(.leading, 10).accessibilityHidden(true)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background { PreviewBackdrop().overlay(.black.opacity(0.3)) }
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
            ForEach(chats) { row($0) }
        }
    }

    private func row(_ chat: Chat) -> some View {
        let name = store.name(chat)
        // Without recent chats there are two choices, so a hidden chat reads as not shown.
        let choice = Binding {
            bar.showsRecent || bar[chat] == .pinned ? bar[chat] : .recent
        } set: { new in
            withAnimation(motion) { store.menuBar[chat] = new }
        }
        return HStack(spacing: 10) {
            Avatar(image: store.photo(chat), name: name, size: 28, members: store.members(chat))
            Text(name).lineLimit(1).help(name)
            Spacer()
            Picker("Show \(name) in menu bar", selection: choice) {
                Text("Pinned").tag(MenuBarSettings.Choice.pinned).selectionDisabled(!store.canPin(chat))
                Text(bar.showsRecent ? "When recent" : "Don’t show").tag(MenuBarSettings.Choice.recent)
                if bar.showsRecent { Text("Hidden").tag(MenuBarSettings.Choice.hidden) }
            }
            .labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize()
        }
        .frame(height: 36)
    }
}
