import AppKit
import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let openChats = Self("openChats", initial: .init(.p, modifiers: [.control, .option]))
}

struct ChatShortcut: Identifiable {
    enum Action: Equatable {
        case search, move(Int), avatar(Int)
    }

    let id: KeyboardShortcuts.Name
    let title: String
    let action: Action

    static let global = Self(id: .openChats, title: "Open Chats", action: .search)
    static let navigation = [
        Self(id: .init("searchChats", initial: .init(.k, modifiers: .command)), title: "Search chats", action: .search),
        Self(id: .init("previousChat", initial: .init(.upArrow, modifiers: .option)), title: "Previous chat", action: .move(-1)),
        Self(id: .init("nextChat", initial: .init(.downArrow, modifiers: .option)), title: "Next chat", action: .move(1)),
    ]
    static let avatars = [KeyboardShortcuts.Key.one, .two, .three, .four, .five, .six, .seven, .eight, .nine].enumerated().map { index, key in
        Self(id: .init("avatar\(index + 1)", initial: .init(key, modifiers: .command)),
             title: "Avatar \(index + 1)", action: .avatar(index))
    }
    static let local = navigation + avatars
    static let all = [global] + local

    static var usingDefaults: Bool { all.allSatisfy { $0.id.shortcut == $0.id.initialShortcut } }

    func validate(_ keys: KeyboardShortcuts.Shortcut) -> KeyboardShortcuts.ValidationResult {
        if let other = Self.all.first(where: { $0.id != id && $0.id.shortcut == keys }) {
            return .disallow(reason: "Perch already uses this shortcut for \(other.title).")
        }
        return .allow
    }

    // Only Open Chats registers with macOS. The panel handles the other keys itself.
    static func action(for event: NSEvent) -> Action? {
        guard !event.modifierFlags.isDisjoint(with: [.command, .option, .control, .function]),
              let keys = KeyboardShortcuts.Shortcut(event: event) else { return nil }
        return local.first { $0.id.shortcut == keys }?.action
    }
}

extension Array where Element == Chat {
    func adjacent(to id: Chat.ID?, by step: Int) -> Chat? {
        guard let index = firstIndex(where: { $0.id == id }) else { return first }
        let next = index + step
        return self[indices.contains(next) ? next : index]
    }
}
