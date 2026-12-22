import KeyboardShortcuts
import SwiftUI

/// The first launch, one thing at a time: what Perch is, the access it needs, then a try at the real thing.
enum OnboardingPage: Int, CaseIterable {
    case welcome, access, extras, click, drop, shortcut, ready

    /// The picture to practise dropping. It never stays in a message box once they move on.
    static let photo = Bundle.main.url(forResource: "Lake", withExtension: "jpg") ?? URL(filePath: "/Lake.jpg")

    /// Where to open at launch, or nil when there's nothing left to set up. Turning on Full Disk Access restarts
    /// Perch, so an unfinished run picks up at `saved`. `offered` is whether they've been past the optional access, which
    /// Perch 1.10 lost along with their place.
    static func atLaunch(saved: Self?, step: SetupStep, dismissed: Bool, offered: Bool) -> Self? {
        if let saved { return step == .ready || saved == .welcome ? saved : .access }
        if step == .ready { return offered ? nil : .extras }
        guard step.opensOnLaunch(dismissed: dismissed) else { return nil }
        return dismissed ? .access : .welcome
    }

    /// The place to keep when the window closes on this page. Quitting closes it too, and macOS asks people to quit
    /// after some grants, so that always keeps it. Closing it by hand is done with it, once Perch has what it needs.
    func kept(quitting: Bool, step: SetupStep) -> Self? { quitting || step != .ready ? self : nil }
}

extension UserDefaults {
    /// The page an unfinished onboarding is on.
    var onboarding: OnboardingPage? {
        get { (object(forKey: "onboarding") as? Int).flatMap(OnboardingPage.init) }
        set {
            set(newValue?.rawValue, forKey: "onboarding")
            if let newValue, newValue.rawValue > OnboardingPage.extras.rawValue { offeredExtras = true }
        }
    }

    /// Whether they've been asked for Contacts and Accessibility.
    var offeredExtras: Bool {
        get { bool(forKey: "offeredExtras") }
        set { set(newValue, forKey: "offeredExtras") }
    }
}

struct OnboardingView: View {
    static let size = CGSize(width: 520, height: 520)
    static let sceneHeight: CGFloat = 326

    let permissions: Permissions
    let store: Store
    /// The direction of the menu bar avatars from the middle of the scene, clockwise from straight up.
    let aim: () -> Angle
    let crowdedOut: () -> Bool
    let done: () -> Void
    @State var page: OnboardingPage

    var body: some View {
        OnboardingPageView(page: page, state: permissions.state, waiting: permissions.waiting, store: store, aim: aim, crowdedOut: crowdedOut,
                           request: { access in
                               Task {
                                   await permissions.request(access)
                                   if access == .contacts { store.contacts.refresh() }
                               }
                           }, go: go)
            .disabled(permissions.requesting)
            .task { await permissions.watch() }
    }

    private func go(_ next: OnboardingPage?) {
        guard let next else { return done() }
        store.hidePanel()
        UserDefaults.standard.onboarding = next
        withAnimation(.smooth(duration: 0.3)) { page = next }
    }
}

struct OnboardingPageView: View {
    let page: OnboardingPage
    let state: SetupState
    let waiting: Access?
    let store: Store
    let aim: () -> Angle
    /// Whether Perch's faces are hidden for want of room in the menu bar.
    let crowdedOut: () -> Bool
    let request: (Access) -> Void
    /// Moves to a page, or finishes.
    let go: (OnboardingPage?) -> Void
    /// Whether they've opened Perch on this page.
    @State private var tried = false
    @State private var hidden = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let keys = KeyboardShortcuts.Name.openChats.shortcut?.description

    /// The pages that apply: no shortcut to practise if it's turned off, and nowhere to drop without faces.
    private var pages: [OnboardingPage] {
        OnboardingPage.allCases.filter { ($0 != .shortcut || keys != nil) && ($0 != .drop || !store.barChats.isEmpty) }
    }
    private var next: OnboardingPage? { pages.first { $0.rawValue > page.rawValue } }
    private var previous: OnboardingPage? { pages.last { $0.rawValue < page.rawValue } }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // The sky holds still while the scenes on it change: the old one softens away, then the next slides up
                // from under its bottom edge.
                ZStack {
                    if hasSky {
                        Sky().transition(.opacity.animation(.smooth(duration: 0.4)))
                        scene.modifier(Rise(from: OnboardingView.sceneHeight, after: 0)).id(page)
                            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .identity, removal: leaves))
                    }
                }
                .frame(width: OnboardingView.size.width, height: OnboardingView.sceneHeight).clipped()
                .accessibilityHidden(true)
                ZStack {
                    if hasSky {
                        Words(title: title, detail: detail).id(page).transition(reduceMotion ? .opacity : .asymmetric(insertion: .identity, removal: leaves))
                    }
                }
                .frame(width: OnboardingView.size.width, height: 130, alignment: .top)
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.8), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                .padding(.top, OnboardingView.sceneHeight)
                Group {
                    if page == .access {
                        asks("Connect \(perchName) to Messages", "\(perchName) needs both to read and send your messages.", [.fullDisk, .messages])
                    } else if page == .extras {
                        asks("Turn on faces and reactions", "Without these, you’ll see phone numbers and can’t react.", [.contacts, .accessibility])
                    }
                }
                .transition(.asymmetric(insertion: .opacity.animation(.smooth(duration: 0.3).delay(0.2)), removal: .opacity.animation(.smooth(duration: 0.2))))
            }
            Spacer(minLength: 0)
            footer
        }
        .frame(width: OnboardingView.size.width, height: OnboardingView.size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .contentShape(.rect)
        .onTapGesture { store.hidePanel() }  // a click in Perch's own window doesn't close the panel by itself
        .task(id: page) {
            // Watched while they're asked to use the faces, so the page changes the moment they show.
            hidden = crowdedOut()
            while page == .click || page == .drop, (try? await Task.sleep(for: .milliseconds(400))) != nil {
                let now = crowdedOut()
                if now != hidden { withAnimation(.smooth(duration: 0.25)) { hidden = now } }
            }
        }
        .onChange(of: page) {
            tried = false
            store.unstage(OnboardingPage.photo)
        }
        .onChange(of: store.panelShown) { _, shown in
            guard [.click, .drop, .shortcut].contains(page) else { return }
            if !shown {
                if tried { go(next) }
            } else if page != .drop || store.panelChat.flatMap({ store.drafts[$0.id] })?.isEmpty == false {
                withAnimation(.smooth(duration: 0.25)) { tried = true }
            }
        }
    }

    // MARK: Scenes

    private var hasSky: Bool { page != .access && page != .extras }
    /// How long the old scene has to go before the next one comes.
    static let pause = 0.28
    private var leaves: AnyTransition { AnyTransition(SoftenAway()).animation(.smooth(duration: 0.3)) }

    private struct SoftenAway: Transition {
        func body(content: Content, phase: TransitionPhase) -> some View {
            content.scaleEffect(phase.isIdentity ? 1 : 0.94).blur(radius: phase.isIdentity ? 0 : 10).opacity(phase.isIdentity ? 1 : 0)
        }
    }

    private var scene: some View {
        ZStack {
            switch page {
            case .click: ArrowScene(aim: aim, done: tried)
            case .drop: DropScene(aim: aim, done: tried, followDrag: store.followDrag, showDemo: store.showDragDemo)
            case .shortcut: KeyboardScene(keys: keys ?? "")
            case .ready: WireScene()
            default: MenuBarScene()
            }
        }
        .frame(width: OnboardingView.size.width, height: OnboardingView.sceneHeight)
    }

    /// The title and its line, which follow the scene up one after the other.
    private struct Words: View {
        let title: Text, detail: String

        var body: some View {
            VStack(spacing: 7) {
                title.font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    .modifier(Rise(from: 100, after: 0.08))
                Text(detail).font(.system(size: 13)).modifier(Rise(from: 100, after: 0.13))
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 40).padding(.top, 34)
        }
    }

    /// Slides up into place once the old page has gone.
    private struct Rise: ViewModifier {
        let from: CGFloat, after: Double
        @State private var shown = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        func body(content: Content) -> some View {
            content.offset(y: shown || reduceMotion ? 0 : from)
                .animation(.smooth(duration: 0.6).delay(OnboardingPageView.pause + after), value: shown)
                .onAppear { shown = true }
        }
    }

    private var title: Text {
        switch page {
        case .click where tried: Text(store.panelChat == nil ? "These are your chats" : "That’s your conversation")
        case .click where hidden, .drop where hidden && !tried: Text("\(perchName) is hidden in your menu bar")
        case .click: Text(store.barChats.isEmpty ? "Click the \(perchName) icon in the menu bar" : "Click a face in the menu bar")
        case .drop: Text(tried ? "Ready to send" : "Drag this photo onto a face")
        case .shortcut where tried: Text("Type a name to find a chat")
        case .shortcut: Text("Press \(Text(keys ?? "").foregroundStyle(Color.accentColor)) to open your chats")
        case .ready: Text("\(perchName) is ready")
        default: Text("Welcome to \(perchName)")
        }
    }

    private var detail: String {
        switch page {
        case .click where hidden && !tried, .drop where hidden && !tried:
            if #available(macOS 27, *) {
                "Click » up there to find the faces. Then hold ⌘ and drag them to the right of it, so they stay in view."
            } else {
                "There’s no room for it. Quit an app that has an icon up there."
            }
        case .click: tried ? "Click anywhere else to close it." : store.barChats.isEmpty ? "It opens your chats." : "It opens your messages with that person."
        case .drop: tried ? "Nothing goes out until you send it. Click anywhere else to close." : "Pull it up to your menu bar. Any file works."
        case .shortcut: tried ? "Press \(keys ?? "") again to close the list." : "It works from any app."
        case .ready: "Right-click a face to pin it, hide it or change settings."
        default: "iMessage in your menu bar. Click a face to read and reply."
        }
    }

    // MARK: Access

    private func asks(_ title: String, _ detail: String, _ list: [Access]) -> some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64).accessibilityHidden(true)
            Text(title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader).padding(.top, 14)
            Text(detail).font(.system(size: 13)).padding(.top, 7)
            VStack(spacing: 12) { ForEach(list) { card($0) } }.padding(.top, 30)
        }
        .padding(.horizontal, 44).padding(.top, 52)
    }

    private func card(_ access: Access) -> some View {
        let granted = state.granted.contains(access), here = waiting == access && !granted
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return HStack(spacing: 14) {
            Image(systemName: access.symbol).font(.system(size: 20, weight: .medium)).foregroundStyle(Color.accentColor)
                .frame(width: 30).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(access.title).font(.system(size: 14, weight: .semibold))
                Text(here ? "Finish in System Settings" : access.purpose).font(.system(size: 12))
            }
            Spacer(minLength: 8)
            if granted {
                Label("Done", systemImage: "checkmark").font(.system(size: 13, weight: .medium))
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            } else if here {
                Button("Open Again") { request(access) }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            } else {
                Button("Allow") { request(access) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                    .accessibilityLabel("Allow \(access.title)")
            }
        }
        .padding(.horizontal, 18).frame(height: 72)
        .background(here ? AnyShapeStyle(.clear) : AnyShapeStyle(.quinary), in: shape)
        .overlay { if here { shape.strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [5, 4])) } }
        .animation(.smooth(duration: 0.2), value: granted)
        .animation(.smooth(duration: 0.2), value: here)
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let previous {
                Button { go(previous) } label: { Image(systemName: "chevron.left") }
                    .buttonBorderShape(.circle).accessibilityLabel("Back")
            }
            Spacer()
            let action = action
            if action.main {
                Button(action.title) { go(next) }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(page == .access && state.step != .ready)
            } else {
                Button(action.title) { go(next) }
            }
        }
        .buttonBorderShape(.capsule).controlSize(.large)
        .padding(16)
    }

    private var action: (title: String, main: Bool) {
        switch page {
        case .welcome, .access: ("Continue", true)
        case .extras: state.granted.isSuperset(of: [.contacts, .accessibility]) ? ("Continue", true) : ("Skip", false)
        case .click, .drop, .shortcut: tried ? ("Continue", true) : ("Skip", false)
        case .ready: ("Done", true)
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

// MARK: - Scenes

/// Behind every scene, and the previews in settings: day in light mode, just after sunset in dark. Superwhisper's two skies, measured top to bottom.
struct Sky: View {
    @Environment(\.colorScheme) private var scheme
    private static let day = [0x4177D5, 0x4884DC, 0x5A95E4, 0x6FA4E9, 0x87B0EE, 0x9DBBF1, 0xB5C7F6, 0xCED3F9, 0xE1E2FB].map(color)
    private static let sunset = [0x000000, 0x040922, 0x091345, 0x1A2267, 0x353788, 0x564E9E, 0x7762AF, 0x967BBA, 0xBB99C7].map(color)

    private nonisolated static func color(_ hex: Int) -> Color {
        Color(.displayP3, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    var body: some View {
        LinearGradient(colors: scheme == .dark ? Self.sunset : Self.day,
                       startPoint: UnitPoint(x: 0.48, y: 0), endPoint: UnitPoint(x: 0.52, y: 1))
    }
}

/// A made-up person for the scenes and previews. build.sh copies the pictures into the app.
struct Face: View {
    static let names = ["Priya", "Theo", "Marcus", "Hana", "Biscuit"]
    let index: Int
    let size: CGFloat

    var body: some View {
        Avatar(image: NSImage(named: "Face\(index + 1)"), name: Self.names[index], size: size, cornerRadius: size * 0.4)
    }
}

/// Someone clicks a face in the menu bar, the conversation drops down and a reply goes out.
private struct MenuBarScene: View {
    /// How far the story has got.
    private enum Beat: Int { case rest, hover, press, open, typing, sent }
    @State private var beat = Beat.rest
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let face: CGFloat = 30, picked = 1

    private func at(_ other: Beat) -> Bool { beat.rawValue >= other.rawValue }

    /// The left edge of each face, from the left of the stack: overlapped, then side by side under the pointer.
    private func x(_ i: Int) -> CGFloat { CGFloat(i) * (at(.hover) ? Self.face + 7 : Self.face - 11) }

    var body: some View {
        let stack = x(4) + Self.face, left = (OnboardingView.size.width - 118 - stack)
        ZStack(alignment: .topLeading) {
            HStack(spacing: 13) {
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.75percent")
            }
            .font(.system(size: 15)).foregroundStyle(.white)
            .padding(.trailing, 26)
            .frame(width: OnboardingView.size.width, height: 46)
            .background {
                // Past the edges, so they don't show as the scene softens away.
                Color.black.opacity(scheme == .dark ? 0.28 : 0.12).padding(.horizontal, -40).padding(.top, -40)
            }

            ForEach(0..<5) { i in
                Face(index: i, size: Self.face)
                    .overlay {
                        if i == Self.picked && !at(.open) {
                            RoundedRectangle(cornerRadius: Self.face * 0.4, style: .continuous).strokeBorder(.blue, lineWidth: 2.5)
                        }
                    }
                    .offset(x: left + x(i), y: 8).zIndex(Double(-i))
            }

            chat
                .scaleEffect(at(.open) ? 1 : 0.92, anchor: .top)
                .opacity(at(.open) ? 1 : 0)
                .offset(x: left + x(Self.picked) + Self.face / 2 - 125, y: 58)

            Image(nsImage: NSCursor.arrow.image).resizable().scaledToFit().frame(height: 28)
                .scaleEffect(beat == .press ? 0.85 : 1, anchor: .topLeading)
                .offset(x: at(.hover) ? left + x(Self.picked) + 17 : 210, y: at(.hover) ? 25 : 215)
                .opacity(at(.typing) ? 0 : 1)
        }
        .frame(width: OnboardingView.size.width, height: OnboardingView.sceneHeight, alignment: .topLeading)
        .task {
            guard !reduceMotion else { return beat = .sent }
            while true {
                for (next, wait) in [(Beat.hover, 0.9), (.press, 0.8), (.open, 0.12), (.typing, 1.1), (.sent, 0.9), (.rest, 3.6)] {
                    guard (try? await Task.sleep(for: .seconds(wait))) != nil else { return }
                    withAnimation(next == .press ? .smooth(duration: 0.12) : .smooth(duration: next == .hover ? 0.55 : 0.32)) { beat = next }
                }
            }
        }
    }

    private var chat: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Face(index: Self.picked, size: 24)
                Text(Face.names[Self.picked]).font(.system(size: 13, weight: .semibold))
            }
            .padding(.bottom, 4)
            bubble("Coffee at 10?", mine: false)
            bubble("Already in line. Oat latte?", mine: true).opacity(at(.typing) ? 1 : 0).offset(y: at(.typing) ? 0 : 8)
            Text("Delivered").font(.system(size: 10, weight: .medium)).opacity(0.8)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .opacity(at(.sent) ? 1 : 0)
            Spacer(minLength: 0)
            Text("Message").font(.system(size: 12)).opacity(0.7)
                .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .background(.primary.opacity(scheme == .dark ? 0.12 : 0.07), in: .capsule)
        }
        .padding(14)
        .frame(width: 250, height: 236)
        .background(scheme == .dark ? Color(hex: 0x1B1E2B).opacity(0.94) : .white.opacity(0.94), in: .rect(cornerRadius: 22))
        .overlay { RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(.primary.opacity(scheme == .dark ? 0.16 : 0.08)) }
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.18), radius: 18, y: 10)
    }

    private func bubble(_ text: String, mine: Bool) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(mine ? .white : .primary)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(mine ? Color(hex: 0x0A7AFF) : .primary.opacity(scheme == .dark ? 0.18 : 0.09), in: .rect(cornerRadius: 15))
            .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
    }
}

/// An arrow at the real avatars, wherever this window is.
private struct ArrowScene: View {
    let aim: () -> Angle
    let done: Bool
    @State private var angle = Angle.zero

    var body: some View {
        ZStack {
            if done {
                mark("M 0 34 L 26 60 L 78 4", size: CGSize(width: 78, height: 64)).transition(.scale(scale: 0.9).combined(with: .opacity))
            } else {
                mark("M 36 104 L 36 4 M 4 38 L 36 4 L 68 38", size: CGSize(width: 72, height: 108))
                    .modifier(Nudge(height: 16))
                    .rotationEffect(angle)
                    .transition(.opacity)
            }
        }
        .onAppear { angle = aim() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { _ in angle = aim() }
    }

    /// Lines from a small "M x y L x y" path.
    private func mark(_ path: String, size: CGSize) -> some View {
        Path { p in
            let parts = path.split(separator: " ")
            for i in stride(from: 0, to: parts.count, by: 3) {
                let at = CGPoint(x: Double(parts[i + 1])!, y: Double(parts[i + 2])!)
                if parts[i] == "M" { p.move(to: at) } else { p.addLine(to: at) }
            }
        }
        .stroke(.white, style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
        .frame(width: size.width, height: size.height)
        .shadow(color: .black.opacity(0.2), radius: 10, y: 4)
    }
}

/// A photo to drag to the real avatars, and a hand that shows how until they reach for it.
struct DropScene: View {
    /// The photo's middle, from the top of the window.
    static let photoY = OnboardingView.sceneHeight / 2 + 58
    let aim: () -> Angle
    let done: Bool
    let followDrag: () -> Void
    let showDemo: (Bool) -> Void
    @State private var moving = false
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var active
    /// Shows the demo only while this window is in front and they haven't reached for the photo.
    private var demo: Bool { settled && active && !hovering && !moving && !done && !reduceMotion }
    /// The photo has slid into place.
    @State private var settled = false
    private static let picture = NSImage(contentsOf: OnboardingPage.photo)

    var body: some View {
        ZStack {
            ArrowScene(aim: aim, done: done).scaleEffect(done ? 1 : 0.62).offset(y: done ? 0 : -92).opacity(moving ? 0.4 : 1)
            if !done {
                Image(nsImage: Self.picture ?? NSImage()).resizable().scaledToFill().frame(width: 132, height: 132)
                    .clipShape(.rect(cornerRadius: 10))
                    .padding(6).background(.white, in: .rect(cornerRadius: 15))
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 10)
                    .overlay {
                        FileDrag(file: OnboardingPage.photo, picture: Self.picture, side: 72, to: .withinApplication) { now in
                            withAnimation(.smooth(duration: 0.15)) { moving = now }
                            if now { followDrag() }
                        }
                    }
                    .onHover { hovering = $0 }
                    .scaleEffect(hovering && !moving ? 1.05 : 1)
                    .animation(.smooth(duration: 0.15), value: hovering)
                    .opacity(moving ? 0.35 : 1)
                    .offset(y: 58)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .task { settled = (try? await Task.sleep(for: .seconds(0.95))) != nil }
        .onChange(of: demo, initial: true) { showDemo(demo) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMoveNotification)) { _ in showDemo(demo) }
        .onDisappear { showDemo(false) }
    }
}

/// A Mac keyboard with the shortcut's keys lit.
private struct KeyboardScene: View {
    /// The shortcut as macOS writes it, "⌃⌥P".
    let keys: String
    @State private var lit = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let rows: [[(String, CGFloat)]] = [
        [("`", 1)] + "1234567890-=".map { (String($0), 1) } + [("⌫", 2)],
        [("⇥", 1.5)] + "QWERTYUIOP[]".map { (String($0), 1) } + [("\\", 1.5)],
        [("⇪", 1.8)] + "ASDFGHJKL;'".map { (String($0), 1) } + [("↩", 2.2)],
        [("⇧", 2.3)] + "ZXCVBNM,./".map { (String($0), 1) } + [("⇧", 2.7)],
        [("fn", 1), ("⌃", 1), ("⌥", 1), ("⌘", 1.25), ("Space", 5.5), ("⌘", 1.25), ("⌥", 1), ("←", 1), ("↑", 1), ("→", 1)],
    ]
    private static let unit: CGFloat = 29.6, gap: CGFloat = 4

    /// The modifiers one by one, then the key.
    private var parts: [String] {
        let modifiers = keys.filter("⌃⌥⇧⌘".contains)
        return modifiers.map(String.init) + [String(keys.dropFirst(modifiers.count))]
    }

    var body: some View {
        let parts = parts
        VStack(spacing: Self.gap) {
            ForEach(Array(Self.rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: Self.gap) {
                    ForEach(Array(row.enumerated()), id: \.offset) { i, key in
                        // Two keys carry ⇧, ⌥ and ⌘. Light the left one.
                        let part = row.firstIndex { $0.0 == key.0 } == i ? parts.firstIndex(of: key.0) : nil
                        cap(key.0, width: key.1 * Self.unit - Self.gap, on: part.map { $0 < lit } ?? false)
                    }
                }
            }
        }
        .padding(10)
        .background(Color(hex: 0xD5D9E2), in: .rect(cornerRadius: 16))
        .shadow(color: .black.opacity(0.3), radius: 20, y: 12)
        .task {
            for i in 1...parts.count {
                if !reduceMotion { guard (try? await Task.sleep(for: .milliseconds(i == 1 ? 850 : 160))) != nil else { return } }
                withAnimation(.smooth(duration: 0.16)) { lit = i }
            }
        }
    }

    private func cap(_ label: String, width: CGFloat, on: Bool) -> some View {
        Text(label == "Space" ? "" : label).font(.system(size: 11, weight: on ? .bold : .medium))
            .foregroundStyle(on ? .white : Color(hex: 0x4A4F5C))
            .frame(width: width, height: 30)
            .background(on ? Color(hex: 0x0A66FF) : .white, in: .rect(cornerRadius: 6))
            .offset(y: on ? 1 : 0)
            .shadow(color: .black.opacity(on ? 0 : 0.18), radius: 0, y: 1)
    }
}

/// Perch drops onto a wire beside everyone else, and pushes it down as it lands.
private struct WireScene: View {
    @State private var time = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Perched(time: time).task {
            guard !reduceMotion else { return time = Perched.end }
            guard (try? await Task.sleep(for: .milliseconds(800))) != nil else { return }  // the wire has slid in
            withAnimation(.linear(duration: Perched.end)) { time = Perched.end }
        }
    }
}

/// The wire and everyone on it, `time` seconds after Perch lets go. The wire and the faces all follow one number, its sag,
/// so nobody's feet leave it.
private struct Perched: View, Animatable {
    var time: Double
    var animatableData: Double {
        get { time }
        set { time = newValue }
    }

    static let end = 2.2
    private static let fall = 0.38, top: CGFloat = 196
    private static let others: [(face: Int, at: CGFloat)] = [(0, 0.15), (1, 0.28), (3, 0.72), (4, 0.85)]

    /// Still until Perch lands, then a spring that starts at Perch's speed.
    static func sag(_ time: Double) -> CGFloat {
        let before = 12.0, after = 34.0, t = time - fall
        guard t > 0 else { return before }
        let swing = 15.0, damping = 3.2, speed = 560.0
        return after + exp(-damping * t) * ((before - after) * cos(swing * t) + (speed + damping * (before - after)) / swing * sin(swing * t))
    }

    /// How far above the wire Perch still is, speeding up as it falls.
    static func drop(_ time: Double) -> CGFloat { 320 * max(0, 1 - pow(time / fall, 2)) }

    private struct Wire: Shape {
        let sag: CGFloat

        nonisolated func path(in rect: CGRect) -> Path {
            Path { p in
                // Runs on past both edges, so its ends don't show as the scene softens away.
                let past: CGFloat = 40, rise = sag * 4 / rect.width * past
                p.move(to: CGPoint(x: -past, y: rect.minY - rise))
                p.addLine(to: CGPoint(x: 0, y: rect.minY))
                p.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.midX, y: rect.minY + sag * 2))
                p.addLine(to: CGPoint(x: rect.maxX + past, y: rect.minY - rise))
            }
        }
    }

    var body: some View {
        let width = OnboardingView.size.width, sag = Self.sag(time)
        let y = { (t: CGFloat) in Self.top + sag * 4 * t * (1 - t) }  // the wire's height at `t` across it
        ZStack(alignment: .topLeading) {
            Wire(sag: sag).stroke(Color(hex: 0x10204A), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .frame(width: width, height: 100).offset(y: Self.top)
            ForEach(Self.others, id: \.face) { bird in
                sitting(size: 46) { Face(index: bird.face, size: 46) }
                    .rotationEffect(.degrees(Double(sag * (1 - 2 * bird.at)) * 0.2), anchor: .bottom)
                    .offset(x: width * bird.at - 23, y: y(bird.at) - 55)
            }
            sitting(size: 96, margin: 9) { Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 96, height: 96) }
                .offset(x: width / 2 - 48, y: y(0.5) - 96 - Self.drop(time))
                .opacity(time > 0 ? 1 : 0)  // out of sight while the wire slides in
        }
        .frame(width: width, height: OnboardingView.sceneHeight, alignment: .topLeading)
    }

    /// `content` on two short legs. `margin` is the clear space under it, which an app icon has.
    private func sitting(size: CGFloat, margin: CGFloat = 0, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: -2 - margin) {
            content().zIndex(1)
            HStack(spacing: size * 0.16) {
                ForEach(0..<2, id: \.self) { _ in Capsule().fill(Color(hex: 0x10204A)).frame(width: 3, height: 12) }
            }
        }
    }
}
