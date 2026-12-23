import AppKit
import Testing
@testable import Perch

private let theo = Chat(id: 1, guid: "any;-;Theo", identifier: "Theo", groupName: nil, handles: ["Theo"])
private let team = Chat(id: 2, guid: "any;+;team", identifier: "team", groupName: "Team", handles: ["Theo", "Ana"])

@Test func typingStartsOnceAndAlwaysStops() async {
    var calls: [String] = []
    let activity = Activity(settling: .zero, canWatch: { true }, watch: { chat, _ in calls.append("watch \(chat ?? "nothing")") },
                            type: { on, chat in calls.append("\(on ? "start" : "stop") \(chat)") }, notify: { _ in })
    activity.follow(theo)
    activity.typed("h", in: theo)
    activity.typed("hi", in: theo)
    await activity.settle()
    activity.typed("", in: theo)  // sent, or cleared
    activity.typed("again", in: theo)
    await activity.settle()
    activity.follow(nil)  // the panel closed mid-word
    await activity.settle()
    #expect(calls == ["watch any;-;Theo", "start any;-;Theo", "stop any;-;Theo", "start any;-;Theo", "stop any;-;Theo", "watch nothing"])
}

@Test func flickingThroughChatsAsksMessagesForTheLastOnly() async {
    var calls: [String] = []
    let activity = Activity(settling: .milliseconds(20), canWatch: { true }, watch: { chat, _ in calls.append("watch \(chat ?? "nothing")") },
                            type: { on, chat in calls.append("\(on ? "start" : "stop") \(chat)") }, notify: { _ in })
    let ana = Chat(id: 3, guid: "any;-;Ana", identifier: "Ana", groupName: nil, handles: ["Ana"])
    for _ in 0..<5 {
        activity.follow(theo)
        activity.typed("h", in: theo)
        activity.follow(ana)
    }
    await activity.settle()
    #expect(calls == ["watch any;-;Ana"])
}

@Test func activityLeavesMessagesAloneWithoutAWindowOrInGroups() async {
    var calls = 0, window = false
    let activity = Activity(settling: .zero, canWatch: { window }, watch: { _, _ in calls += 1 }, type: { _, _ in calls += 1 }, notify: { _ in calls += 1 })
    activity.follow(theo)
    activity.typed("hi", in: theo)
    window = true
    activity.follow(team)
    activity.typed("hi", in: team)
    await activity.settle()
    #expect(calls == 0)
    window = false
    activity.follow(theo)
    window = true
    activity.follow(theo)  // the window opened after the panel did
    await activity.settle()
    #expect(calls == 1)
}

@Test func theirActivityEndsWithTheirChat() async {
    var report: (@MainActor (Bool, Activity.Silenced?) -> Void)?
    var notified: [String] = []
    let activity = Activity(settling: .zero, canWatch: { true }, watch: { _, changed in report = report ?? changed }, type: { _, _ in }, notify: { notified.append($0) })
    activity.follow(theo)
    await activity.settle()
    report?(true, .canNotify)
    #expect(activity.typing && activity.silenced == .canNotify)
    #expect(await activity.notifyAnyway(theo, about: nil))
    #expect(notified == ["any;-;Theo"] && activity.silenced == .silenced)
    activity.follow(nil)
    #expect(!activity.typing && activity.silenced == nil)
    report?(true, nil)  // a late word about a chat that's closed
    #expect(!activity.typing)
}

@Test func dotsWaitForTheirMessage() async throws {
    var report: (@MainActor (Bool, Activity.Silenced?) -> Void)?
    let activity = Activity(settling: .zero, lingering: .milliseconds(100), canWatch: { true }, watch: { _, changed in report = changed }, type: { _, _ in }, notify: { _ in })
    activity.follow(theo)
    await activity.settle()
    report?(true, nil)
    report?(false, nil)  // Messages has the message, chat.db doesn't yet
    #expect(activity.typing)
    activity.answered()
    #expect(!activity.typing)
    report?(true, nil)
    report?(false, nil)  // they thought better of it
    try await Task.sleep(for: .milliseconds(400))
    #expect(!activity.typing)
}

@Test func notifyAnywayNeedsNoMessagesWindow() async {
    let activity = Activity(settling: .zero, canWatch: { false }, watch: { _, _ in }, type: { _, _ in }, notify: { _ in })
    var last = Message(id: 1, guid: "A", date: .now, fromMe: true, sender: nil, text: "hi")
    last.receipt = .delivered
    #expect(activity.silenced(after: last) == nil)
    last.receipt = .quiet
    #expect(activity.silenced(after: last) == .canNotify)
    #expect(activity.silenced(after: last, now: .now + 2 * 60 * 60) == nil)  // they may be back by now
    #expect(await activity.notifyAnyway(theo, about: last))
    #expect(activity.silenced(after: last) == nil)  // not offered twice while chat.db catches up
}

@Test func recipientsComeFromContactsOrWhatWasTyped() async {
    func person(_ name: String, _ handle: String) -> (String, ContactBook.Entry) {
        (ContactBook.key(handle), ContactBook.Entry(name: name, shortName: name, photo: nil, handle: handle))
    }
    let people = Dictionary(uniqueKeysWithValues: [person("Ana Diaz", "(555) 010-0001"), person("Ana Diaz", "ana@example.com"),
                                                   person("Diana Cole", "+1 555 010 0002")])
    let contacts = ContactBook(canRead: { true }, fetch: { (people, nil) })
    await contacts.refresh()?.value
    #expect(contacts.recipients(matching: "ana").map(\.handle) == ["5550100001", "ana@example.com", "+15550100002"])
    #expect(contacts.recipients(matching: "0002").map(\.name) == ["Diana Cole"])
    #expect(Recipient(typed: "+44 20 7946 0000")?.handle == "+442079460000")
    #expect(Recipient(typed: "sam@example.com") != nil)
    #expect(Recipient(typed: "sam") == nil && Recipient(typed: "sam@") == nil && Recipient(typed: "room 5550100") == nil)
}

@Test func newMessageGoesToTheChatThesePeopleAlreadyHave() {
    let ana = Recipient(name: "Ana", handle: "+1 (555) 010-0001"), sam = Recipient(name: "Sam", handle: "sam@example.com")
    func chat(_ id: Int64, _ guid: String, name: String? = nil, _ handles: [String]) -> Chat {
        Chat(id: id, guid: guid, identifier: guid, groupName: name, handles: handles)
    }
    let store = Store(chats: [chat(1, "any;+;a", name: "Trip", ["+15550100001", "sam@example.com"]), chat(2, "any;+;b", ["SAM@example.com", "+15550100001"]),
                              chat(3, "any;-;c", ["5550100001"])], menuBar: MenuBarSettings())
    #expect(store.chat(with: [ana])?.id == 3)
    #expect(store.chat(with: [ana, sam])?.id == 2)  // a named group is its own thing
    #expect(store.chat(with: [sam]) == nil)
}
