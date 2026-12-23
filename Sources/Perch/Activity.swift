import SwiftUI

/// What Messages shows at the end of a one-to-one thread, typing dots and silenced notifications, and my own typing.
/// Messages keeps none of it in chat.db, so Beeper reads it off Messages' window and types a space there for mine. The
/// window can be covered or on another Space. If it's closed, this stays quiet rather than open it.
@Observable final class Activity {
    enum Silenced { case silenced, canNotify }

    private(set) var typing = false
    private(set) var silenced: Silenced?
    /// Whether Notify Anyway is on its way.
    private(set) var notifying = false
    /// The last message Notify Anyway went out for, until chat.db has it.
    private(set) var notified: String?
    @ObservationIgnored private var watched: String?
    /// Counts chats followed, so only the latest reaches Messages.
    @ObservationIgnored private var follows = 0
    @ObservationIgnored private var mine: String?
    /// The chat Messages is showing me typing in.
    @ObservationIgnored private var shown: String?
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// The dots, on their way out.
    @ObservationIgnored private var fading: Task<Void, Never>?
    /// Each call to Messages waits for the one before, so a stop can't overtake its start.
    @ObservationIgnored private var last: Task<Void, Never>?
    /// How long a chat stays open before Messages is asked to open it too.
    private let settling: Duration
    /// How long the dots wait for the message they were for.
    private let lingering: Duration
    private let canWatch: () -> Bool
    private let watch: (String?, @escaping @MainActor (Bool, Silenced?) -> Void) async throws -> Void
    private let type: (Bool, String) async throws -> Void
    private let notify: (String) async throws -> Void

    init(settling: Duration = .milliseconds(500), lingering: Duration = .seconds(1), canWatch: @escaping () -> Bool = { AXIsProcessTrusted() && MessagesApp.hasWindow },
         watch: @escaping (String?, @escaping @MainActor (Bool, Silenced?) -> Void) async throws -> Void = HiddenMessages.watch,
         type: @escaping (Bool, String) async throws -> Void = HiddenMessages.type,
         notify: @escaping (String) async throws -> Void = HiddenMessages.notifyAnyway) {
        self.settling = settling
        self.lingering = lingering
        self.canWatch = canWatch
        self.watch = watch
        self.type = type
        self.notify = notify
    }

    /// Follows `chat`, the one in the panel, or nothing. Asked again as the panel stays open, in case Messages' window
    /// opens later.
    func follow(_ chat: Chat?) {
        var guid = chat.flatMap { $0.isGroup ? nil : $0.guid }
        guard guid != watched else { return }
        if guid != nil, !canWatch() { guid = nil }
        guard guid != watched else { return }
        stopTyping()
        fading?.cancel()
        (typing, silenced, notifying) = (false, nil, false)
        watched = guid
        follows += 1
        let follow = follows
        run { [self] in
            // Flicking through chats would otherwise have Messages open every one of them, long after the last.
            guard follow == follows else { return }
            if guid != nil { try await Task.sleep(for: settling) }
            guard follow == follows else { return }
            try await watch(guid) { [weak self] typing, silenced in
                guard let self, watched == guid, guid != nil else { return }
                if typing { fading?.cancel(); self.typing = true } else if self.typing { fade() }
                self.silenced = silenced
            }
        }
    }

    /// Messages drops the dots a moment before the message is in chat.db. They wait for it, so it takes their place and the
    /// chat doesn't slide down and up again.
    private func fade() {
        fading?.cancel()
        fading = Task { [weak self, lingering] in
            guard (try? await Task.sleep(for: lingering)) != nil else { return }
            self?.typing = false
        }
    }

    /// Their message landed.
    func answered() {
        fading?.cancel()
        typing = false
    }

    /// The message box changed. Theirs shows me typing until I send, clear the box or stop for five seconds.
    func typed(_ text: String, in chat: Chat) {
        guard !text.isEmpty else { return stopTyping() }
        guard watched == chat.guid, mine != nil || canWatch() else { return }  // asks Messages, so not on every key
        pause?.cancel()
        pause = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            self?.stopTyping()
        }
        guard mine == nil else { return }
        mine = chat.guid
        run { [self] in
            guard mine == chat.guid else { return }
            shown = chat.guid
            try await type(true, chat.guid)
        }
    }

    func stopTyping() {
        pause?.cancel()
        guard let guid = mine else { return }
        mine = nil
        run { [self] in
            guard shown == guid else { return }
            shown = nil
            try await type(false, guid)
        }
    }

    /// What to show under `last`, the thread's newest message. Messages' window says it best, but it can't be read while
    /// it's closed or in use, so chat.db's word on a recent message will do.
    func silenced(after last: Message?, now: Date = .now) -> Silenced? {
        guard let last, last.receipt == .quiet, last.guid != notified, now.timeIntervalSince(last.date) < 60 * 60 else { return silenced }
        return .canNotify
    }

    func notifyAnyway(_ chat: Chat, about message: Message?) async -> Bool {
        guard !notifying else { return false }
        notifying = true
        defer { notifying = false }
        do { try await notify(chat.guid) } catch { return false }
        withAnimation(.smooth(duration: 0.3)) {
            if watched == chat.guid { silenced = .silenced }
            notified = message?.guid
        }
        return true
    }

    /// Waits for everything asked of Messages so far.
    func settle() async { await last?.value }

    private func run(_ step: @escaping () async throws -> Void) {
        let before = last
        last = Task {
            await before?.value
            try? await step()  // extras: a miss shows nothing, and the next chat starts over
        }
    }
}
