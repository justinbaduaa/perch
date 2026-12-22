import SwiftUI

nonisolated enum ReactionState: Equatable {
    case sending
    case confirmed(String?)
}

@Observable final class Reactions {
    struct Change {
        enum Phase { case sending, unconfirmed, needsAccess, messagesHidden, targetUnavailable }

        let id = UUID()
        let desired: String?
        var phase = Phase.sending
    }

    private(set) var changes: [String: Change] = [:]
    var busy: Bool { changes.values.contains { $0.phase == .sending } }

    func dismiss(_ guid: String) {
        guard changes[guid]?.phase != .sending else { return }
        changes[guid] = nil
    }

    func mine(_ message: Message) -> String? {
        guard let change = changes[message.guid], change.phase == .sending else { return message.mine }
        return change.desired
    }

    /// A late write can settle a failure after the user has switched away and back.
    func reconcile(_ messages: [Message]) {
        guard !changes.isEmpty else { return }
        for message in messages {
            if let change = changes[message.guid], change.phase != .sending, change.desired == message.mine {
                changes[message.guid] = nil
            }
        }
    }

    /// One worker per bubble. A new pick replaces the queued choice while Messages finishes the current one.
    @discardableResult
    func set(_ desired: String?, for guid: String,
             read: @escaping () async throws -> ReactionState,
             send: @escaping (String, Bool) async throws -> Void,
             confirmed: @escaping (String?) -> Void,
             waits: [Duration] = [.milliseconds(150), .milliseconds(350), .milliseconds(600), .seconds(1)]) -> Task<Void, Never>? {
        let running = changes[guid]?.phase == .sending
        withAnimation(.smooth) { changes[guid] = Change(desired: desired) }
        guard !running else { return nil }
        return Task {
            while let change = changes[guid], change.phase == .sending {
                let phase = await apply(change, for: guid, read: read, send: send, waits: waits)
                guard changes[guid]?.id == change.id else { continue }
                withAnimation(.smooth) {
                    if let phase {
                        changes[guid]?.phase = phase
                    } else {
                        confirmed(change.desired)
                        changes[guid] = nil
                    }
                }
            }
        }
    }

    private func apply(_ change: Change, for guid: String, read: () async throws -> ReactionState,
                       send: (String, Bool) async throws -> Void, waits: [Duration]) async -> Change.Phase? {
        func waitForSavedReaction(where matches: (String?) -> Bool) async -> ReactionState? {
            var delays = [Duration.zero] + waits, stillSending = 0
            while !delays.isEmpty {
                let delay = delays.removeFirst()
                if delay > .zero {
                    do { try await Task.sleep(for: delay) } catch { return nil }
                }
                let state = try? await read()
                if case let .confirmed(value) = state, matches(value) { return .confirmed(value) }
                // Messages has it but hasn't sent it yet. Texts go through the iPhone, which can take a while.
                if state == .sending, delays.isEmpty, stillSending < 20, let last = waits.last {
                    stillSending += 1
                    delays.append(last)
                }
            }
            return nil
        }

        // A second click on the same emoji removes it. Check the saved state before every attempt, including Retry.
        for attempt in 1...3 {
            guard case let .confirmed(current) = await waitForSavedReaction(where: { _ in true }) else { return .unconfirmed }
            guard changes[guid]?.id == change.id, current != change.desired, let emoji = change.desired ?? current else { return nil }
            var gaveUp = false
            do {
                try await send(emoji, change.desired != nil)
            } catch is HiddenMessages.Failure {
                return .needsAccess
            } catch HiddenMessages.ReactionBlock.messagesHidden {
                return .messagesHidden
            } catch HiddenMessages.ReactionBlock.targetUnavailable {
                if attempt == 3 { return .targetUnavailable }
                continue  // nothing was pressed, so there's nothing to wait for
            } catch {
                gaveUp = true  // Messages can still have saved it
            }
            if await waitForSavedReaction(where: { $0 == change.desired }) != nil { return nil }
            // Sometimes a press does nothing. One more is safe: it's skipped if the picker already shows the reaction on.
            guard gaveUp || attempt == 1 else { return .unconfirmed }
        }
        return .unconfirmed
    }
}
