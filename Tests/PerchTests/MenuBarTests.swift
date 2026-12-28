import Foundation
import Testing
@testable import Perch

private let chats = (1...12).map { i in
    Chat(id: Int64(i), guid: "chat-\(i)", identifier: "\(i)", groupName: nil, handles: [])
}

/// Pins from before these settings existed keep their place, and every choice survives a relaunch.
@Test func menuBarRestoresPinsAndHonorsTheLimit() throws {
    let suite = "perch-test-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(["chat-7", "chat-3"], forKey: "pins")
    defaults.set(100, forKey: "menuBarLimit")
    var bar = MenuBarSettings.load(from: defaults)
    #expect(!bar.markReadInMessages)
    bar.markReadInMessages = true
    #expect(bar.visible(in: chats, recording: nil).map(\.id) == [7, 3, 1, 2, 4])
    bar.limit = 1
    #expect(bar.visible(in: chats, recording: 3).map(\.id) == [3])
    bar.limit = 9
    #expect(bar.visible(in: chats, recording: 3).map(\.id) == [3, 7, 1, 2, 4, 5, 6, 8, 9])
    bar[chats[0]] = .hidden
    bar.showsRecent = false
    bar.save(to: defaults)
    #expect(MenuBarSettings.load(from: defaults) == bar)
}

@Test func withoutRecentChatsOnlyPinsShow() {
    var bar = MenuBarSettings().showingOnly(chats[4])
    #expect(bar.isOnly(chats[4]))
    #expect(bar.visible(in: chats.reversed(), recording: 1).map(\.id) == [5])
    bar[chats[0]] = .pinned
    #expect(bar.visible(in: chats, recording: 1).map(\.id) == [5, 1])
    bar[chats[4]] = .recent
    bar[chats[0]] = .hidden
    #expect(bar.visible(in: chats, recording: nil).isEmpty)
}

@Test func hidingBeatsRecentAndRecordingUntilItChanges() {
    var bar = MenuBarSettings()
    bar[chats[0]] = .pinned
    bar[chats[0]] = .hidden
    #expect(bar.visible(in: chats, recording: 1).map(\.id) == [2, 3, 4, 5, 6])
    bar[chats[0]] = .recent  // shown again, with the pin it had
    #expect(bar[chats[0]] == .pinned && bar.hidden.isEmpty)
    #expect(bar.visible(in: chats, recording: nil).first == chats[0])
    bar[chats[0]] = .recent
    #expect(bar[chats[0]] == .recent && bar.pins.isEmpty)
}

/// Pinning a chat makes room for it, up to nine.
@Test func pinningRaisesTheLimitToFit() {
    let store = Store(chats: chats, menuBar: MenuBarSettings())
    for chat in chats.prefix(7) { store.menuBar[chat] = .pinned }
    #expect(store.barChats.count == 7)
    for chat in chats[7..<9] { store.menuBar[chat] = .pinned }
    #expect(store.menuBar.limit == 9 && !store.canPin(chats[9]) && store.canPin(chats[0]))
}

@Test func restoringDefaultsCanBeUndoneUntilTheNextChange() {
    var bar = MenuBarSettings()
    bar[chats[6]] = .pinned
    bar[chats[0]] = .hidden
    let store = Store(chats: chats, menuBar: bar)
    store.replaceMenuBar(with: MenuBarSettings())
    #expect(store.barChats.map(\.id) == [1, 2, 3, 4, 5])
    #expect(store.menuBarUndo == bar)
    store.menuBar.limit = 3
    #expect(store.menuBarUndo == nil)
}

@Test func hiddenThreadsRemainSearchableButNeverTakeAnAvatarSlot() {
    var bar = MenuBarSettings()
    bar[chats[0]] = .hidden
    let store = Store(chats: chats, menuBar: bar)
    store.searchQuery = "1"
    store.moveSearchSelection(by: 1)
    #expect(store.searchSelection == chats[0].id)
    #expect(store.barChats.map(\.id) == [2, 3, 4, 5, 6])
}

@Test func messageBoxCountsLinesAsTheFieldWraps() {
    #expect(MessageBoxLayout.lines("", width: 100) == 1)
    #expect(MessageBoxLayout.lines("hi", width: 100) == 1)
    #expect(MessageBoxLayout.lines("hi\n", width: 100) == 2)
    #expect(MessageBoxLayout.lines("cause like it should work in theory", width: 160) == 2)
}

@Test func visibleChatReadsOncePerArrivalAndRetriesOnReopen() {
    var read = VisibleRead()
    var chat = Chat(id: 1, guid: "a", identifier: "a", groupName: nil, handles: [])
    func update(markedUnread: Bool = false) -> Bool { read.update(chat, markedUnread: markedUnread) }
    #expect(!update())
    chat.unread = 42
    #expect(update())
    #expect(!update())
    chat.unread = 43
    #expect(update())
    read = VisibleRead()
    #expect(update())
    chat.unread = nil
    #expect(!update())
    // Mark as Unread should stick until we leave and open the chat again.
    #expect(!update(markedUnread: true))
    read = VisibleRead()
    #expect(update(markedUnread: true))
}
