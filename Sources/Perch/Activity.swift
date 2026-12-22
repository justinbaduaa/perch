import AppKit

/// What Messages shows at the end of a one-to-one thread, typing dots and silenced notifications, and my own typing.
/// Messages keeps none of it in chat.db, so Beeper reads it off Messages' window and types a space there for mine. That
/// needs the window on screen: without one this stays quiet rather than open it.
@Observable final class Activity {
    enum Silenced { case silenced, canNotify }

    private(set) var typing = false
    private(set) var silenced: Silenced?
    /// Whether Notify Anyway is on its way.
    private(set) var notifying = false
    @ObservationIgnored private var watched: String?
    @ObservationIgnored private var mine: String?
    @ObservationIgnored private var pause: Task<Void, Never>?
    /// Each call to Messages waits for the one before, so a stop can't overtake its start.
    @ObservationIgnored private var last: Task<Void, Never>?
    private let canWatch: () -> Bool
    private let watch: (String?, @escaping @MainActor (Bool, Silenced?) -> Void) async throws -> Void
    private let type: (Bool, String) async throws -> Void
    private let notify: (String) async throws -> Void

    init(canWatch: @escaping () -> Bool = { AXIsProcessTrusted() && MessagesApp.hasWindow },
         watch: @escaping (String?, @escaping @MainActor (Bool, Silenced?) -> Void) async throws -> Void = HiddenMessages.watch,
         type: @escaping (Bool, String) async throws -> Void = HiddenMessages.type,
         notify: @escaping (String) async throws -> Void = HiddenMessages.notifyAnyway) {
        self.canWatch = canWatch
        self.watch = watch
        self.type = type
        self.notify = notify
    }

    /// Follows `chat`, the one in the panel, or nothing.
    func follow(_ chat: Chat?) {
        let guid = chat.flatMap { $0.isGroup ? nil : $0.guid }
        guard guid != watched else { return }
        stopTyping()
        (typing, silenced, notifying) = (false, nil, false)
        if guid == nil || canWatch() {
            guard guid != nil || watched != nil else { return }
            watched = guid
            run { [self] in
                try await watch(guid) { [weak self] typing, silenced in
                    guard let self, watched == guid, guid != nil else { return }
                    self.typing = typing
                    self.silenced = silenced
                }
            }
        }
    }

    /// The message box changed. Theirs shows me typing until I send, clear the box or stop for five seconds.
    func typed(_ text: String, in chat: Chat) {
        guard !text.isEmpty else { return stopTyping() }
        guard watched == chat.guid, canWatch() else { return }
        pause?.cancel()
        pause = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
            self?.stopTyping()
        }
        guard mine == nil else { return }
        mine = chat.guid
        run { [self] in try await type(true, chat.guid) }
    }

    func stopTyping() {
        pause?.cancel()
        guard let guid = mine else { return }
        mine = nil
        run { [self] in try await type(false, guid) }
    }

    func notifyAnyway() async -> Bool {
        guard let watched, silenced == .canNotify, !notifying else { return false }
        notifying = true
        defer { notifying = false }
        do { try await notify(watched) } catch { return false }
        silenced = .silenced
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
