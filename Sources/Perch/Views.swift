import AVFoundation
import KeyboardShortcuts
import QuickLookThumbnailing
import SwiftUI

/// Contents of the menu bar panel: one conversation, or why there is none.
struct PanelRoot: View {
    static let size = CGSize(width: 340, height: 540)
    let store: Store
    /// One focus for the whole panel. A switch swaps the views with a 0.3 s blur, and with a focus state per view the
    /// outgoing field kept focus until it was removed, then nothing had it.
    @FocusState private var focus: PanelField?

    /// The field to type in: the open chat's message box, or the list's search.
    private var ready: PanelField? {
        guard store.panelShown else { return nil }
        return store.panelChat.map { .composer($0.id) } ?? (store.newChat == nil ? .search : .recipient)
    }

    var body: some View {
        Group {
            if store.needsAccess {
                AccessView(store: store)
            } else if let error = store.readError {
                ContentUnavailableView("Can't read Messages", systemImage: "exclamationmark.bubble", description: Text(error))
            } else if let chat = store.panelChat {
                ConversationView(store: store, chat: chat, focus: $focus)
                    .id(chat.id)
                    .transition(.blurReplace)
            } else if store.newChat != nil {
                NewChatView(store: store, focus: $focus).transition(.blurReplace)
            } else {
                PeopleView(store: store, focus: $focus)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .coordinateSpace(.named("panel"))  // thumbnails report here, for Quick Look's zoom
        // The window grows from a pill while this blurs in, so pin the content to the top and clip it.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
        .blur(radius: store.panelShown ? 0 : 14)
        .opacity(store.panelShown ? 1 : 0)
        .onExitCommand(perform: store.hidePanel)
        // Ready to type the moment the panel opens or switches. A field that just appeared turns focus down for a
        // frame or two (in apps built against the macOS 26.5 SDK), so this asks each frame until it takes.
        .task(id: ready) {
            guard let ready else { return }
            for _ in 0..<30 {
                focus = ready
                if focus == ready { return }
                guard (try? await Task.sleep(for: .milliseconds(16))) != nil else { return }  // switched again
            }
        }
    }
}

extension View {
    /// `bar` over the top of a scroll view, whose content fades out as it slides under. The rows add the blur, with
    /// `frosts`. macOS's own scroll edge effect draws a line under the bar.
    func frostedTop(height: CGFloat, @ViewBuilder _ bar: () -> some View) -> some View {
        safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: height) }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.14), location: 0.45),
                                           .init(color: .black.opacity(0.45), location: 0.75), .init(color: .black, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: height + 14)
                    Color.black
                }
                .ignoresSafeArea()
            }
            .overlay(alignment: .top) { bar().frame(height: height) }
    }

    /// Blurs a row as it goes under a `frostedTop` bar of that height, more the further it's gone.
    func frosts(under height: CGFloat) -> some View {
        visualEffect { row, place in
            row.blur(radius: min(5, max(0, (height + 14 - place.frame(in: .named("panel")).maxY) / 5)))
        }
    }
}

/// The panel's text fields.
enum PanelField: Hashable {
    case search, recipient, newMessage
    case composer(Chat.ID)
}

/// Search keeps keyboard focus while the arrow keys move the selection through the results.
struct PeopleView: View {
    @Bindable var store: Store
    @State private var hovered: Chat.ID?
    @State private var position = ScrollPosition(idType: Chat.ID.self)
    private static let barHeight: CGFloat = 50
    let focus: FocusState<PanelField?>.Binding

    var body: some View {
        let results = store.searchResults
        let selected = store.searchSelection
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(results) { chat in
                    let isSelected = selected == chat.id
                    Button { open(chat) } label: {
                        HStack(spacing: 10) {
                            Avatar(image: store.photo(chat), name: store.name(chat), size: 28, members: store.members(chat))
                                .overlay {
                                    if store.isUnread(chat) {
                                        Circle().strokeBorder(store.appearance.unreadColor, lineWidth: 2)
                                    }
                                }
                            Text(store.name(chat)).lineLimit(1)
                            Spacer(minLength: 0)
                            switch store.menuBar[chat] {
                            case .hidden:
                                Image(systemName: "eye.slash").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityLabel("Hidden from menu bar")
                            case .pinned:
                                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary)
                                    .accessibilityLabel("Pinned")
                            case .recent: EmptyView()
                            }
                        }
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .foregroundStyle(isSelected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
                        .background(isSelected ? Color(nsColor: .selectedContentBackgroundColor)
                                    : hovered == chat.id ? Color(nsColor: .systemFill) : .clear,
                                    in: .rect(cornerRadius: 10, style: .continuous))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .onHover { hovered = $0 ? chat.id : nil }
                    .contextMenu { ChatMenu(store: store, chat: chat) }
                    .frosts(under: Self.barHeight)
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 6).padding(.bottom, 8)
        }
        .scrollPosition($position)
        .scrollIndicators(.never)
        .frostedTop(height: Self.barHeight) {
            TextField("Search", text: $store.searchQuery)
                .textFieldStyle(.plain)
                .focused(focus, equals: .search)
                .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                    guard key.modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return .ignored }
                    store.moveSearchSelection(by: key.key == .downArrow ? 1 : -1)
                    return .handled
                }
                .onSubmit {
                    let matches = store.searchResults
                    if let chat = matches.first(where: { $0.id == store.searchSelection }) ?? matches.first { open(chat) }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .padding(.trailing, 28)
                .background(.quaternary, in: .rect(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .trailing) {
                    Button { withAnimation(.smooth(duration: 0.2)) { store.newChat = NewChat() } } label: {
                        Image(systemName: "square.and.pencil").frame(width: 34, height: 34).contentShape(.rect)
                    }
                    .buttonStyle(.plain).help("New message").accessibilityLabel("New message")
                }
                .padding([.horizontal, .top], 12)
        }
        .onChange(of: selected) {
            if let selected { position.scrollTo(id: selected) }
        }
        .onChange(of: store.searchQuery) {
            store.searchSelection = store.panelChat == nil && store.panelShown ? results.first?.id : nil
            position.scrollTo(edge: .top)
        }
        .onChange(of: store.panelShown) {
            position.scrollTo(edge: .top)
        }
    }

    private func open(_ chat: Chat) {
        withAnimation(.smooth(duration: 0.3)) { store.panelChat = chat }
    }
}

/// The strip's right-click menu: what you can do with the chat under the pointer, if any, then Perch itself.
struct StripMenu: View {
    let store: Store
    let chat: Chat?
    let openChats: () -> Void
    /// Checks for a newer Perch now; nil in a build from a checkout, which doesn't update.
    let checkForUpdates: (() -> Void)?

    var body: some View {
        if let chat {
            Section(store.name(chat)) { ChatMenu(store: store, chat: chat) }  // brings its own divider
        } else {
            Button("Open Chats", action: openChats).globalKeyboardShortcut(.openChats)
            Divider()
        }
        if store.needsAccess {
            Button("Set Up \(perchName)…") { store.showSetup(.permissions) }
        } else {
            Button("Settings…") { store.showSetup(store.setupTab) }
        }
        if let checkForUpdates { Button("Check for Updates…", action: checkForUpdates) }
        Button("Quit \(perchName)") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

/// The menu for a conversation, on the strip and in the list behind "•••": what Messages offers, then its place in the
/// menu bar.
struct ChatMenu: View {
    let store: Store
    let chat: Chat

    var body: some View {
        let unread = store.isUnread(chat), muted = store.isMuted(chat)
        let shows = store.menuBar[chat]
        Button("Open in Messages", systemImage: "message") { store.openInMessages(chat) }
        Button(unread ? "Mark as Read" : "Mark as Unread", systemImage: unread ? "envelope.open" : "envelope.badge") {
            store.setRead(chat, unread)
        }
        Button(muted ? "Show Alerts" : "Hide Alerts", systemImage: muted ? "bell" : "bell.slash") { store.setMuted(chat, !muted) }
        Divider()
        Button(shows == .pinned ? "Unpin" : "Pin", systemImage: shows == .pinned ? "pin.slash" : "pin") {
            store.menuBar[chat] = shows == .pinned ? .recent : .pinned
        }
        .disabled(!store.canPin(chat))
        Button(shows == .hidden ? "Unhide in Menu Bar" : "Hide from Menu Bar", systemImage: shows == .hidden ? "eye" : "eye.slash") {
            store.menuBar[chat] = shows == .hidden ? .recent : .hidden
        }
        if store.menuBar.isOnly(chat) {
            Button("Show Everyone Again", systemImage: "person.2") {
                if let undo = store.menuBarUndo { store.menuBar = undo } else { store.menuBar.showsRecent = true }
            }
        } else {
            Button("Show Only \(chat.isGroup ? "This Group" : store.shortName(chat))", systemImage: "person.crop.square") {
                store.replaceMenuBar(with: store.menuBar.showingOnly(chat))
            }
        }
    }
}

struct AccessView: View {
    let store: Store

    var body: some View {
        ContentUnavailableView {
            Label("Full Disk Access", systemImage: "lock")
        } description: {
            Text("Perch reads your conversations from Messages.")
        } actions: {
            Button("Set Up \(perchName)") { store.showSetup(.permissions) }
        }
    }
}

struct ConversationView: View {
    @Bindable var store: Store
    let chat: Chat
    let focus: FocusState<PanelField?>.Binding
    @State private var dropping = false
    @State private var swipe: Swipe?
    @State private var rows = RowFrames()
    @State private var monitor: Any?
    /// Scrolled up past the newest message, so See more shows.
    @State private var above = false
    /// The open thread's messages are in the middle, or on their way there from their places in the chat.
    @State private var lifted = false
    /// Following the newest message, as Beeper's timeline does: set on reaching the end, cleared only by scrolling up
    /// yourself, so new messages and Perch's own scrolls never unpin it.
    @State private var pinned = true
    /// While the thread glides up to make room for what just came in: where its top is headed. Nil the rest of the time.
    @State private var gliding: CGFloat?
    @State private var glides = 0
    /// What the thread ended with when it last changed.
    @State private var end: End?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The id of the marker after the last row: what "the newest message" scrolls to.
    private static let end = "end"
    private static let headerHeight: CGFloat = 60

    /// A two-finger swipe on one message: finger travel so far, and whether it turned out sideways.
    private struct Swipe {
        let guid: String
        /// Toward the middle of the panel: right for their messages, left for mine.
        var way: CGFloat = 1
        var x: CGFloat = 0, y: CGFloat = 0
        var sideways: Bool?
        var momentum = false  // the swipe ended; its momentum events are swallowed too
        /// Finger travel toward the middle. Travel the other way doesn't move the message.
        var pull: CGFloat { max(0, x * way) }
        /// Follows the fingers up to the reply arrow, then drags.
        var shown: CGFloat { (pull <= replyReach ? pull : replyReach + (pull - replyReach) * 0.25) * way }
    }

    /// What the thread's height hangs on: its last message, what shows under it, and the lines and tapbacks messages have.
    private struct End: Equatable { var last: Int64?, typing: Bool, silenced: Bool, receipt: Int64?, replies: Int, tapbacks: Int }

    /// Holds the thread's top at `top`, wherever the scroll view has put it. The scroll view takes a new height in one
    /// step, and only scrolls to the end once it has, so the rows glide over that instead of jumping with it.
    private struct Glide: ViewModifier, Animatable {
        var top: CGFloat
        let on: Bool
        var animatableData: CGFloat { get { top } set { top = newValue } }

        func body(content: Content) -> some View {
            content.visualEffect { [top, on] rows, place in rows.offset(y: on ? top - place.frame(in: .named("panel")).minY : 0) }
        }
    }

    /// How far the newest message sits below what shows, the thread's height, and the message box's over it.
    private struct Fold: Equatable { var below: CGFloat, height: CGFloat, composer: CGFloat }

    /// Where each message row sits in the panel. A plain object, so scrolling doesn't re-render the thread.
    private final class RowFrames {
        var byGuid: [String: CGRect] = [:]
        /// The message whose reply opened the thread, and how far a swipe had pulled it.
        var pulled: (guid: String, x: CGFloat)?
        /// When they last scrolled. The chat also moves by itself as the message box grows.
        var scrolledAt = Date.distantPast
        /// The thread's top, when it isn't gliding.
        var top: CGFloat = 0
        /// How far the newest message sits below what shows.
        var below: CGFloat = 0
    }

    /// A message in the chat, with the time and the quote over it and its count of replies under it. Equatable on what it
    /// shows: a message landing goes through the chat five times, and built every row again each time.
    private struct Row: View, Equatable {
        nonisolated struct Shown: Equatable {
            let message: Message
            let time: String?
            /// The message it replies to, when that isn't right above, and how many replies that has.
            let original: Message?, others: Int
            let replies: Int?
            let avatar: Bool, swipe: CGFloat, receipt: Receipt?
            /// Its thread is open, so it has left the chat for the middle.
            let away: Bool
            /// The last of its replies in a row, and of the chat.
            let last: Bool, end: Bool
            /// It has been taken back, or all of its replies have.
            let gone: Bool, alone: Bool
        }
        let store: Store
        let chat: Chat
        let frames: RowFrames
        let open: (Message) -> Void
        /// How it comes in. Only matters as it's added, so a change doesn't count.
        let way: PopIn.Way?
        let shown: Shown

        nonisolated static func == (a: Self, b: Self) -> Bool { a.shown == b.shown && a.chat == b.chat }

        var body: some View {
            let m = shown.message
            if let time = shown.time {
                Text(time)
                    .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6).padding(.bottom, Collapse.gap)
            }
            if let original = shown.original {
                ThreadLink(original: original, reply: m, replies: shown.others) { open(original) }
                    .collapses(shown.gone && shown.last)
                    .frosts(under: headerHeight)
            }
            MessageRow(store: store, chat: chat, message: m, showAvatar: shown.avatar, swipe: shown.swipe, receipt: shown.receipt, reply: { open(m) })
                .equatable()
                .modifier(PopIn(way))
                .frosts(under: headerHeight)
                // Its guid is part of this, so it's reported again when a send gets one.
                .onGeometryChange(for: [String: CGRect].self) { [m.guid: $0.frame(in: .named("panel"))] } action: { if !m.isPending { frames.byGuid.merge($0) { $1 } } }
                .onDisappear { frames.byGuid[m.guid] = nil }
                .opacity(shown.away ? 0 : 1)
                // Room after a reply, so what it answers above and the chat below stay apart.
                .padding(.bottom, m.replyTo != nil && !shown.end && shown.last && shown.replies == nil ? 10 : 0)
                .collapses(shown.gone)
                .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.9, anchor: .bottomTrailing).combined(with: .opacity)))
            if let count = shown.replies {
                ThreadCount(count: count, mine: m.fromMe) { open(m) }
                    .collapses(shown.alone)
                    .transition(.line(from: m.fromMe ? 0.82 : 0.18))
                    .frosts(under: headerHeight)
            }
        }
    }

    var body: some View {
        let all = all, now = now, told = now.receipt, arrives = glides(to: now)
        let replies = Dictionary(grouping: all.compactMap(\.replyTo), by: \.self).mapValues(\.count)
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    // Every row laid out up front: a lazy stack guesses unseen heights and drops rows' pictures as they
                    // scroll away, so the thread jumped near the top. A thread opens with `MessagesDB.threadLength` messages.
                    VStack(spacing: 0) {
                        ForEach(Array(all.enumerated()), id: \.element.id) { i, m in
                            let next = i + 1 < all.count ? all[i + 1] : nil, original = quoted(m, after: i > 0 ? all[i - 1] : nil)
                            Row(store: store, chat: chat, frames: rows, open: openThread, way: m.isPending && m.text.isEmpty ? .sent : !m.fromMe && arrives ? .arrives : nil,
                                shown: .init(message: m, time: i == 0 || m.date.timeIntervalSince(all[i - 1].date) > 3600 ? separator.string(from: m.date) : nil,
                                             original: original, others: original.flatMap { replies[$0.guid] } ?? 0, replies: replies[m.guid],
                                             avatar: showsAvatar(m, before: next), swipe: pull(m), receipt: m.id == told ? m.receipt : nil,
                                             away: store.openThread[chat.id] == m.thread, last: next?.replyTo != m.replyTo, end: next == nil, gone: store.unsent.contains(m.guid),
                                             alone: !store.unsent.isEmpty && all.allSatisfy { $0.replyTo != m.guid || store.unsent.contains($0.guid) }))
                        }
                        if store.activity.typing {
                            TypingDots(photo: store.photo(chat), name: store.name(chat)).padding(.bottom, Collapse.gap)
                                .transition(.asymmetric(insertion: .scale(scale: 0.5, anchor: UnitPoint(x: 0.1, y: 1)).combined(with: .opacity), removal: .opacity))
                        }
                        if let silenced { silencedNote(silenced).padding(.bottom, Collapse.gap) }
                    }
                    .padding(.horizontal, 12)
                    // Rows close up and make room as the thread glides, not in one step under it.
                    .animation(reduceMotion || !arrives && root == nil ? nil : .smooth(duration: 0.35), value: now)
                    .modifier(Glide(top: gliding ?? rows.top, on: glides(to: now)))
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("panel")).minY } action: { if !glides(to: now) { rows.top = $0 } }
                    // Outside the glide: scrolling to it in the middle of one would stop short by however far is left.
                    Color.clear.frame(height: 2).id(Self.end)
                }
            }
            .defaultScrollAnchor(.bottom)
            // Rows only ever add at the end, so a fixed top anchor keeps what you're reading still; at the newest
            // message, the fold below follows them down. Changing the anchor live made SwiftUI jump to the bottom.
            .defaultScrollAnchor(.top, for: .sizeChanges)
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: Fold.self) {
                Fold(below: $0.contentSize.height - ($0.visibleRect.maxY - $0.contentInsets.bottom),
                     height: $0.contentSize.height, composer: $0.contentInsets.bottom)
            } action: { old, new in
                rows.below = new.below
                let resized = new.height != old.height || new.composer != old.composer
                if new.below <= 1 { pinned = true } else if !resized, new.below > old.below, rows.scrolledAt.timeIntervalSinceNow > -0.3 {  // scrolled up
                    pinned = false
                    gliding = nil
                }
                if resized, glides(to: now) {
                    if gliding == nil { gliding = rows.top }
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { gliding = PanelRoot.size.height - new.height - new.composer }
                }
                // Pinned: stay on the newest message as messages land or the box resizes. Scrolled on the next turn,
                // since a scroll set from inside this layout callback can be dropped, and again once an animated
                // change (a tapback, the reply bar) has settled, since one asked for while the height animates is too.
                // Not behind an open thread, where the chat stays put, as in Messages.
                if pinned && resized && root == nil {
                    Task {
                        proxy.scrollTo(Self.end, anchor: .bottom)
                        try? await Task.sleep(for: .milliseconds(450))
                        if pinned && root == nil { proxy.scrollTo(Self.end, anchor: .bottom) }
                    }
                }
                above = !pinned && new.below > 40
            }
            .scrollDisabled(root != nil)
            .blur(radius: lifted && root != nil ? 9 : 0).opacity(lifted && root != nil ? 0.3 : 1)
            // Closing a thread goes on to what came in meanwhile, unless they had scrolled up.
            .onChange(of: lifted) { if !lifted, pinned { withAnimation(.smooth(duration: 0.38)) { proxy.scrollTo(Self.end, anchor: .bottom) } } }
            .onChange(of: root == nil) {
                guard root == nil else { return }
                lifted = false  // closed from outside, or its messages are gone
                if pinned { proxy.scrollTo(Self.end, anchor: .bottom) }
            }
            .allowsHitTesting(!lifted)
            .accessibilityHidden(root != nil)
            .frostedTop(height: Self.headerHeight) { header }
            .overlay { if let root { thread(root) } }
            // Opening the panel, or sending, lands on the newest message, as in Messages and Beeper.
            .onChange(of: store.panelShown) { if store.panelShown { pinned = true; proxy.scrollTo(Self.end, anchor: .bottom) } }
            // An edit takes and leaves the box in one step, too quick for the follow above to stay on.
            .onChange(of: store.editing[chat.id]?.message.guid) {
                guard !above, root == nil else { return }
                pinned = true
                Task {
                    for wait in [50, 400] {
                        try? await Task.sleep(for: .milliseconds(wait))
                        pinned = true
                        proxy.scrollTo(Self.end, anchor: .bottom)
                    }
                }
            }
            .onChange(of: now, initial: true) { old, new in
                if new.last != old.last, all.last?.isPending == true, root == nil { pinned = true }
                if glides(to: new), gliding == nil { gliding = rows.top }
                end = new
                guard gliding != nil else { return }
                if pinned { proxy.scrollTo(Self.end, anchor: .bottom) }
                glides += 1
                Task { [glides] in
                    try? await Task.sleep(for: .milliseconds(600))
                    guard glides == self.glides, let top = gliding else { return }
                    rows.top = top
                    gliding = nil
                }
            }
            .overlay(alignment: .bottom) {
                ZStack { if above && !lifted {
                    Button {
                        pinned = true
                        withAnimation(.smooth(duration: 0.35)) { proxy.scrollTo(Self.end, anchor: .bottom) }
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30).contentShape(.circle)
                    }
                    .buttonStyle(.plain).glassEffect(.regular.interactive(), in: .circle)
                    .help("Newest messages").accessibilityLabel("Newest messages")
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
                } }
                .animation(.smooth(duration: 0.2), value: above)
            }
            // The thread runs on under the message box, whose glass blurs it, as in Messages.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                // With a thread open, everything sent goes in it.
                Composer(store: store, chat: chat, replying: lifted ? root : nil,
                         closeThread: closeThread, focus: focus)
            }
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2).padding(4)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            store.stage(urls, for: chat.id)  // into the message box; Send sends
            return true
        } isTargeted: { dropping = $0 }
        .onChange(of: messages, initial: true) {
            Preview.shared.urls = messages.flatMap { $0.media.map(\.url) }
        }
        .onAppear { monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { scrolled($0) ? nil : $0 } }
        .onDisappear {
            monitor.map(NSEvent.removeMonitor)
            monitor = nil  // it holds this view, which holds it
        }
    }

    /// What Messages writes when the other person has notifications silenced: gray over its button, indigo by itself.
    private func silencedNote(_ silenced: Activity.Silenced) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 4) {
                Image(systemName: "moon.fill")
                Text("\(store.shortName(chat)) has notifications silenced")
            }
            .foregroundStyle(silenced == .canNotify ? Color.secondary : .indigo)
            if silenced == .canNotify {
                Button {
                    Task { if await !store.activity.notifyAnyway(chat, about: messages.last) { store.showNotifyFailure(in: chat) } }
                } label: {
                    Text(store.activity.notifying ? "Notifying…" : "Notify Anyway")
                        .foregroundStyle(.indigo)
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(.primary.opacity(0.08), in: .rect(cornerRadius: 4, style: .continuous))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain).disabled(store.activity.notifying)
            }
        }
        .font(.caption.weight(.medium)).padding(.vertical, 6)
    }

    private var messages: [Message] { store.threads[chat.id] ?? [] }

    /// The thread, then my sends in this chat that chat.db doesn't have yet.
    private var all: [Message] { messages + store.pending.filter { $0.chatID == chat.id }.map(\.message) }

    private var silenced: Activity.Silenced? { chat.isGroup ? nil : store.activity.silenced(after: all.last) }

    private var now: End {
        let all = all
        return End(last: all.last?.id, typing: store.activity.typing, silenced: silenced != nil, receipt: Self.told(all),
                   replies: all.count { $0.replyTo != nil }, tapbacks: all.count { !$0.reactions.isEmpty || $0.mine != nil })
    }

    /// The message with "Delivered" or "Read" under it: my newest that has got there. The one before keeps its own until
    /// then, as in Messages.
    private static func told(_ all: [Message]) -> Int64? { all.last { $0.fromMe && $0.receipt?.arrived == true }?.id }

    /// Whether the thread is gliding, or about to because something was added to its end. A chat that has just loaded,
    /// or lost its last message, isn't, nor is one behind an open thread.
    private func glides(to now: End) -> Bool {
        gliding != nil || pinned && root == nil && end != nil && now != end && end?.last != nil && all.contains { $0.id == end?.last }
    }

    /// The message `m` replies to, unless it or another reply to it is right above.
    private func quoted(_ m: Message, after previous: Message?) -> Message? {
        guard let guid = m.replyTo, previous?.guid != guid, previous?.replyTo != guid else { return nil }
        return messages.first { $0.guid == guid }
    }

    /// The first message of the thread that's open.
    private var root: Message? { store.openThread[chat.id].flatMap { thread in messages.first { $0.thread == thread } } }

    /// Shows the thread `m` is in, or starts one, with the message box replying to it.
    private func openThread(_ m: Message) {
        rows.pulled = (m.guid, pull(m))
        store.openThread[chat.id] = m.thread
        Task {
            try? await Task.sleep(for: .milliseconds(20))  // its rows start out where they are in the chat
            withAnimation(.smooth(duration: 0.45)) { lifted = true }
        }
    }

    private func closeThread() {
        rows.pulled = nil
        withAnimation(.smooth(duration: 0.38)) { lifted = false } completion: {
            if !lifted { store.openThread[chat.id] = nil }  // unless it was opened again on the way
        }
    }

    /// Whether `m` ends its run of messages in the chat, where the picture goes. Their typing dots carry on
    /// the last run.
    private func showsAvatar(_ m: Message, before next: Message?) -> Bool {
        guard let next else { return m.fromMe || !store.activity.typing }
        return next.fromMe != m.fromMe || next.sender != m.sender
    }

    /// Where the thread's messages set out from, and go back to: their places in the chat, counting the scroll to the
    /// newest message that closing the thread makes when pinned. One that's scrolled out of sight keeps its distance
    /// from the nearest one that isn't, so they move as a group and never through each other.
    private func starts(_ thread: [Message]) -> [String: (top: CGFloat, seen: Bool)] {
        let frames = thread.map { rows.byGuid[$0.guid]?.offsetBy(dx: 0, dy: pinned ? -rows.below : 0) }
        let seen = frames.indices.filter { i in frames[i].map { $0.maxY > Self.headerHeight && $0.minY < PanelRoot.size.height - 60 } ?? false }
        guard !seen.isEmpty else { return [:] }
        var out: [String: (CGFloat, Bool)] = [:]
        for i in thread.indices {
            let near = seen.min { abs($0 - i) < abs($1 - i) }!
            let apart = (min(i, near)..<max(i, near)).reduce(0) { $0 + (frames[$1]?.height ?? 27) + Collapse.gap }
            out[thread[i].guid] = (frames[near]!.minY + (i < near ? -apart : apart), i == near)
        }
        return out
    }

    /// Carries a row from its place in the chat to its place in the thread, and back. One that didn't show there fades.
    private struct Lift: ViewModifier {
        let from: (top: CGFloat, seen: Bool)?
        /// How far a swipe had pulled it.
        let pulled: CGFloat
        let lifted: Bool
        @State private var top: CGFloat?
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            let start = reduceMotion ? nil : from
            content
                .offset(x: lifted ? 0 : pulled, y: lifted ? 0 : start.map { $0.top - (top ?? $0.top) } ?? 0)
                .opacity(lifted || start?.seen == true && top != nil ? 1 : 0)
                // Outside the offset, so this is where the row rests.
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("panel")).minY } action: { top = $0 }
        }
    }

    /// A message and its replies by themselves, over the blurred chat. A click beside them closes it.
    private func thread(_ root: Message) -> some View {
        let all = all, thread = all.filter { $0.thread == root.thread }
        let starts = starts(thread), told = Self.told(all)
        return GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    Text(separator.string(from: root.date)).font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
                        .padding(.bottom, Collapse.gap)
                        .modifier(Lift(from: thread.first.flatMap { starts[$0.guid] }.map { ($0.top - 34, false) }, pulled: 0, lifted: lifted))
                    ForEach(Array(thread.enumerated()), id: \.element.id) { i, m in
                        let next = i + 1 < thread.count ? thread[i + 1] : nil
                        let inChat = all.firstIndex { $0.id == m.id }.flatMap { $0 + 1 < all.count ? all[$0 + 1] : nil }
                        // On the way it looks just as it does in the chat, so nothing jumps as it leaves or lands.
                        MessageRow(store: store, chat: chat, message: m,
                                   showAvatar: !lifted ? showsAvatar(m, before: inChat)
                                       : next == nil || next?.fromMe != m.fromMe || next?.sender != m.sender,
                                   receipt: m.id == told ? m.receipt : nil,
                                   reply: { focus.wrappedValue = .composer(chat.id) })
                            .equatable()
                            .collapses(store.unsent.contains(m.guid))
                            .modifier(PopIn(m.isPending ? .rises : nil))
                            .modifier(Lift(from: starts[m.guid], pulled: rows.pulled?.guid == m.guid ? rows.pulled?.x ?? 0 : 0, lifted: lifted))
                    }
                    if let last = thread.last, last.id != told, let receipt = last.receipt, receipt.arrived {
                        Text(receipt.label).font(.caption2).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 34).padding(.top, -2)
                            .modifier(Lift(from: starts[last.guid].map { ($0.top + (rows.byGuid[last.guid]?.height ?? 27) + Collapse.gap - 2, false) },
                                           pulled: 0, lifted: lifted))
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
                .background { Color.clear.contentShape(.rect).onTapGesture(perform: closeThread) }
                // A reply moves the ones above it up to stay in the middle.
                .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: thread.map(\.id))
            }
            .defaultScrollAnchor(.bottom)
            .scrollIndicators(.never)
            .scrollClipDisabled()
        }
        .padding(.top, Self.headerHeight)
        .mask {  // under the header, as the chat is
            VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .init(x: 0, y: 0.6), endPoint: .bottom).frame(height: Self.headerHeight)
                Color.black
            }
            .ignoresSafeArea()
        }
    }

    /// How far the bubble has slid toward the middle of the panel, off its reply arrow.
    private func pull(_ m: Message) -> CGFloat {
        guard let swipe, swipe.guid == m.guid, swipe.sideways == true else { return 0 }
        return swipe.shown
    }

    /// Two fingers toward the middle of the panel pull a message off its reply arrow; letting go past the arrow
    /// replies, as in Messages. Up and down still scroll. Returns true for the events of a sideways swipe, so the
    /// thread stays put.
    private func scrolled(_ event: NSEvent) -> Bool {
        guard store.panelChat?.id == chat.id, root == nil else { return false }  // the chat being switched away from, or under a thread
        rows.scrolledAt = .now
        if event.phase.isEmpty && event.momentumPhase.isEmpty { return false }  // a mouse wheel
        if event.phase == .began {
            let at = Preview.shared.host.map { $0.convert(event.locationInWindow, from: nil) } ?? .zero
            swipe = rows.byGuid.first { $0.value.contains(at) }.map { hit in
                Swipe(guid: hit.key, way: messages.first { $0.guid == hit.key }?.fromMe == true ? -1 : 1)
            }
            return false
        }
        guard var s = swipe else { return false }
        if !event.momentumPhase.isEmpty {
            if event.momentumPhase == .ended { swipe = nil }
            return s.momentum
        }
        // Natural scrolling reports finger travel as is; classic scrolling reports it reversed.
        let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        switch event.phase {
        case .changed where s.sideways == nil:
            s.x += dx
            s.y += event.scrollingDeltaY
            if abs(s.x) + abs(s.y) > 6 { s.sideways = abs(s.x) > abs(s.y) }
            swipe = s.sideways == false ? nil : s
            return s.sideways == true
        case .changed where s.sideways == true:
            let before = s.pull >= replyReach
            s.x += dx
            if before != (s.pull >= replyReach) { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
            swipe = s
            return true
        case .ended, .cancelled:
            guard s.sideways == true else { swipe = nil; return false }
            if event.phase == .ended, s.pull >= replyReach, let m = messages.first(where: { $0.guid == s.guid }) {
                openThread(m)
            }
            withAnimation(.spring(duration: 0.3, bounce: 0.2)) {
                swipe = Swipe(guid: "", sideways: true, momentum: true)  // springs the row back, keeps eating momentum
            }
            return true
        default:
            return s.sideways == true
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Avatar(image: store.photo(chat), name: store.name(chat), size: 32, members: store.members(chat))
            VStack(alignment: .leading, spacing: 1) {
                Text(store.name(chat)).font(.headline).lineLimit(1)
                if let last = messages.last {  // iMessage has no online status, so this is the only "when"
                    Text("Last message \(last.date.formatted(.relative(presentation: .named, unitsStyle: .narrow)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button { store.openInMessages(chat) } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Open in Messages")
                .accessibilityLabel("Open in Messages")
        }
        .padding(14)
    }
}

/// "Today, 8:38 AM" for separators; `inline` gives "today, 8:38 AM" for use mid-sentence.
private let separator = relativeFormatter(.standalone)
private let inline = relativeFormatter(.middleOfSentence)

extension Receipt {
    /// Worth a line. Messages writes nothing while a message is on its way.
    var arrived: Bool { self != .sending && self != .sent }

    /// What Messages writes under the message.
    var label: String {
        switch self {
        case .sending: "Sending…"
        case .sent: "Sent"
        case .delivered: "Delivered"
        case .quiet: "Delivered Quietly"
        case .read(let date):
            "Read \(Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened) : inline.string(from: date))"
        case .failed: "Not Delivered"
        }
    }
}

private func relativeFormatter(_ context: Formatter.Context) -> DateFormatter {
    let f = DateFormatter()
    f.dateStyle = .short
    f.timeStyle = .short
    f.doesRelativeDateFormatting = true
    f.formattingContext = context
    return f
}

extension AnyTransition {
    /// A small line under a message, growing in from its middle, as Messages' do. `x` is where that is, in its own widths.
    static func line(from x: CGFloat = 0.5) -> AnyTransition { .asymmetric(insertion: .scale(scale: 0.2, anchor: UnitPoint(x: x, y: 0.5)).combined(with: .opacity), removal: .opacity) }
}

extension String {
    /// One to three emoji and nothing else.
    var isFewEmoji: Bool {
        (1...3).contains(count) && allSatisfy { c in
            c.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }
        }
    }
}

/// How a message comes in by itself. Its row is added without animation: the thread glides up to make room.
private struct PopIn: ViewModifier {
    enum Way {
        /// Mine: scales and fades in.
        case sent
        /// Theirs: fades in as it comes up with the thread.
        case arrives
        /// Mine, in an open thread: all the way up from the message box.
        case rises
    }
    private let way: Way?
    @State private var shown: Bool
    init(_ way: Way?) {
        self.way = way
        _shown = State(initialValue: way == nil)
    }
    func body(content: Content) -> some View {
        content.scaleEffect(shown || way != .sent ? 1 : 0.8, anchor: .bottomTrailing).opacity(shown || way == .rises ? 1 : 0)
            .visualEffect { [shown, way, box = MessageBoxLayout.resting] row, place in
                row.offset(y: shown || way != .rises ? 0 : max(0, box.minY - place.frame(in: .named("panel")).minY))
            }
            .onAppear { withAnimation(.smooth(duration: way == .rises ? 0.45 : 0.35)) { shown = true } }
    }
}

/// A message's bubble. One just sent leaves the message box, as in Messages: it starts as the box, blue, with the words
/// where they were typed, then draws in around them on their way to its place.
private struct Bubble: ViewModifier {
    let color: Color
    /// 0 as the box, 1 as the bubble.
    @State private var drawn: CGFloat
    @State private var size: CGFloat
    /// Sent from here, and still so once it's saved. Any other bubble only needs its color, not the way out of the box.
    @State private var leavesBox: Bool
    /// Where the right edge of my bubbles is, left of my picture.
    private static let right = PanelRoot.size.width - 42
    init(color: Color, leavesBox: Bool) {
        self.color = color
        _drawn = State(initialValue: leavesBox ? 0 : 1)
        _size = State(initialValue: leavesBox ? 0.8 : 1)
        _leavesBox = State(initialValue: leavesBox)
    }
    @ViewBuilder func body(content: Content) -> some View {
        if leavesBox { leaving(content) } else { content.background(color, in: .rect(cornerRadius: 14, style: .continuous)) }
    }
    private func leaving(_ content: Content) -> some View {
        content
            .visualEffect { [drawn, typed = MessageBoxLayout.words, right = Self.right] words, place in
                words.offset(x: (typed - (right - place.size.width + 10)) * (1 - drawn))
            }
            .background {
                GeometryReader { place in
                    let box = MessageBoxLayout.resting
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(color)
                        .padding(.leading, (box.minX - (Self.right - place.size.width)) * (1 - drawn))
                        .padding(.trailing, (Self.right - box.maxX) * (1 - drawn))
                }
            }
            .opacity(0.5 + drawn / 2)
            .scaleEffect(size, anchor: .bottomTrailing)
            .onAppear {
                withAnimation(.smooth(duration: 0.28)) { drawn = 1 }
                withAnimation(.smooth(duration: 0.4).delay(0.08)) { size = 1 }
            }
    }
}

/// Equatable on what it shows, so a change elsewhere in the thread, or a swipe on another row, skips it.
struct MessageRow: View, Equatable {
    let store: Store
    let chat: Chat
    let message: Message
    let showAvatar: Bool
    /// How far a two-finger swipe has pulled it toward replying.
    var swipe: CGFloat = 0
    /// Written under it: Messages does this for the thread's last message, when it's mine.
    var receipt: Receipt?
    var reply: () -> Void = {}
    /// No menu or tapbacks yet.
    private var isPending: Bool { message.isPending }
    @State private var picking = false
    /// The picker was opened by the menu's smiley, so it opens the Mac's emoji picker straight away.
    @State private var pickingAny = false
    /// The reaction has been sending long enough to say so. Its emoji is on the bubble from the start.
    @State private var slow = false
    private var change: Reactions.Change? { store.reactions.changes[message.guid] }

    /// One line under the bubble, "Delivered • Edited" as Messages writes it.
    private var status: String {
        if store.unsending.contains(message.guid) { return "Taking it back…" }
        let saving = store.savingEdits[message.guid]
        if let saving, saving != message.text { return "Saving edit…" }  // the thread can have the edit before Messages' automation finishes
        return [receipt?.label, message.edited || saving != nil ? "Edited" : nil].compactMap(\.self).joined(separator: " • ")
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if message.fromMe { Spacer(minLength: 40) } else { avatar }
            VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 4) {
                VStack(alignment: message.fromMe ? .trailing : .leading, spacing: 4) {
                    ForEach(Array(message.attachments.filter(\.isAudio).enumerated()), id: \.offset) { AudioChip(url: $1.url) }  // by place: saving a send moves its file
                    if !message.media.isEmpty { MediaGrid(items: message.media, trailing: message.fromMe) }
                    // A bare link shows as its card alone, as in Messages.
                    if !message.text.isEmpty, message.link == nil || message.text.contains(where: \.isWhitespace) {
                        let text = store.savingEdits[message.guid] ?? message.text
                        Group {
                            if text.isFewEmoji {  // big and bare, as in Messages
                                Text(text).font(.system(size: 42)).modifier(PopIn(isPending ? .sent : nil))
                            } else {
                                Text(linkified(text))
                                    .foregroundStyle(message.fromMe ? Color.white : .primary)
                                    .tint(message.fromMe ? Color.white : Color(nsColor: .linkColor))
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .modifier(Bubble(color: message.fromMe ? .solidBlue : Color(nsColor: .systemFill), leavesBox: isPending))
                            }
                        }
                            .contentShape(.rect)
                            .simultaneousGesture(TapGesture(count: 2).onEnded { picking = !isPending })  // links still take one click
                    }
                    if let link = message.link { LinkCard(link: link) }
                }
                .overlay(alignment: message.fromMe ? .topLeading : .topTrailing) {
                    // Tapbacks sit on the bubble's top corner, as in Messages: mine in blue.
                    HStack(spacing: -6) {
                        ForEach(Array(badges.enumerated()), id: \.offset) { _, badge in
                            Text(badge.emoji).font(.system(size: 11))
                                .frame(width: 22, height: 22)
                                .background(badge.mine ? Color.solidBlue : Color(nsColor: .systemGray), in: .circle)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .offset(x: message.fromMe ? -10 : 10, y: -12)
                }
                .bursts(ready: store.unsending.contains(message.guid), gone: store.unsent.contains(message.guid))
                .shouts(store.activity.notified == message.guid)
                .popover(isPresented: $picking, arrowEdge: .top) { tapbackBar }
                if let change, change.phase != .sending || slow {
                    reactionStatus(change)
                }
                if let when = store.reminders[message.guid], when > .now {
                    Label("Reminder \(inline.string(from: when))", systemImage: "bell.fill")
                        .font(.caption2).foregroundStyle(.secondary)
                        .transition(.blurReplace)
                }
                if !status.isEmpty {
                    // "Delivered" fades where it stands as "Read" grows in over it. No wider than a point to the row, so
                    // neither one's length moves the other, or takes room from the bubble.
                    ZStack {
                        Text(status).font(.caption2).foregroundStyle(receipt == .failed ? Color.red : .secondary).fixedSize()
                            .frame(width: 1, alignment: message.fromMe ? .trailing : .leading)
                            .id(status)
                            .transition(.line(from: message.fromMe ? -25 : 25))
                    }
                        .animation(.smooth(duration: 0.4), value: status)
                        .padding(.horizontal, 4)
                        .transition(.line(from: message.fromMe ? -5 : 5))
                        .opacity(store.unsent.contains(message.guid) ? 0 : 1)
                        .animation(.smooth(duration: 0.3), value: store.unsent.contains(message.guid))
                }
            }
            .contextMenu { if !isPending { RowMenu(row: self).labelStyle(.titleAndIcon) } }
            .task(id: change?.id) {
                slow = false
                guard change != nil, (try? await Task.sleep(for: .seconds(4))) != nil else { return }
                withAnimation(.smooth(duration: 0.2)) { slow = true }
            }
            .offset(x: swipe)
            .background(alignment: swipe < 0 ? .trailing : .leading) {
                // Laid out where the bubble rests, so it stays put while the bubble slides off it.
                Image(systemName: "arrowshape.turn.up.left.fill")
                    .foregroundStyle(abs(swipe) >= replyReach ? .primary : .secondary)
                    .frame(width: 28)
                    .scaleEffect(min(1, abs(swipe) / replyReach))
                    .opacity(min(1, abs(swipe) / replyReach))
            }
            if message.fromMe { avatar } else { Spacer(minLength: 40) }
        }
        .padding(.top, badges.isEmpty ? 0 : 10)  // room for the badges above the bubble
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.message == b.message && a.chat == b.chat && a.showAvatar == b.showAvatar
            && a.swipe == b.swipe && a.receipt == b.receipt
    }

    private var mine: String? { store.reactions.mine(message) }

    private func reactionStatus(_ change: Reactions.Change) -> some View {
        HStack(spacing: 6) {
            switch change.phase {
            case .sending:
                Text(change.desired == nil ? "Removing reaction…" : "Sending reaction…")
                    .foregroundStyle(.secondary)
            case .unconfirmed:
                Text(change.desired.map { "Couldn't confirm \($0)" } ?? "Couldn't confirm removal")
                Button("Retry") { store.retryReaction(on: message, in: chat) }
            case .needsAccess:
                Button("Allow \(Access.accessibility.title)") { NSWorkspace.shared.open(Access.accessibility.settings) }
                Button("Retry") { store.retryReaction(on: message, in: chat) }
            case .messagesHidden:
                Text("Messages is hidden.")
                Button("Show & Retry") { store.retryReaction(on: message, in: chat) }
                Button("Cancel") { store.reactions.dismiss(message.guid) }
            case .targetUnavailable:
                Text("Couldn't find this in Messages.")
                Button("Retry") { store.retryReaction(on: message, in: chat) }
                Button("Open Messages") {
                    store.reactions.dismiss(message.guid)
                    store.openInMessages(chat)
                }
            }
        }
        .font(.caption)
        .buttonStyle(.link)
        .padding(.horizontal, 4)
    }

    /// The row under the six, as in Messages: my custom tapback first, if I have one, then my recent emoji, five in all.
    private var recent: [String] {
        let custom = mine.flatMap { emoji in HiddenMessages.tapbacks.contains { $0.emoji == emoji } ? nil : emoji }
        return Array(([custom].compactMap(\.self) + store.recentEmoji.filter { $0 != custom }).prefix(5))
    }

    /// Messages' tapback picker, from a double-click or the menu's smiley: the six, then the recent row and the smiley
    /// for any other. Mine is marked; picking it again takes it off.
    private var tapbackBar: some View {
        let mine = mine
        let pick = { (emoji: String) in
            picking = false
            store.react(emoji, to: message, in: chat)
        }
        return VStack(spacing: 2) {
            if pickingAny { HidesWindow().frame(width: 0, height: 0) }
            HStack(spacing: 2) {
                ForEach(HiddenMessages.tapbacks, id: \.key) { tapback in
                    EmojiButton(emoji: tapback.emoji, selected: mine == tapback.emoji) { pick(tapback.emoji) }
                        .accessibilityLabel(tapback.key)
                }
            }
            HStack(spacing: 2) {
                ForEach(recent, id: \.self) { emoji in
                    EmojiButton(emoji: emoji, selected: mine == emoji) { pick(emoji) }
                }
                MoreEmoji(openAtOnce: pickingAny, cancelled: { picking = false }) { pick(HiddenMessages.plain($0)) }
            }
        }
        .padding(6)
        .onDisappear { pickingAny = false }
    }

    private var avatar: some View {
        Group {
            if showAvatar {
                let name = message.fromMe ? store.contacts.me?.name ?? "Me" : message.sender.map(store.contacts.name) ?? ""
                Avatar(image: message.fromMe ? store.contacts.myPhoto : message.sender.flatMap(store.contacts.photo), name: name, size: 22)
            } else {
                Color.clear  // keeps the indent; an empty Group takes no space
            }
        }
        .frame(width: 22, height: 22)
    }

    /// chat.db's tapbacks, theirs then mine, with mine swapped for the one on its way, if any.
    private var badges: [(emoji: String, mine: Bool)] {
        var theirs = message.reactions
        if let old = message.mine, let i = theirs.firstIndex(of: old) { theirs.remove(at: i) }
        return theirs.map { ($0, false) } + (mine.map { [($0, true)] } ?? [])
    }

    @ViewBuilder fileprivate var menu: some View {
        let urls = message.attachments.map(\.url)
        // The double-click picker's two rows. The Mac's emoji picker needs a text field to type into and a menu can't hold
        // one, so this smiley opens the double-click picker unseen, with the emoji picker already up.
        ControlGroup {
            ForEach(HiddenMessages.tapbacks, id: \.key) { tapback in
                Button { store.react(tapback.emoji, to: message, in: chat) } label: { Image(nsImage: emojiImage(tapback.emoji)) }
                    .accessibilityLabel(tapback.key)
            }
        }
        .controlGroupStyle(.palette)
        ControlGroup {
            ForEach(recent, id: \.self) { emoji in
                Button { store.react(emoji, to: message, in: chat) } label: { Image(nsImage: emojiImage(emoji)) }
            }
            Button("More emoji", systemImage: "face.smiling") {
                pickingAny = true
                picking = true
            }
        }
        .controlGroupStyle(.palette)
        Button("Reply", systemImage: "arrowshape.turn.up.left", action: reply)
        if message.canUndo() { Button("Undo Send", systemImage: "arrow.uturn.backward") { store.unsend(message, in: chat) } }
        if message.canEdit() { Button("Edit", systemImage: "pencil") { store.startEditing(message, in: chat) } }
        Button("Copy", systemImage: "doc.on.doc") {
            if urls.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(message.text, forType: .string)
            } else {
                Clipboard.copy(urls)
            }
        }
        if urls.isEmpty { ShareLink(item: message.text) } else { ShareLink(items: urls) }
        if !urls.isEmpty {
            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        }
        Divider()
        ForwardMenu(store: store, message: message, from: chat)
        Menu("Remind me", systemImage: "bell") {
            let cal = Calendar.current
            Button("In 1 hour") { remind(at: .now.addingTimeInterval(3600)) }
            if let d = cal.date(byAdding: .day, value: 1, to: .now).flatMap({ cal.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }) {
                Button("Tomorrow, 9:00") { remind(at: d) }
            }
            if let d = cal.nextDate(after: .now, matching: DateComponents(hour: 9, minute: 0, weekday: 2), matchingPolicy: .nextTime) {
                Button("Monday, 9:00") { remind(at: d) }
            }
        }
    }

    private func remind(at date: Date) {
        Task { await store.remind(message, in: chat, at: date) }
    }
}

/// A view of its own, so it's made on a right click, not for every row as a chat opens.
private struct RowMenu: View {
    let row: MessageRow
    var body: some View { row.menu }
}

/// A view of its own, so only it redraws when the chat list changes, not every row whose menu holds it.
private struct ForwardMenu: View {
    let store: Store
    let message: Message
    let from: Chat

    var body: some View {
        Menu("Forward to", systemImage: "arrowshape.turn.up.right") {
            ForEach(store.chats.filter { $0.id != from.id }.prefix(8)) { target in
                Button(store.name(target)) {
                    Task {
                        if !message.text.isEmpty { await store.send(message.text, to: target) }
                        for url in message.attachments.map(\.url) { await store.send(file: url, to: target) }
                    }
                }
            }
        }
    }
}

/// The message a reply answers, as Messages draws it: small and faint on its own side, so it doesn't read as another
/// message, with a line from it to the reply.
private struct ThreadLink: View {
    let original: Message
    let reply: Message
    let replies: Int
    let open: () -> Void
    @State private var quote = CGFloat(20)
    @State private var hovering = false

    var body: some View {
        let tint = original.fromMe ? Color.solidBlue : Color.primary, sameSide = original.fromMe == reply.fromMe
        Button(action: open) {
            VStack(alignment: original.fromMe ? .trailing : .leading, spacing: 3) {
                Text(original.text.isEmpty ? "Attachment" : original.text).font(.system(size: 10)).lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .foregroundStyle(tint.opacity(original.fromMe ? 0.75 : 0.5))
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(hovering ? 0.5 : original.fromMe ? 0.35 : 0.2)) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { quote = $0 }
                if replies > 1 { ThreadCount.label(replies).padding(sameSide ? original.fromMe ? .trailing : .leading : [], 12) }
                else if sameSide { Color.clear.frame(width: 1, height: 10) }  // room for the bar
            }
            .frame(maxWidth: 175, alignment: original.fromMe ? .trailing : .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityLabel("Reply to \(original.text.isEmpty ? "an attachment" : original.text). Open thread")
        .padding(.horizontal, 30)  // the avatars' column
        .frame(maxWidth: .infinity, alignment: original.fromMe ? .trailing : .leading)
        .background {
            Line(original: original.fromMe, reply: reply.fromMe, quote: quote, down: 20 + (reply.reactions.isEmpty ? 0 : 10))
                .stroke(.primary.opacity(0.16), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .padding(.top, 16)
    }

    /// On the left, turning in beside a bubble across from it. Between two on the same side it's a short bar down from
    /// the quote, so it never runs into a wide bubble.
    private struct Line: Shape {
        let original: Bool, reply: Bool
        /// The quote's height, and how far below this the middle of the reply's first line is.
        let quote: CGFloat, down: CGFloat

        nonisolated func path(in rect: CGRect) -> Path {
            let x: CGFloat = 42, reach: CGFloat = 20, turn: CGFloat = 10
            var path = Path()
            if original == reply {
                let side = original ? rect.maxX - x : x
                path.move(to: CGPoint(x: side, y: quote + 4))
                path.addLine(to: CGPoint(x: side, y: rect.maxY - 1))
            } else if original {
                path.move(to: CGPoint(x: x + reach, y: quote / 2))
                path.addLine(to: CGPoint(x: x + turn, y: quote / 2))
                path.addQuadCurve(to: CGPoint(x: x, y: quote / 2 + turn), control: CGPoint(x: x, y: quote / 2))
                path.addLine(to: CGPoint(x: x, y: rect.maxY))
            } else {
                let to = rect.maxY + down
                path.move(to: CGPoint(x: x, y: quote + 5))
                path.addLine(to: CGPoint(x: x, y: to - turn))
                path.addQuadCurve(to: CGPoint(x: x + turn, y: to), control: CGPoint(x: x, y: to))
                path.addLine(to: CGPoint(x: x + reach, y: to))
            }
            return path
        }
    }
}

/// "2 Replies" under the message they answer.
private struct ThreadCount: View {
    let count: Int, mine: Bool
    let open: () -> Void

    static func label(_ count: Int) -> some View {
        Text(count == 1 ? "1 Reply" : "\(count) Replies").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.solidBlue).padding(.horizontal, 9)
    }

    var body: some View {
        Button(action: open) { Self.label(count).contentShape(.rect) }
            .buttonStyle(.plain)
            .padding(.horizontal, 30).padding(.top, -2)
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

/// Messages' bubble while the other person types.
private struct TypingDots: View {
    let photo: NSImage?
    let name: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Avatar(image: photo, name: name, size: 22)
            Image(systemName: "ellipsis").font(.system(size: 22, weight: .bold)).foregroundStyle(.secondary)
                .symbolEffect(.variableColor.iterative.dimInactiveLayers.nonReversing, options: .repeat(.continuous), isActive: !reduceMotion)
                .frame(height: 7).padding(.horizontal, 11).padding(.vertical, 11)
            .background(Color(nsColor: .systemFill), in: .rect(cornerRadius: 14, style: .continuous))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement().accessibilityLabel("\(name) is typing")
    }
}

/// A message's photos and videos, laid out as Messages does: one on its own, two or three in a row, and more in a
/// stack under their count. Clicking the count opens the stack out into a grid, and again gathers it back.
struct MediaGrid: View {
    let items: [Attachment]
    /// Mine, so the count lines up on the right.
    var trailing = false
    @State private var open = false

    var body: some View {
        if items.count == 1 {
            Thumbnail(item: items[0])
        } else if items.count < 4 {
            grid
        } else {
            VStack(alignment: trailing ? .trailing : .leading, spacing: 6) {
                Button { withAnimation(.smooth(duration: 0.25)) { open.toggle() } } label: {
                    Label(count, systemImage: open ? "square.stack.fill" : "square.grid.2x2.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                if open { grid } else { stack }
            }
        }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(72), spacing: 4), count: min(3, items.count)), spacing: 4) {
            ForEach(items, id: \.self) { Thumbnail(item: $0, fill: CGSize(width: 72, height: 72)) }
        }
    }

    /// The first on top, and the next two tilted out from behind it.
    private var stack: some View {
        ZStack {
            ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.offset) { i, item in
                Thumbnail(item: item, fill: CGSize(width: 168, height: 216))
                    .shadow(color: .black.opacity(0.3), radius: 3)
                    .scaleEffect(1 - CGFloat(i) * 0.05)
                    .rotationEffect(.degrees(Double(i) * 3))
                    .offset(x: CGFloat(i) * 9)
                    .allowsHitTesting(i == 0)
            }
        }
        .padding(.trailing, 18)
    }

    private var count: String {
        "\(items.count) \(items.allSatisfy(\.isImage) ? "Photos" : items.allSatisfy(\.isVideo) ? "Videos" : "Items")"
    }
}

/// Quick Look thumbnail for any file type. Click zooms it into Quick Look; drag copies the file out.
struct Thumbnail: View {
    let item: Attachment
    /// Crops the picture to fill this; otherwise it fits in a `side` square.
    var fill: CGSize?
    private var side: CGFloat { Self.whole.width }
    @State private var loaded: NSImage?
    @State private var hovering = false

    private var size: CGSize { fill ?? Self.whole }
    static let whole = CGSize(width: 220, height: 220)

    var body: some View {
        let image = loaded ?? Thumbnails.made(item.url, size)
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: fill == nil ? .fit : .fill)
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: fill?.width ?? (image == nil ? side * 0.7 : nil), height: fill?.height ?? (image == nil ? side * 0.5 : nil))
        .frame(maxWidth: fill?.width ?? side, maxHeight: fill?.height ?? side)
        .overlay {
            if item.isVideo { Image(systemName: "play.fill").font(.title2).foregroundStyle(.white).shadow(radius: 4) }
        }
        .clipShape(.rect(cornerRadius: (fill?.width ?? side) < 100 ? 10 : 14, style: .continuous))
        .scaleEffect(hovering ? 1.02 : 1)
        .animation(.smooth(duration: 0.15), value: hovering)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { Preview.shared.toggle(item.url) }
        .draggable(item.url)
        .onGeometryChange(for: [URL: CGRect].self) { [item.url: $0.frame(in: .named("panel"))] } action: { Preview.shared.frames.merge($0) { $1 } }
        .task(id: item.url) {
            // A send's file moves as Messages saves it. The picture stays up until the moved file has one.
            if let image = await Thumbnails.make(item.url, size) { loaded = image }
            Preview.shared.images[item.url] = loaded
        }
    }
}

/// Pictures of files, kept so one that shows again (a file sent from the message box, or a message in its open thread)
/// is there from the first frame.
enum Thumbnails {
    private static let kept: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 60
        return cache
    }()

    private static func key(_ url: URL, _ size: CGSize) -> NSString { "\(url.path) \(size.width)x\(size.height)" as NSString }

    static func made(_ url: URL, _ size: CGSize) -> NSImage? { kept.object(forKey: key(url, size)).map(toShow) }

    static func make(_ url: URL, _ size: CGSize) async -> NSImage? {
        let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: 2, representationTypes: .thumbnail)
        guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage else { return nil }
        kept.setObject(image, forKey: key(url, size))
        return toShow(image)
    }

    /// The same pixels in an image of its own. Core Animation shows a copy of a picture and keeps that as long as the
    /// image it's of, so showing the ones kept here held each of them twice.
    private static func toShow(_ image: NSImage) -> NSImage {
        image.cgImage(forProposedRect: nil, context: nil, hints: nil)?.copy().map { NSImage(cgImage: $0, size: image.size) } ?? image
    }
}

/// The voice note playing now. Only one plays at a time, and closing the panel stops it.
var nowPlaying: AVAudioPlayer?

/// A voice note: click anywhere on it to play or pause.
struct AudioChip: View {
    let url: URL
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var bars: [CGFloat] = []
    @State private var duration: TimeInterval = 0
    /// How far it has played, 0...1. Kept when paused.
    @State private var progress = 0.0

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                // Counts up while it plays, as in Messages; shows the length otherwise.
                Text(Duration.seconds(duration * (playing || progress > 0 ? progress : 1))
                    .formatted(.time(pattern: .minuteSecond)))
                    .font(.caption).monospacedDigit()
                HStack(spacing: 2) {
                    ForEach(bars.indices, id: \.self) { i in
                        Capsule().frame(width: 2, height: max(2, bars[i] * 16))
                            .foregroundStyle(Double(i) / Double(bars.count) < progress ? .primary : .secondary)
                    }
                }
                .frame(height: 16)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(.quaternary, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause voice note" : "Play voice note")
        .task {
            duration = await Task.detached { [url] in (try? AVAudioFile(forReading: url)).map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0 }.value
            bars = await Task.detached { [url] in waveform(url) }.value
        }
    }

    private func toggle() {
        if player == nil { player = try? AVAudioPlayer(contentsOf: url) }
        guard let player else { return }
        if player.isPlaying { player.pause(); playing = false; return }
        nowPlaying?.stop()
        nowPlaying = player
        guard player.play() else { return }
        playing = true
        Task {
            while player.isPlaying {
                progress = player.currentTime / max(player.duration, 0.01)
                try? await Task.sleep(for: .milliseconds(50))
            }
            playing = false
            progress = player.currentTime / max(player.duration, 0.01)  // 0 once it finished, where it stopped otherwise
        }
    }
}

/// RMS loudness of the first 5 minutes in 28 buckets, normalised to 0...1. Reads a few thousand frames at a time,
/// since every voice note in a thread does this when it opens.
nonisolated func waveform(_ url: URL) -> [CGFloat] {
    let bins = 28
    guard let file = try? AVAudioFile(forReading: url),
          let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096) else { return [] }
    let total = min(file.length, AVAudioFramePosition(file.processingFormat.sampleRate * 300))
    var sums = [Float](repeating: 0, count: bins), counts = [Int](repeating: 0, count: bins)
    var read: AVAudioFramePosition = 0
    while read < total, (try? file.read(into: buffer, frameCount: AVAudioFrameCount(min(4096, total - read)))) != nil,
          buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] {
        for i in 0..<Int(buffer.frameLength) {
            let b = Int((read + AVAudioFramePosition(i)) * AVAudioFramePosition(bins) / total)
            sums[b] += samples[i] * samples[i]
            counts[b] += 1
        }
        read += AVAudioFramePosition(buffer.frameLength)
    }
    let rms = zip(sums, counts).map { $1 == 0 ? 0 : ($0 / Float($1)).squareRoot() }
    let peak = max(rms.max() ?? 0, .leastNonzeroMagnitude)
    return rms.map { CGFloat($0 / peak) }
}

struct Composer: View {
    let store: Store
    let chat: Chat
    /// The first message of the open thread, which a send goes in.
    let replying: Message?
    let closeThread: () -> Void
    let focus: FocusState<PanelField?>.Binding
    private var draft: String {
        get { store.textDrafts[chat.id] ?? "" }
        nonmutating set {
            store.textDrafts[chat.id] = newValue.isEmpty ? nil : newValue
            if editing == nil { store.activity.typed(newValue, in: chat) }
        }
    }
    @State private var pasteMonitor: Any?

    /// Hovering another avatar in the menu bar previews where a click goes.
    private var placeholder: String {
        if let other = store.hoverChat, other.id != chat.id { return "Switch to \(store.shortName(other))" }
        return replying == nil ? "Message" : "Reply"
    }

    private var editing: Message? { store.editing[chat.id]?.message }
    private var showsFiles: Bool { store.drafts[chat.id]?.isEmpty == false && editing == nil }

    private var recordingVoice: Bool { store.recorder.kind == .voice && store.recorder.chatID == chat.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if editing != nil {
                HStack(spacing: 6) {
                    Label("Editing", systemImage: "pencil")
                    Spacer(minLength: 0)
                    Button(action: cancel) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Cancel edit")
                }
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .transition(.blurReplace)
            }
            if showsFiles, let files = store.drafts[chat.id] {
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(files, id: \.self) { file in
                            DraftChip(url: file) { store.unstage(file, from: chat.id) }
                        }
                    }
                }
                .scrollIndicators(.never)
            }
            if let error = store.sendErrors[chat.id] {
                Text(error).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            let recorder = store.recorder
            if recorder.kind != nil, recorder.chatID == chat.id {
                HStack(spacing: 8) {
                    tool("xmark", "Discard recording") { recorder.discard() }
                    recording
                    if recorder.kind == .voice { ArrowButton(label: "Send", action: finishRecording) }
                }
            } else {
                let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                MessageBoxLayout(text: draft) {
                    field
                    HStack(spacing: 4) {
                        if editing != nil {
                            ArrowButton(label: "Save", symbol: "checkmark", action: sendAll).disabled(empty)
                        } else {
                            tool("mic", "Record voice") { store.record(.voice, for: chat) }.disabled(recorder.kind != nil)
                            if !empty || !store.drafts[chat.id, default: []].isEmpty { ArrowButton(label: "Send", action: sendAll) }
                        }
                    }
                    if editing == nil {
                        Menu {
                            Button("Attach Files…", systemImage: "paperclip", action: attach)
                            Button("Screenshot or Record", systemImage: "camera.viewfinder") { store.record(.screen, for: chat) }
                                .disabled(recorder.kind != nil)  // already recording for another chat
                        } label: {
                            BoxIcon(symbol: "plus")
                        }
                        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                        .help("Attach").accessibilityLabel("Attach")
                    }
                }
            }
        }
        .messageBox(files: showsFiles ? DraftChip.side + 6 : 0)
        .animation(.smooth(duration: 0.2), value: editing?.guid)
        .onChange(of: (editing ?? replying)?.guid) { if editing != nil || replying != nil { focus.wrappedValue = .composer(chat.id) } }
        // ⌘V with files or a picture on the clipboard puts them in the box, as a drop does. Text pastes as usual.
        .onAppear {
            pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard event.window is KeyablePanel, store.panelShown, store.panelChat?.id == chat.id,
                      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                      event.charactersIgnoringModifiers == "v",
                      let files = Clipboard.pastedFiles() else { return event }
                store.stage(files, for: chat.id)
                return nil
            }
        }
        .onDisappear {
            pasteMonitor.map(NSEvent.removeMonitor)
            pasteMonitor = nil  // it holds this view, which holds it
        }
    }

    private var field: some View {
        TextField(placeholder, text: Binding(get: { draft }, set: { draft = $0 }), axis: .vertical)
            .textFieldStyle(.plain)
            // One line while empty: a group's long "Note to…" or "Switch to…" is cut short instead of
            // wrapping, which grew the box and moved the thread each time the pointer crossed a face.
            .lineLimit(draft.isEmpty ? 1 : 5)  // a cap, not a 1...1 range, which SwiftUI faulted on 100 times an hour
            .focused(focus, equals: .composer(chat.id))
            .onSubmit(sendAll)
            .onKeyPress(.escape) {  // Esc drops the edit or closes the thread first, then closes the panel
                guard editing != nil || replying != nil else { return .ignored }
                cancel()
                return .handled
            }
    }

    /// What's being recorded, in place of the text.
    private var recording: some View {
        let recorder = store.recorder
        return HStack(spacing: 8) {
            if recordingVoice { LiveWaveform(levels: recorder.levels).frame(height: 20) }
            Group {
                if recorder.finishing {
                    Text("Preparing…")
                } else if recorder.kind == .screen {
                    Text(recorder.stopHint)
                } else {
                    TimelineView(.periodic(from: recorder.started, by: 1)) { context in
                        Text(Duration.seconds(context.date.timeIntervalSince(recorder.started)).formatted(.time(pattern: .minuteSecond)))
                    }
                    .monospacedDigit()
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: MessageBoxLayout.button, alignment: .leading)
    }

    /// Sends what's in the box: staged files, then the text. Clears the field at once; a failed send puts the
    /// text back so nothing typed is lost.
    private func sendAll() {
        if editing != nil {
            store.saveEdit(in: chat)
            return
        }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !store.drafts[chat.id, default: []].isEmpty else { return }
        let original = replying
        draft = ""
        let sent = store.sendDraft(text: text, to: chat, replyingTo: original)
        Task {
            if await !sent.value, draft.isEmpty {
                draft = text
            }
        }
    }

    private func cancel() {
        guard editing != nil else { return closeThread() }
        withAnimation(.smooth(duration: 0.2)) { store.stopEditing(in: chat) }
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        store.stage(panel.urls, for: chat.id)
        focus.wrappedValue = .composer(chat.id)  // for a caption
    }

    private func finishRecording() {
        store.finishRecording(to: chat, replyingTo: replying)
    }

    private func tool(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { BoxIcon(symbol: symbol) }
            .buttonStyle(.plain).foregroundStyle(.primary).help(label).accessibilityLabel(label)
    }
}

extension View {
    /// The glass pill a message is written in, in Muse's proportions: 42 points tall with round ends, which stay as the
    /// text grows. Muse's is 58, on a box half as wide again.
    /// `files` is how much of it staged files take up, so it can close after them.
    func messageBox(files: CGFloat = 0) -> some View {
        font(.system(size: MessageBoxLayout.font)).padding(9)
            .animation(files == 0 ? .smooth(duration: 0.35) : nil) { $0.modifier(MessageGlass(shown: files, files: files)) }  // not what's in it
            .padding(10)
    }
}

/// The message box's glass. Once its files are sent the box takes its new height in one step, for the thread to glide
/// to, and the glass alone comes down over it.
private struct MessageGlass: ViewModifier, Animatable {
    var shown: CGFloat
    let files: CGFloat
    var animatableData: CGFloat { get { shown } set { shown = newValue } }

    func body(content: Content) -> some View {
        let left = max(0, shown - files)
        content.padding(.top, left)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 21, style: .continuous))
            .padding(.top, -left)
    }
}

/// The inside of a message box, as ChatGPT lays it out: the field between its buttons while the text fits there on one
/// line, then across the whole box with the buttons in a row under it. The field comes first, then what goes on the
/// right, then what goes on the left, if anything.
struct MessageBoxLayout: Layout {
    static let font: CGFloat = 13, line: CGFloat = 16, most = 5
    static let button: CGFloat = 24
    private static let gap: CGFloat = 6, inset: CGFloat = 5
    /// Where the box is in the panel with one line in it, and where its words start (see `messageBox`).
    @MainActor static let resting = CGRect(x: 10, y: PanelRoot.size.height - 52, width: PanelRoot.size.width - 20, height: 42)
    @MainActor static let words: CGFloat = resting.minX + 9 + button + gap
    let text: String

    private struct Plan { var field: CGRect, size: CGSize }

    private func plan(_ width: CGFloat, _ subviews: Subviews) -> Plan {
        let left = subviews.count > 2 ? subviews[2].sizeThatFits(.unspecified).width : 0, right = subviews[1].sizeThatFits(.unspecified).width
        let between = CGRect(x: left + Self.gap, y: (Self.button - Self.line) / 2, width: max(0, width - left - right - Self.gap * 2), height: Self.line)
        guard Self.lines(text, width: between.width) > 1 else { return Plan(field: between, size: CGSize(width: width, height: Self.button)) }
        let across = max(0, width - Self.inset * 2), height = CGFloat(min(Self.most, Self.lines(text, width: across))) * Self.line
        return Plan(field: CGRect(x: Self.inset, y: Self.inset, width: across, height: height),
                    size: CGSize(width: width, height: Self.inset + height + Self.gap + Self.button))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        plan(proposal.width ?? 280, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let field = plan(bounds.width, subviews).field, middle = bounds.maxY - Self.button / 2
        subviews[0].place(at: CGPoint(x: bounds.minX + field.minX, y: bounds.minY + field.minY), proposal: ProposedViewSize(field.size))
        subviews[1].place(at: CGPoint(x: bounds.maxX, y: middle), anchor: .trailing, proposal: .unspecified)
        if subviews.count > 2 { subviews[2].place(at: CGPoint(x: bounds.minX, y: middle), anchor: .leading, proposal: .unspecified) }
    }

    /// How many lines the field wraps `text` onto. Asking the field instead is a letter or two early, which left an
    /// empty line under the text.
    static func lines(_ text: String, width: CGFloat) -> Int {
        guard !text.isEmpty, width > 0 else { return 1 }
        let storage = NSTextStorage(string: text, attributes: [.font: NSFont.systemFont(ofSize: font)])
        let layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        var count = layout.extraLineFragmentTextContainer == nil ? 0 : 1  // after a line break at the end
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in count += 1 }
        return max(1, count)
    }
}

/// An icon in a message box, with a circle behind it under the pointer.
private struct BoxIcon: View {
    let symbol: String
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Image(systemName: symbol).font(.system(size: 14)).opacity(enabled ? 1 : 0.35)
            .frame(width: MessageBoxLayout.button, height: MessageBoxLayout.button)
            .background(.primary.opacity(hovering && enabled ? 0.1 : 0), in: .circle)
            .contentShape(.circle).onHover { hovering = $0 }
    }
}

/// The round send button at the end of a message box.
struct ArrowButton: View {
    let label: String
    var symbol = "arrow.up"
    let action: () -> Void
    @State private var shown = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
                .foregroundStyle(enabled ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: MessageBoxLayout.button, height: MessageBoxLayout.button)
                .background(enabled ? AnyShapeStyle(Color.solidBlue) : AnyShapeStyle(.quaternary), in: .circle)
        }
        .buttonStyle(.plain).help(label).accessibilityLabel(label)
        .animation(.smooth(duration: 0.15), value: enabled)
        .scaleEffect(shown ? 1 : 0.8).opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.smooth(duration: 0.15)) { shown = true } }
    }
}

/// A link's card: the page's picture, title and site, from the preview Messages saved. Click opens the link.
struct LinkCard: View {
    let link: LinkPreview
    @State private var image: NSImage?

    var body: some View {
        Button { NSWorkspace.shared.open(link.url) } label: {
            VStack(alignment: .leading, spacing: 0) {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 240, height: min(160, 240 * image.size.height / max(image.size.width, 1)))
                        .clipped()
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(link.title ?? link.url.host() ?? link.url.absoluteString)
                        .font(.callout.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(link.site ?? link.url.host() ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(width: 240)
            .background(.quaternary)
            .clipShape(.rect(cornerRadius: 16, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(link.url.absoluteString)
        .task(id: link.image) {
            guard let file = link.image else { return }
            let data = await Task.detached { try? Data(contentsOf: file) }.value  // no extension, so read it as data
            image = data.flatMap(NSImage.init(data:))
        }
    }
}

/// How far a message is pulled sideways before letting go replies to it.
private let replyReach: CGFloat = 56

/// The microphone's loudness while recording, newest on the right. Quiet stretches read as dots.
struct LiveWaveform: View {
    let levels: [CGFloat]

    var body: some View {
        Canvas { context, size in
            let pitch: CGFloat = 4, count = Int(size.width / pitch)
            let shown = Array(repeating: 0, count: max(0, count - levels.count)) + levels.suffix(count)
            for (i, level) in shown.enumerated() {
                let h = max(2, level * size.height)
                let bar = CGRect(x: CGFloat(i) * pitch, y: (size.height - h) / 2, width: 2, height: h)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(level < 0.06 ? .secondary : .primary))
            }
        }
        .accessibilityHidden(true)
    }
}

/// One tapback in the double-click bar. Grows under the pointer.
private struct EmojiButton: View {
    let emoji: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(emoji).font(.system(size: 20))
                .frame(width: 34, height: 34)
                .background(selected ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .circle)
                .scaleEffect(hovering ? 1.15 : 1)
                .animation(.smooth(duration: 0.12), value: hovering)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The smiley that ends the tapback picker: opens the Mac's emoji picker and hands back the emoji you choose. The picker
/// types into whatever has focus, so an invisible field under the smiley takes focus first. `openAtOnce` opens it as
/// the smiley appears, for the right-click menu's smiley.
private struct MoreEmoji: View {
    var openAtOnce = false
    let cancelled: () -> Void
    let chosen: (String) -> Void
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: open) {
            Image(systemName: "face.smiling").font(.system(size: 20)).foregroundStyle(.secondary)
                .frame(width: 34, height: 34).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .background {
            TextField("", text: $typed).focused($focused).frame(width: 1, height: 1).opacity(0).accessibilityHidden(true)
        }
        .onChange(of: typed) { _, text in
            // Typed letters aren't tapbacks; digits are emoji only with a keycap after them.
            guard let last = text.last, let first = last.unicodeScalars.first?.properties,
                  first.isEmojiPresentation || first.isEmoji && last.unicodeScalars.count > 1 else {
                if openAtOnce { cancelled() }  // closed the emoji picker and went on typing
                return
            }
            chosen(String(last))
        }
        .accessibilityLabel("More emoji")
        .onAppear { if openAtOnce { open() } }
    }

    private func open() {
        focused = true
        DispatchQueue.main.async { NSApp.orderFrontCharacterPalette(nil) }
    }
}

/// Hides the popover it's in, frame and all.
private struct HidesWindow: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            window?.contentView?.superview?.alphaValue = 0
            window?.hasShadow = false
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

/// A file waiting in the message box: its thumbnail, and an × to take it out.
struct DraftChip: View {
    static let side: CGFloat = 52
    let url: URL
    let remove: () -> Void
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Rectangle().fill(.quaternary) }
        }
        .frame(width: Self.side, height: Self.side)
        .clipShape(.rect(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.6))
            }
            .buttonStyle(.plain).padding(3)
            .accessibilityLabel("Remove \(url.lastPathComponent)")
        }
        .help(url.lastPathComponent)
        .task(id: url) {
            image = await Thumbnails.make(url, CGSize(width: Self.side, height: Self.side))
            _ = await Thumbnails.make(url, Thumbnail.whole)  // for its bubble, once it's sent
        }
    }
}

/// Menu palettes draw images only, so a tapback's emoji is drawn into one.
private func emojiImage(_ emoji: String) -> NSImage {
    NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
        let text = NSAttributedString(string: emoji, attributes: [.font: NSFont.systemFont(ofSize: 18)])
        let size = text.size()
        text.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
        return true
    }
}

/// A contact photo, or initials on grey. Round unless given a corner radius (the menu bar uses rounded squares).
struct Avatar: View {
    let image: NSImage?
    let name: String
    var size: CGFloat = 28
    var cornerRadius: CGFloat?
    @Environment(\.colorScheme) private var scheme
    /// A group without a picture shows up to four of its members, clustered as in Messages.
    var members: [Member] = []

    struct Member {
        let image: NSImage?
        let name: String
    }

    /// Where each member's face sits in the cluster, as fractions of the avatar: centre x, centre y, diameter.
    /// Measured off Messages: a big face top-left, a medium one right, a small one below, a tiny one top-right.
    private static let clusters: [[(x: CGFloat, y: CGFloat, d: CGFloat)]] = [
        [(0.36, 0.36, 0.47), (0.70, 0.66, 0.40)],
        [(0.36, 0.36, 0.47), (0.745, 0.58, 0.36), (0.43, 0.765, 0.29)],
        [(0.36, 0.36, 0.47), (0.745, 0.58, 0.36), (0.43, 0.765, 0.29), (0.73, 0.26, 0.22)],
    ]

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else if members.count > 1 {
                ZStack {
                    Rectangle().fill(Color(nsColor: NSColor(white: scheme == .dark ? 0.3 : 0.82, alpha: 1)))  // solid, as Color.solidBlue
                    ForEach(Array(zip(members, Self.clusters[members.count - 2]).enumerated()), id: \.offset) { _, face in
                        Avatar(image: face.0.image, name: face.0.name, size: size * face.1.d)
                            .position(x: size * face.1.x, y: size * face.1.y)
                    }
                }
            } else {
                let initials = name.split(separator: " ").prefix(2).compactMap { $0.first(where: \.isLetter) }
                ZStack {
                    Rectangle().fill(.gray.gradient)
                    if initials.isEmpty { Image(systemName: "person.fill").font(.system(size: size * 0.5)) }
                    else { Text(String(initials).uppercased()).font(.system(size: size * 0.4, weight: .semibold)) }
                }
                .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius ?? size / 2, style: .continuous))
        .accessibilityLabel(name)
    }
}

private let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

/// Makes bare URLs in message text clickable.
private func linkified(_ text: String) -> AttributedString {
    var out = AttributedString(text)
    for match in linkDetector?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? [] {
        if let range = Range(match.range, in: out), let url = match.url {
            out[range].link = url
            out[range].underlineStyle = .single
        }
    }
    return out
}
