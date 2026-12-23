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

/// The thread glides up for typing dots and the message they turn into, and stops at its end, not with the message half
/// behind the box.
@MainActor @Test func threadEndsAtItsNewestMessage() async throws {
    _ = NSApplication.shared
    let chat = Chat(id: 1, guid: "any;-;+15551234567", identifier: "+15551234567", groupName: nil, handles: ["+15551234567"])
    var typing: (Bool) -> Void = { _ in }
    let store = Store(chats: [chat], activity: Activity(settling: .zero, lingering: .zero, canWatch: { true }, watch: { _, report in typing = { report($0, nil) } }))
    store.activity.follow(chat)
    func messages(_ count: Int) -> [Message] {
        (1...count).map { Message(id: Int64($0), guid: "\($0)", date: Date(timeIntervalSinceNow: Double($0) - 60), fromMe: false, sender: chat.handles[0], text: "message \($0)") }
    }
    store.threads[chat.id] = messages(14)
    let host = NSHostingView(rootView: Thread(store: store, chat: chat))
    // All but clear: a window that isn't on screen doesn't animate.
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: PanelRoot.size), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.alphaValue = 0.01
    window.ignoresMouseEvents = true
    window.orderBack(nil)
    defer { window.close() }
    try await Task.sleep(for: .seconds(0.5))

    func scrollView(in view: NSView) -> NSScrollView? {
        if let found = view as? NSScrollView, found.frame.height > 300 { return found }
        return view.subviews.lazy.compactMap(scrollView).first
    }
    let scroll = try #require(scrollView(in: host)), content = try #require(scroll.documentView)
    func hidden() -> CGFloat { content.frame.height + scroll.contentInsets.bottom - scroll.contentView.bounds.maxY }
    for count in 15...18 {
        typing(true)
        try await Task.sleep(for: .seconds(0.8))
        typing(false)
        store.threads[chat.id] = messages(count)
        try await Task.sleep(for: .seconds(1))
        #expect(abs(hidden()) < 1, "\(count) messages")
    }
    typing(true)
    try await Task.sleep(for: .seconds(0.8))
    typing(false)  // and nothing came of it
    try await Task.sleep(for: .seconds(1))
    #expect(abs(hidden()) < 1, "dots left")
    #expect(content.frame.height > PanelRoot.size.height)  // long enough to scroll
}
