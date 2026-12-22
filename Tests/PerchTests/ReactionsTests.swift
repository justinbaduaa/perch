import Testing
@testable import Perch

@Test func setupNeedsOnlyReadingAndSending() {
    #expect(SetupStep(granted: []) == .read)
    #expect(SetupStep(granted: [.messages, .contacts, .microphone]) == .read)
    #expect(SetupStep(granted: [.fullDisk]) == .send)
    #expect(SetupStep(granted: [.fullDisk, .messages]) == .ready)
    #expect(SetupStep.read.opensOnLaunch(dismissed: true))
    #expect(SetupStep.send.opensOnLaunch(dismissed: false))
    #expect(!SetupStep.ready.opensOnLaunch(dismissed: false))
}

@Test func retryChecksForALateReactionBeforeToggling() async {
    let reactions = Reactions()
    var saved: String?
    var sends = 0
    var confirmed: [String?] = []
    func pick() async {
        await reactions.set("👍", for: "A", read: { .confirmed(saved) },
                            send: { _, _ in sends += 1 }, confirmed: { confirmed.append($0) }, waits: [])?.value
    }

    await pick()
    #expect(reactions.changes["A"]?.phase == .unconfirmed && sends == 2)
    #expect(confirmed.isEmpty)
    saved = "👍"
    await pick()
    #expect(sends == 2)
    #expect(confirmed == ["👍"])
    #expect(reactions.changes.isEmpty)
}

@Test func timeoutAfterSavingARemovalStillSucceeds() async {
    let reactions = Reactions()
    var saved: String? = "🔥"
    var confirmed = false
    await reactions.set(nil, for: "A", read: { .confirmed(saved) }, send: { emoji, on in
        #expect(emoji == "🔥" && !on)
        saved = nil
        throw DBError(message: "Timed out")
    }, confirmed: { confirmed = $0 == nil }, waits: [])?.value
    #expect(confirmed)
    #expect(reactions.changes.isEmpty)
}

@Test func onlyTheLatestPickSurvivesAnEarlierFailure() async {
    let reactions = Reactions()
    var saved: String?
    var sends: [String] = []
    var confirmed: [String?] = []
    func pick(_ emoji: String) -> Task<Void, Never>? {
        reactions.set(emoji, for: "A", read: { .confirmed(saved) }, send: { value, _ in
            sends.append(value)
            if value == "👍" {
                #expect(reactions.busy)
                #expect(pick("😂") == nil)
                #expect(pick("🔥") == nil)
                throw DBError(message: "Timed out")
            }
            saved = value
        }, confirmed: { confirmed.append($0) }, waits: [])
    }

    await pick("👍")?.value
    #expect(sends == ["👍", "🔥"])
    #expect(confirmed == ["🔥"])
    #expect(!reactions.busy)
}

@Test func deniedAccessibilityKeepsTheActionOnItsBubble() async {
    let reactions = Reactions()
    await reactions.set("👍", for: "A", read: { .confirmed(nil) }, send: { _, _ in
        throw HiddenMessages.Failure(errorDescription: "Allow Accessibility")
    }, confirmed: { _ in Issue.record("Unsent reaction was confirmed") }, waits: [])?.value
    #expect(reactions.changes["A"]?.phase == .needsAccess)
    #expect(!reactions.busy)
    var other = Message(id: 2, guid: "B", date: .now, fromMe: false, sender: nil, text: "Other")
    other.mine = "👍"
    reactions.reconcile([other])
    #expect(reactions.changes["A"]?.phase == .needsAccess)
}

@Test func waitsForMessagesToFinishSavingBeforeChangingTheReaction() async {
    let reactions = Reactions()
    var reads: [ReactionState] = [.sending, .confirmed("👍"), .sending, .confirmed("🔥")]
    var sends: [String] = []
    var confirmed: [String?] = []
    await reactions.set("🔥", for: "A", read: { reads.removeFirst() }, send: { emoji, on in
        #expect(on && reads.count == 2)
        sends.append(emoji)
    }, confirmed: { confirmed.append($0) }, waits: [.zero])?.value
    #expect(sends == ["🔥"])
    #expect(confirmed == ["🔥"])
}

@Test func hiddenMessagesCanBeCancelledOrRetriedAfterALateSave() async {
    let reactions = Reactions()
    var saved: String?
    var attempts = 0
    func pick(on guid: String) async {
        await reactions.set("❤️", for: guid, read: { .confirmed(saved) }, send: { _, _ in
            attempts += 1
            throw HiddenMessages.ReactionBlock.messagesHidden
        }, confirmed: { _ in }, waits: [])?.value
    }
    await pick(on: "A")
    await pick(on: "B")
    #expect(reactions.changes["A"]?.phase == .messagesHidden)
    reactions.dismiss("A")
    #expect(reactions.changes["A"] == nil)
    #expect(reactions.changes["B"]?.phase == .messagesHidden)
    saved = "❤️"
    await pick(on: "B")
    #expect(attempts == 2)
    #expect(reactions.changes.isEmpty)
}

/// Messages opening its window can take longer than one look for the message.
@Test func reactionTriesAgainWhenNothingWasPressed() async {
    let reactions = Reactions()
    var saved: String?, attempts = 0
    await reactions.set("❤️", for: "A", read: { .confirmed(saved) }, send: { emoji, _ in
        attempts += 1
        if attempts == 1 { throw HiddenMessages.ReactionBlock.targetUnavailable }
        if attempts == 2 { throw CancellationError() }  // any other failure, with nothing saved
        saved = emoji
    }, confirmed: { _ in }, waits: [])?.value
    #expect(attempts == 3 && reactions.changes.isEmpty)
}

/// Texts go through the iPhone, so a reaction can stay unsent well past the usual checks.
@Test func keepsWaitingWhileMessagesIsStillSending() async {
    let reactions = Reactions()
    var reads = 0, sends = 0
    await reactions.set("👍", for: "A", read: {
        reads += 1
        return reads == 1 ? .confirmed(nil) : reads < 12 ? .sending : .confirmed("👍")
    }, send: { _, _ in sends += 1 }, confirmed: { _ in }, waits: [.zero])?.value
    #expect(sends == 1 && reactions.changes.isEmpty)
}

/// A press that did nothing gets one more, then Perch says so.
@Test func quietPressIsTriedOnceMore() async {
    let reactions = Reactions()
    var attempts = 0
    await reactions.set("❤️", for: "A", read: { .confirmed(nil) }, send: { _, _ in attempts += 1 }, confirmed: { _ in }, waits: [])?.value
    #expect(attempts == 2 && reactions.changes["A"]?.phase == .unconfirmed)
}

@Test func missingMessageStopsWithoutConfirmingTheReaction() async {
    let reactions = Reactions()
    var attempts = 0
    await reactions.set(nil, for: "reply", read: { .confirmed("👍") }, send: { _, on in
        #expect(!on)
        attempts += 1
        throw HiddenMessages.ReactionBlock.targetUnavailable
    }, confirmed: { _ in Issue.record("Removed an unverified tapback") }, waits: [])?.value
    #expect(attempts == 3)
    #expect(reactions.changes["reply"]?.phase == .targetUnavailable)
    #expect(!reactions.busy)
}
