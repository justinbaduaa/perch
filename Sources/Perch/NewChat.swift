import SwiftUI

/// Someone to start a chat with: a contact's number or email, or one typed in.
struct Recipient: Hashable, Identifiable {
    let name: String
    let handle: String
    var id: String { ContactBook.key(handle) }

    /// A phone number or an email that isn't in Contacts.
    init?(typed: String) {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        let email = text.wholeMatch(of: /[^@\s]+@[^@\s]+\.[^@\s]+/) != nil
        let digits = text.filter(\.isNumber)
        guard email || digits.count >= 7 && text.allSatisfy({ $0.isNumber || "+-(). ".contains($0) }) else { return nil }
        self.init(name: text, handle: text)
    }

    init(name: String, handle: String) {
        self.name = name
        self.handle = handle.contains("@") ? handle : (handle.hasPrefix("+") ? "+" : "") + handle.filter(\.isNumber)
    }
}

/// The new message being written, while the panel shows it.
struct NewChat: Equatable {
    var to: [Recipient] = []
    var text = ""
    var sending = false
    var error: String?
}

struct NewChatView: View {
    @Bindable var store: Store
    let focus: FocusState<PanelField?>.Binding
    @State private var query = ""
    @State private var picked: Recipient.ID?

    private var draft: NewChat { store.newChat ?? NewChat() }

    private var matches: [Recipient] {
        guard !query.isEmpty else { return [] }
        let chosen = Set(draft.to.map(\.id))
        var found = store.contacts.recipients(matching: query).filter { !chosen.contains($0.id) }
        if let typed = Recipient(typed: query), !chosen.contains(typed.id), !found.contains(where: { $0.id == typed.id }) { found.insert(typed, at: 0) }
        return Array(found.prefix(30))
    }

    var body: some View {
        let matches = matches
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Button { withAnimation(.smooth(duration: 0.2)) { store.newChat = nil } } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).accessibilityLabel("Back to chats")
                Text("New Message").font(.headline)
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            VStack(alignment: .leading, spacing: 8) {
                if !draft.to.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) { ForEach(draft.to) { chip($0) } }
                    }
                    .scrollIndicators(.never)
                }
                TextField(draft.to.isEmpty ? "To: name, number or email" : "Add someone", text: $query)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: .recipient)
                    .onKeyPress(keys: [.upArrow, .downArrow]) { key in
                        guard !matches.isEmpty else { return .ignored }
                        let at = matches.firstIndex { $0.id == picked } ?? 0
                        picked = matches[min(max(at + (key.key == .downArrow ? 1 : -1), 0), matches.count - 1)].id
                        return .handled
                    }
                    .onKeyPress(.delete) {
                        guard query.isEmpty, !draft.to.isEmpty else { return .ignored }
                        store.newChat?.to.removeLast()
                        return .handled
                    }
                    .onSubmit {
                        if let person = matches.first(where: { $0.id == picked }) ?? matches.first { add(person) }
                        else if query.isEmpty, !draft.to.isEmpty { focus.wrappedValue = .newMessage }
                    }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(.quaternary, in: .rect(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 12)
            ScrollView {
                LazyVStack(spacing: 0) { ForEach(matches) { row($0, selected: $0.id == (picked ?? matches.first?.id)) } }
                    .padding(6)
            }
            .scrollIndicators(.never)
            .overlay {
                if !query.isEmpty, matches.isEmpty {
                    Text("No one by that name. You can type a number or email.").foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).padding(30)
                }
            }
            box
        }
        .disabled(draft.sending)
        .onChange(of: query) { picked = nil }
    }

    private func add(_ person: Recipient) {
        withAnimation(.smooth(duration: 0.15)) { store.newChat?.to.append(person) }
        store.newChat?.error = nil
        query = ""
        focus.wrappedValue = .recipient
    }

    private func chip(_ person: Recipient) -> some View {
        Button { withAnimation(.smooth(duration: 0.15)) { store.newChat?.to.removeAll { $0.id == person.id } } } label: {
            HStack(spacing: 5) {
                Text(person.name).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .font(.callout.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Color.solidBlue, in: .capsule)
        }
        .buttonStyle(.plain).accessibilityLabel("Remove \(person.name)")
    }

    private func row(_ person: Recipient, selected: Bool) -> some View {
        Button { add(person) } label: {
            HStack(spacing: 10) {
                Avatar(image: store.contacts.photo(person.handle), name: person.name, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(person.name).lineLimit(1)
                    if person.name != person.handle { Text(person.handle).font(.caption).opacity(0.7).lineLimit(1) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(selected ? Color(nsColor: .alternateSelectedControlTextColor) : .primary)
            .background(selected ? Color(nsColor: .selectedContentBackgroundColor) : .clear, in: .rect(cornerRadius: 10, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var box: some View {
        let ready = !draft.to.isEmpty && !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            TextField("Message", text: Binding { draft.text } set: { store.newChat?.text = $0 }, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...5)
                .focused(focus, equals: .newMessage)
                .onSubmit { if ready { store.sendNewChat() } }
            if let error = draft.error { Text(error).font(.caption).foregroundStyle(.secondary) }
            HStack {
                if draft.sending { Text("Starting the chat in Messages…").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Button("Send ↵") { store.sendNewChat() }
                    .buttonStyle(.plain).font(.callout.weight(.semibold))
                    .padding(.horizontal, 12).padding(.vertical, 5).background(.quaternary, in: .capsule)
                    .disabled(!ready)
            }
        }
        .padding(12)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 18, style: .continuous))
        .padding(10)
    }
}
