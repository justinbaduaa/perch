import AppKit
import SwiftUI
import Testing
@testable import Perch

private struct Thread: View {
    let store: Store
    let chat: Chat
    @FocusState private var focus: PanelField?

    var body: some View {
        ConversationView(store: store, chat: chat, focus: $focus)
            .frame(width: PanelRoot.size.width, height: PanelRoot.size.height).coordinateSpace(.named("panel"))
    }
}

/// The chat in a window that's all but clear: one that isn't on screen doesn't animate.
@MainActor private struct Stage {
    let window: NSWindow
    let scroll: NSScrollView, content: NSView

    init(_ store: Store, _ chat: Chat) async throws {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: Thread(store: store, chat: chat))
        window = NSWindow(contentRect: NSRect(origin: .zero, size: PanelRoot.size), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        try await Task.sleep(for: .seconds(0.5))
        func scrollView(in view: NSView) -> NSScrollView? {
            if let found = view as? NSScrollView, found.frame.height > 300 { return found }
            return view.subviews.lazy.compactMap(scrollView).first
        }
        scroll = try #require(scrollView(in: host))
        content = try #require(scroll.documentView)
    }

    /// Where the chat is scrolled to, and how much of it is below what shows.
    var top: CGFloat { scroll.contentView.bounds.minY }
    var hidden: CGFloat { content.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY }
}

private let chat = Chat(id: 1, guid: "any;-;+15551234567", identifier: "+15551234567", groupName: nil, handles: ["+15551234567"])

private func messages(_ count: Int) -> [Message] {
    (1...count).map { Message(id: Int64($0), guid: "\($0)", date: Date(timeIntervalSinceNow: Double($0) - 60), fromMe: false, sender: chat.handles[0], text: "message \($0)") }
}

/// The thread glides up for typing dots and the message they turn into, and stops at its end, not with the message half
/// behind the box.
@MainActor @Test func threadEndsAtItsNewestMessage() async throws {
    var typing: (Bool) -> Void = { _ in }
    let store = Store(chats: [chat], activity: Activity(settling: .zero, lingering: .zero, canWatch: { true }, watch: { _, report in typing = { report($0, nil) } }))
    store.activity.follow(chat)
    store.threads[chat.id] = messages(14)
    let stage = try await Stage(store, chat)
    defer { stage.window.close() }

    for count in 15...18 {
        typing(true)
        try await Task.sleep(for: .seconds(0.8))
        typing(false)
        store.threads[chat.id] = messages(count)
        try await Task.sleep(for: .seconds(1))
        #expect(abs(stage.hidden) < 1, "\(count) messages")
    }
    typing(true)
    try await Task.sleep(for: .seconds(0.8))
    typing(false)  // and nothing came of it
    try await Task.sleep(for: .seconds(1))
    #expect(abs(stage.hidden) < 1, "dots left")
    #expect(stage.content.frame.height > PanelRoot.size.height)  // long enough to scroll
}

/// Replying in a thread leaves the chat behind it where it was, as in Messages. Closing the thread then shows the reply
/// to someone who was at the newest message, and leaves someone reading further up there.
@MainActor @Test(arguments: [false, true]) func replyInThreadLeavesTheChatStill(readingUp: Bool) async throws {
    setenv("PERCH_DB", "/dev/null", 1)  // `panelChat` reads its thread, which would replace this one
    let store = Store(chats: [chat], activity: Activity(settling: .zero, lingering: .zero, canWatch: { false }, watch: { _, _ in }))
    store.panelChat = chat
    store.threads[chat.id] = messages(40)
    let stage = try await Stage(store, chat)
    defer { stage.window.close() }
    if readingUp {
        let wheel = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 1, wheel2: 0, wheel3: 0).flatMap(NSEvent.init(cgEvent:)))
        let up = NSPoint(x: 0, y: stage.top - 300)
        for _ in 0..<10 where stage.hidden < 200 {  // again if a busy Mac took too long to count it as their scroll
            NSApp.sendEvent(wheel)
            stage.scroll.contentView.scroll(to: up)
            stage.scroll.reflectScrolledClipView(stage.scroll.contentView)
            try await Task.sleep(for: .seconds(0.6))
        }
        #expect(stage.hidden > 200)
    }
    let before = stage.top
    var places: Set<CGFloat> = []
    func watch(_ seconds: Double) async throws {
        for _ in 0..<Int(seconds * 60) {
            try await Task.sleep(for: .milliseconds(16))
            places.insert(stage.top.rounded())
        }
    }

    store.openThread[chat.id] = "34"
    try await watch(0.3)
    func reply(_ guid: String, _ receipt: Receipt?) -> Message {
        Message(id: -1, guid: guid, date: .now, fromMe: true, sender: nil, text: "here's it", replyTo: "34", receipt: receipt)
    }
    store.threads[chat.id] = messages(40) + [reply("", nil)]  // sending
    try await watch(1)
    store.threads[chat.id] = messages(40) + [reply("41", nil)]  // saved
    try await watch(0.5)
    store.threads[chat.id] = messages(40) + [reply("41", .delivered)]
    try await watch(1)
    #expect(places == [before.rounded()])

    store.openThread[chat.id] = nil
    try await watch(1)
    if readingUp { #expect(stage.top.rounded() == before.rounded()) } else { #expect(abs(stage.hidden) < 1) }
}
