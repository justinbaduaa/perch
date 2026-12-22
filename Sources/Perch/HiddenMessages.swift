import ApplicationServices
import os
import IMessage
import PlatformSDK

/// Beeper controls Messages through Accessibility for tapbacks, threaded replies and chat actions.
nonisolated enum HiddenMessages {
    /// The six classic tapbacks, in chat.db's order (type 2000 is the first), and as platform-imessage names them.
    static let tapbacks: [(emoji: String, key: String)] = [
        ("❤️", "heart"), ("👍", "like"), ("👎", "dislike"), ("😂", "laugh"), ("‼️", "emphasize"), ("❓", "question"),
    ]

    /// Messages' row of recent emoji tapbacks: the emoji last picked anywhere on this Mac, newest first, leaving out
    /// stickers and the six above. Picking one sends it through Messages' own emoji picker, which moves it to the front.
    static func recentEmoji(_ order: [String]? = nil) -> [String] {
        let domain = "com.apple.EmojiPreferences" as CFString
        if order == nil { CFPreferencesAppSynchronize(domain) }
        let order = order ?? CFPreferencesCopyAppValue("com.apple.stickers.recency.order" as CFString, domain) as? [String] ?? []
        var seen = Set(tapbacks.map(\.emoji))
        return order.compactMap { $0.hasPrefix("emoji:") ? plain(String($0.dropFirst(6))) : nil }.filter { seen.insert($0).inserted }
    }

    /// `emoji` in the default skin tone, which is the one platform-imessage always picks.
    static func plain(_ emoji: String) -> String {
        String(String.UnicodeScalarView(emoji.unicodeScalars.filter { !(0x1F3FB...0x1F3FF).contains($0.value) }))
    }

    struct Failure: LocalizedError { let errorDescription: String? }

    /// Built once, on first use: platform-imessage allows one per process. `bootstrap` registers Beeper's defaults; without
    /// them Messages' window popped up on every reaction. Window coordination (parking that window on a hidden Space) is
    /// turned off for this process only: in a stress run against a self-chat it timed out the first action after launch
    /// and broke misfire prevention, while without it 36 of 36 sends, tapbacks and replies landed and no Messages window
    /// showed. Dock suppression goes too: a park that timed out left Messages with no Dock icon and its window on the
    /// hidden Space, so it couldn't be opened. Its secondary-instance mode, a second hidden Messages, failed and cost 360 MB.
    nonisolated(unsafe) private static let api = Result { () throws -> PlatformAPI in
        IMessageHost.bootstrap()
        UserDefaults(suiteName: "com.automattic.beeper.desktop.swift-server")?.register(defaults: ["BEEPWindowCoordination": false, "BEEPDockSuppression": false])  // registration domain: Beeper Desktop's saved settings are untouched
        return try PlatformAPI(accountID: "perch")
    }

    enum ReactionBlock: Error { case messagesHidden, targetUnavailable }

    static func react(_ emoji: String, on: Bool, message: String, chat: String) async throws {
        guard let api = try ready(to: "react") else { return }
        let key = tapbacks.first { $0.emoji == emoji }?.key ?? emoji  // a custom emoji tapback goes by the emoji itself
        do {
            if on {
                try await api.addReaction(threadID: chat, messageID: message, reactionKey: key)
            } else {
                try await api.removeReaction(threadID: chat, messageID: message, reactionKey: key)
            }
        } catch {
            let reason = String(describing: error)
            if reason == "Could not find text to match the reply's message cell"
                || reason.hasSuffix("message cells showing the target message instead of one")
                || reason == "message cell nil" || reason == "message cell not in viewport"
                || reason == "message cell is still the one from before opening the message" {
                throw ReactionBlock.targetUnavailable
            }
            throw error
        }
    }

    static func edit(_ message: String, to text: String, chat: String) async throws {
        guard let api = try ready(to: "edit messages") else { return }
        try await api.editMessage(threadID: chat, messageID: message, content: text)
    }

    /// Messages' Undo Send.
    static func unsend(_ message: String, chat: String) async throws {
        guard let api = try ready(to: "undo a send") else { return }
        try await api.deleteMessage(threadID: chat, messageID: message)
    }

    /// Starts a chat with a first message, in Messages' own new message window.
    static func start(with handles: [String], text: String) async throws {
        guard let api = try ready(to: "start chats") else { return }
        _ = try await api.createThread(userIDs: handles, title: nil, messageText: text)
    }

    /// Reports the other person typing or silencing notifications in this chat until called again; nil stops.
    static func watch(_ chat: String?, _ changed: @escaping @MainActor (Bool, Activity.Silenced?) -> Void) async throws {
        guard let api = try ready(to: "see who's typing") else { return }
        let state = OSAllocatedUnfairLock(initialState: (typing: false, silenced: Activity.Silenced?.none))
        try await api.onThreadSelected(threadID: chat) { events in
            var typing: Bool?, silenced: Activity.Silenced??
            for event in events {
                switch event {
                case let .userActivity(activityType, _, _, _, _): typing = activityType == .typing
                case let .userPresenceUpdated(presence):
                    silenced = .some(presence.status == .dndCanNotify ? .canNotify : presence.status == .dnd ? .silenced : nil)
                default: break
                }
            }
            let new = (typing: typing, silenced: silenced)
            let now = state.withLock { state in
                state = (new.typing ?? state.typing, new.silenced ?? state.silenced)
                return state
            }
            await changed(now.typing, now.silenced)
        }
    }

    /// Shows me typing in this chat, or stops.
    static func type(_ on: Bool, chat: String) async throws {
        guard let api = try ready(to: "show you typing") else { return }
        try await api.sendActivityIndicator(type: on ? "typing" : "none", threadID: chat)
    }

    static func notifyAnyway(chat: String) async throws {
        guard let api = try ready(to: "notify them") else { return }
        // The button can take a moment to show after Messages opens the chat. It's only pressed once: a miss throws.
        for attempt in 1...4 {
            do { return try await api.notifyAnyway(threadID: chat) } catch {
                guard attempt < 4, String(describing: error) == "notifyAnywayButton not found" else { throw error }
                try await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    /// Sends text or a file into the thread of the message `original`.
    static func reply(text: String?, file: URL?, to original: String, chat: String) async throws {
        guard let api = try ready(to: "reply") else { return try await Task.sleep(for: .milliseconds(700)) }
        do {
            _ = try await api.sendMessage(threadID: chat, text: text, filePath: file?.path, quotedMessageID: original)
        } catch {
            throw replyFailure(String(describing: error))
        }
    }

    /// Beeper reports lookup failures as text. Other errors can arrive after Messages has sent the reply.
    static func replyFailure(_ reason: String) -> Failure {
        if reason.hasPrefix("Desired offset ") || reason.hasPrefix("Could not find message ")
            || reason == "Could not find the target part" || reason == "Could not resolve selectable message cell"
            || reason == "message cell nil" || reason == "replyTranscriptView not visible" {
            return Failure(errorDescription: "Couldn't open the original message. Reply in Messages.")
        }
        return Failure(errorDescription: "Couldn't confirm your reply. Check Messages before retrying.")
    }

    /// Marks the chat read, as opening it in Messages does (sending read receipts if they're on), or unread.
    static func setRead(_ read: Bool, chat: String) async throws {
        guard let api = try ready(to: "change chats") else { return }
        if read { try await api.sendReadReceipt(threadID: chat) } else { try await api.markAsUnread(threadID: chat) }
    }

    /// Messages' Hide Alerts.
    static func setMuted(_ muted: Bool, chat: String) async throws {
        guard let api = try ready(to: "change chats") else { return }
        try await api.updateThread(threadID: chat, muted: muted)
    }

    /// The API, or nil against a fixture database, which has no Messages behind it.
    private static func ready(to action: String) throws -> PlatformAPI? {
        if MessagesDB.isFixture { return nil }
        let prompt = ["AXTrustedCheckOptionPrompt": true] as CFDictionary  // kAXTrustedCheckOptionPrompt, which Swift 6 flags as shared state
        guard AXIsProcessTrustedWithOptions(prompt) else {
            throw Failure(errorDescription: "Allow Perch in Privacy & Security settings to \(action).")
        }
        return try api.get()
    }
}
