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
            for delay in [Duration.zero] + waits {
                if delay > .zero {
                    do { try await Task.sleep(for: delay) } catch { return nil }
                }
                if case let .confirmed(value) = try? await read(), matches(value) { return .confirmed(value) }
            }
            return nil
        }

        // A second click on the same emoji removes it. Check the saved state before every attempt, including Retry.
        guard case let .confirmed(current) = await waitForSavedReaction(where: { _ in true }) else { return .unconfirmed }
        guard changes[guid]?.id == change.id, current != change.desired, let emoji = change.desired ?? current else { return nil }
        do {
            try await send(emoji, change.desired != nil)
        } catch is HiddenMessages.Failure {
            return .needsAccess
        } catch HiddenMessages.ReactionBlock.messagesHidden {
            return .messagesHidden
        } catch HiddenMessages.ReactionBlock.targetUnavailable {
            return .targetUnavailable
        } catch {
            // Messages can save the reaction even if its automation timed out.
        }
        let result = await waitForSavedReaction { $0 == change.desired }
        return result == nil ? .unconfirmed : nil
    }
}
