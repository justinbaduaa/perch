import Contacts
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// A send shown in the thread before Messages has written its row.
struct Pending: Identifiable {
    let id: Int64  // negative, so it never collides with a chat.db ROWID
    let chatID: Int64
    let text: String
    let file: URL?
    var date = Date.now
    var replyTo: String?

    var message: Message {
        let mime = file.flatMap { UTType(filenameExtension: $0.pathExtension)?.preferredMIMEType } ?? ""
        return Message(id: id, guid: "", date: date, fromMe: true, sender: nil, text: text,
                       attachments: file.map { [Attachment(url: $0, mime: mime)] } ?? [], replyTo: replyTo, receipt: .sending)
    }

    /// Its message, once chat.db has it from me: an attachment with the same file name, or the same text, which Messages
    /// saves as several messages in a row when there's a link in it. Then it's the first of those.
    func landed(in messages: [Message]) -> Message? {
        let mine = messages.filter { $0.fromMe && $0.date > date.addingTimeInterval(-5) }
        if let file { return mine.first { $0.attachments.contains { $0.url.lastPathComponent == file.lastPathComponent } } }
        func words(_ text: String) -> String { text.filter { !$0.isWhitespace } }
        let sent = words(text)
        return mine.indices.first { start in
            var saved = ""
            for m in mine[start...] {
                saved += words(m.text)
                if saved == sent { return true }
                if !sent.hasPrefix(saved) { return false }
            }
            return false
        }.map { mine[$0] }
    }
}

/// App state. Polls chat.db off the main thread, and keeps the open chat's thread loaded.
@Observable final class Store {
    /// The settings page, which Settings… goes back to.
    var setupTab: SetupTab = .menuBar
    var appearance = PerchAppearance.load() {
        didSet {
            guard appearance != oldValue else { return }
            appearance.save()
            applyAppearance(appearance)
        }
    }
    @ObservationIgnored var applyAppearance: (PerchAppearance) -> Void = { _ in }
    private(set) var chats: [Chat]
    /// The last messages of chats opened in the panel. Only the open one is kept up to date; switching back to
    /// another shows what it had while that reloads.
    var threads: [Int64: [Message]] = [:]
    private(set) var needsAccess = false
    /// Why chat.db could not be read when it is readable, shown in the panel instead of failing silently.
    private(set) var readError: String?
    private(set) var pending: [Pending] = []
    /// Message guid to the id its bubble had while it was sending, so it stays the same bubble once it's saved.
    @ObservationIgnored private var sentAs: [String: Int64] = [:]
    private(set) var sendErrors: [Chat.ID: String] = [:]
    /// Keep the composer intact when the shortcut takes us back to Search.
    var textDrafts: [Chat.ID: String] = [:]
    /// The thread open over each chat, by `Message.thread`. What's sent then goes in it.
    var openThread: [Chat.ID: String] = [:]
    /// The message being edited in each chat's box, with the draft it took the place of.
    private(set) var editing: [Chat.ID: (message: Message, draft: String?)] = [:]
    /// Messages being taken back, by guid.
    private(set) var unsending: Set<String> = []
    /// The ones Messages has taken back, while they burst.
    private(set) var unsent: Set<String> = []
    /// The new message being written, which the panel shows in place of the chat list.
    var newChat: NewChat?
    let activity: Activity
    /// Edits on their way to Messages, by message guid.
    private(set) var savingEdits: [String: String] = [:]
    private(set) var drafts: [Int64: [URL]] = [:]
    let reactions = Reactions()
    /// Messages' row of recent emoji tapbacks. Picking one sends it through Messages, which adds a row, so it's read
    /// again whenever chat.db changes.
    private(set) var recentEmoji: [String] = []
    let recorder = Recorder()
    /// Message guid to reminder time. The system keeps the reminders, as pending notifications keyed by guid.
    private(set) var reminders: [String: Date] = [:]
    var menuBar: MenuBarSettings {
        didSet {
            guard menuBar != oldValue else { return }
            menuBar.save()
            menuBarUndo = nil
            hoverChat = nil
        }
    }
    /// What `replaceMenuBar` replaced, until the next change or a relaunch.
    private(set) var menuBarUndo: MenuBarSettings?
    /// The chat in the panel. Wait until the panel is visible before reading it.
    var panelChat: Chat? {
        didSet {
            if panelChat != nil { clearSearch() }
            openThread = [:]
            readVisibleChat()
            activity.follow(panelShown ? panelChat : nil)
            Task { await poll() }  // loads its thread now rather than at the next tick
        }
    }
    var panelShown = false {
        didSet {
            if !panelShown { clearSearch() }
            readVisibleChat()
            activity.follow(panelShown ? panelChat : nil)
        }
    }
    var searchQuery = ""
    var searchSelection: Chat.ID?
    var searchResults: [Chat] {
        searchQuery.isEmpty ? chats : chats.filter { name($0).localizedCaseInsensitiveContains(searchQuery) }
    }

    func moveSearchSelection(by step: Int) {
        searchSelection = searchResults.adjacent(to: searchSelection, by: step)?.id
    }

    private func clearSearch() {
        searchQuery = ""
        searchSelection = nil
    }

    /// The menu bar avatar under the pointer.
    var hoverChat: Chat?
    let contacts = ContactBook()
    /// Set by the app delegate, which owns the panel.
    @ObservationIgnored var showPanel: (Chat) -> Void = { _ in }
    @ObservationIgnored var hidePanel: () -> Void = {}
    @ObservationIgnored var showSetup: (SetupTab) -> Void = { _ in }
    /// Looks out for a file dragged from Perch's own window to a face. Drags from other apps are noticed without it.
    @ObservationIgnored var followDrag: () -> Void = {}
    /// Starts or stops the welcome's demonstration of dragging the photo to a face.
    @ObservationIgnored var showDragDemo: (Bool) -> Void = { _ in }

    @ObservationIgnored private var db: MessagesDB?
    /// chat.db's mark (`MessagesDB.mark`) when the chat list last loaded; any change reloads.
    @ObservationIgnored private var lastMark: Int64?
    /// The mark each thread was loaded at.
    @ObservationIgnored private var loadedAt: [Int64: Int64] = [:]
    /// The open chat and the oldest message its thread loaded with. Later loads start there, so a new message adds to
    /// the end instead of pushing the oldest off the top, which moved whatever was being read.
    @ObservationIgnored private var threadStart: (chat: Int64, message: Int64)?
    /// Group pictures as avatar-sized thumbnails; nil for one that won't load.
    @ObservationIgnored private var groupPhotos: [URL: NSImage?] = [:]
    @ObservationIgnored private var nextPendingID: Int64 = -1
    /// The latest send. Each waits for the one before, so they go out in the order they were sent, as in Messages.
    @ObservationIgnored private var lastSend: Task<Bool, Never>?
    private let readDefaults: UserDefaults
    /// Chat guid to the newest unread row opened in Perch, so the bar rings only what came after.
    private var seen: [String: Int]
    /// Chat guids marked unread from Perch, ringed until opened.
    private var markedUnread: Set<String>
    /// Messages' Hide Alerts list, as of the last poll, and what Perch has set since.
    private var mutedKeys: Set<String> = []
    private var mutedOverride: [String: Bool] = [:]

    init(chats: [Chat] = [], menuBar: MenuBarSettings = .load(), activity: Activity = Activity(),
         readDefaults: UserDefaults = .standard) {
        self.readDefaults = readDefaults
        seen = readDefaults.dictionary(forKey: "seen") as? [String: Int] ?? [:]
        markedUnread = Set(readDefaults.stringArray(forKey: "markedUnread") ?? [])
        self.activity = activity
        self.chats = chats
        self.menuBar = menuBar
    }

    func start() {
        recorder.onScreenEnded = { [unowned self] id, file in
            if let file { stage([file], for: id) }  // a finished capture waits for Send
            if let chat = chats.first(where: { $0.id == id }) { showPanel(chat) }
        }
        Task {
            let requests = await UNUserNotificationCenter.current().pendingNotificationRequests()
            for r in requests {
                reminders[r.identifier] = (r.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate()
            }
        }
        Task {
            for await _ in NotificationCenter.default.notifications(named: .CNContactStoreDidChange) {
                contacts.refresh(force: true)
            }
        }
        Task {
            while true {
                contacts.refresh()
                await poll()
                // The tolerance lets macOS run this along with other wakeups.
                try? await Task.sleep(for: .seconds(1.5), tolerance: .milliseconds(panelShown ? 0 : 500))
            }
        }
    }

    var barChats: [Chat] { menuBar.visible(in: chats, recording: recorder.chatID) }

    /// Whether the menu bar has room to pin `chat`.
    func canPin(_ chat: Chat) -> Bool {
        menuBar[chat] == .pinned || chats.count { menuBar[$0] == .pinned } < MenuBarSettings.limits.upperBound
    }

    /// For changes that drop the old choices wholesale: keeps them for Undo.
    func replaceMenuBar(with new: MenuBarSettings) {
        let old = menuBar
        menuBar = new
        menuBarUndo = old
    }

    /// A local dismissal only applies until Messages reads that row. Mark as Unread can reuse its ID.
    func refreshChats(_ updated: [Chat], syncingReads: Bool) {
        chats = updated
        var remaining = seen
        var pendingUnread = markedUnread
        for chat in updated {
            // When syncing, trust the snapshot even if read → unread happened between polls.
            let confirmedUnread = chat.unread != nil && pendingUnread.remove(chat.guid) != nil
            if syncingReads || chat.unread == nil || confirmedUnread {
                remaining[chat.guid] = nil
            }
        }
        if remaining != seen {
            seen = remaining
            readDefaults.set(seen, forKey: "seen")
        }
        if pendingUnread != markedUnread {
            markedUnread = pendingUnread
            readDefaults.set(Array(markedUnread), forKey: "markedUnread")
        }
    }

    func isUnread(_ chat: Chat) -> Bool {
        markedUnread.contains(chat.guid) || chat.unread.map { $0 > seen[chat.guid] ?? 0 } ?? false
    }

    @ObservationIgnored private var visibleRead = VisibleRead()

    private var syncReads: Bool { menuBar.markReadInMessages && AXIsProcessTrusted() }

    private func readVisibleChat() {
        guard panelShown, let id = panelChat?.id, threads[id] != nil,
              let chat = chats.first(where: { $0.id == id }) else {
            visibleRead = VisibleRead()
            return
        }
        guard visibleRead.update(chat, markedUnread: markedUnread.contains(chat.guid)) else { return }
        markSeen(chat)
        // Automatic reads shouldn't prompt for optional access or interrupt a chat with an alert.
        guard syncReads else { return }
        Task { try? await HiddenMessages.setRead(true, chat: chat.guid) }
    }

    private func markSeen(_ chat: Chat?) {
        guard let chat = chats.first(where: { $0.id == chat?.id }) else { return }
        let row = chat.unread.map(Int.init) ?? seen[chat.guid]
        // Checked first: even a remove that finds nothing tells observers, and the strip would redraw every poll.
        guard markedUnread.contains(chat.guid) || seen[chat.guid] != row else { return }
        markedUnread.remove(chat.guid)
        seen[chat.guid] = row
        readDefaults.set(seen, forKey: "seen")
        readDefaults.set(Array(markedUnread), forKey: "markedUnread")
    }

    /// Mark as Read or Unread, here and in Messages.
    func setRead(_ chat: Chat, _ read: Bool) {
        if read {
            markSeen(chat)
        } else {
            markedUnread.insert(chat.guid)
            readDefaults.set(Array(markedUnread), forKey: "markedUnread")
        }
        inMessages { try await HiddenMessages.setRead(read, chat: chat.guid) } undo: {}
    }

    func isMuted(_ chat: Chat) -> Bool {
        mutedOverride[chat.guid] ?? mutedKeys.contains(chat.muteKey)
    }

    /// Hide or Show Alerts in Messages. Perch posts no message alerts of its own.
    func setMuted(_ chat: Chat, _ muted: Bool) {
        mutedOverride[chat.guid] = muted
        inMessages { try await HiddenMessages.setMuted(muted, chat: chat.guid) } undo: { self.mutedOverride[chat.guid] = nil }
    }

    /// Reads Messages' Hide Alerts list: chat identifiers, or group ids, each muted until a date.
    private func refreshMuted() {
        let domain = "com.apple.MobileSMS.CKDNDList" as CFString
        CFPreferencesAppSynchronize(domain)
        let list = CFPreferencesCopyAppValue("CKDNDListKey" as CFString, domain) as? [String: Int] ?? [:]
        mutedKeys = Set(list.filter { Date(timeIntervalSince1970: TimeInterval($0.value)) > .now }.keys)
        mutedOverride = mutedOverride.filter { guid, muted in  // drop what Messages has caught up with
            guard let chat = chats.first(where: { $0.guid == guid }) else { return false }
            return mutedKeys.contains(chat.muteKey) != muted
        }
    }

    /// Runs a change in Messages. If it fails, undoes what Perch already showed and says why.
    private func inMessages(_ change: @escaping () async throws -> Void, undo: @escaping () -> Void) {
        Task {
            do {
                try await change()
            } catch {
                undo()
                let alert = NSAlert()
                alert.messageText = "Messages didn't make the change"
                alert.informativeText = error.sentence
                alert.runModal()
            }
        }
    }

    func name(_ chat: Chat) -> String {
        chat.groupName ?? (chat.handles.isEmpty ? chat.identifier : chat.handles.map(contacts.name).joined(separator: ", "))
    }

    func shortName(_ chat: Chat) -> String { chat.person.map(contacts.shortName) ?? name(chat) }

    /// Their contact photo, or a group's own picture.
    func photo(_ chat: Chat) -> NSImage? {
        if let person = chat.person { return contacts.photo(person) }
        guard let url = chat.photo else { return nil }
        if let cached = groupPhotos[url] { return cached }
        // Group pictures are full-size photos; an avatar needs a small one, decoded once.
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 160,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        let image = CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCreateThumbnailAtIndex($0, 0, options) }
            .map { NSImage(cgImage: $0, size: .zero) }
        groupPhotos[url] = image
        return image
    }

    /// A group's members for its cluster of faces, those with photos first, as Messages shows them.
    func members(_ chat: Chat) -> [Avatar.Member] {
        guard chat.isGroup else { return [] }
        let all = chat.handles.map { Avatar.Member(image: contacts.photo($0), name: contacts.name($0)) }
        return Array((all.filter { $0.image != nil } + all.filter { $0.image == nil }).prefix(4))
    }

    /// Opens the thread in Messages, out from under the panel.
    func openInMessages(_ chat: Chat) {
        hidePanel()
        MessagesApp.open(chat)
    }

    /// Show the bubble immediately, then wait for earlier sends before handing it to Messages.
    @discardableResult
    func send(_ text: String = "", file: URL? = nil, to chat: Chat, replyingTo original: Message? = nil) async -> Bool {
        await post(text, file: file, to: chat, replyingTo: original).value
    }

    private func post(_ text: String = "", file: URL? = nil, to chat: Chat, replyingTo original: Message?) -> Task<Bool, Never> {
        let p = Pending(id: nextPendingID, chatID: chat.id, text: text, file: file, replyTo: original?.thread)
        nextPendingID -= 1
        pending.append(p)  // not animated: the thread glides up to make room by itself (see `ConversationView.Glide`)
        let before = lastSend
        let this = Task {
            _ = await before?.value
            return await hand(p, to: chat, replyingTo: original)
        }
        lastSend = this
        return this
    }

    private func hand(_ p: Pending, to chat: Chat, replyingTo original: Message?) async -> Bool {
        let (text, file) = (p.text, p.file)
        do {
            if let original {
                try await HiddenMessages.reply(text: file == nil ? text : nil, file: file, to: original.guid, chat: chat.guid)
            } else if let file {
                try await MessagesApp.send(file: file, to: chat)
            } else {
                try await MessagesApp.send(text: text, to: chat)
            }
            sendErrors[chat.id] = nil
            Task {  // its row replaces it as it lands (see `poll`); this is for one that never shows, such as a pretend send
                try? await Task.sleep(for: .seconds(30))
                if pending.contains(where: { $0.id == p.id }) { pending.removeAll { $0.id == p.id } }
            }
            return true
        } catch {
            sendErrors[chat.id] = error.sentence
            withAnimation(.smooth) { pending.removeAll { $0.id == p.id } }
            return false
        }
    }

    func stage(_ files: [URL], for chatID: Int64) {
        withAnimation(.smooth) { drafts[chatID, default: []] += files }
    }

    func unstage(_ file: URL, from chatID: Int64) {
        withAnimation(.smooth) { drafts[chatID]?.removeAll { $0 == file } }
    }

    /// Takes `file` back out of every message box.
    func unstage(_ file: URL) {
        for id in drafts.keys { drafts[id]?.removeAll { $0.path == file.path } }
    }

    /// Sends the staged files, then the text, as Messages does, all into `original`'s thread if given. Their bubbles show
    /// at once, as the box empties. A file that fails goes back in the box. False if the text failed, so the caller can
    /// put it back.
    func sendDraft(text: String, to chat: Chat, replyingTo original: Message? = nil) -> Task<Bool, Never> {
        let files = (drafts.removeValue(forKey: chat.id) ?? []).map { ($0, post(file: $0, to: chat, replyingTo: original)) }
        let words = text.isEmpty ? nil : post(text, to: chat, replyingTo: original)
        return Task {
            for (file, sent) in files where await !sent.value { stage([file], for: chat.id) }
            return await words?.value ?? true
        }
    }

    /// Puts the message in the box to change it.
    func startEditing(_ message: Message, in chat: Chat) {
        guard message.canEdit(), savingEdits[message.guid] == nil else {
            sendErrors[chat.id] = "Messages only allows edits for 15 minutes after sending."
            return
        }
        stopEditing(in: chat)
        sendErrors[chat.id] = nil
        editing[chat.id] = (message, textDrafts[chat.id])
        textDrafts[chat.id] = message.text
    }

    /// Puts back what was in the box before the edit.
    func stopEditing(in chat: Chat) {
        guard let edit = editing.removeValue(forKey: chat.id) else { return }
        textDrafts[chat.id] = edit.draft
    }

    /// Saves the edit in the box, and says so only once chat.db has it.
    @discardableResult
    func saveEdit(in chat: Chat, waits: [Duration] = [.milliseconds(200), .milliseconds(400), .seconds(1), .seconds(2), .seconds(3)]) -> Task<Void, Never>? {
        guard let message = editing[chat.id]?.message else { return nil }
        let text = (textDrafts[chat.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        stopEditing(in: chat)
        guard !text.isEmpty, text != message.text else { return nil }
        sendErrors[chat.id] = nil
        savingEdits[message.guid] = text
        return Task {
            let failure = await commit(text, to: message, in: chat, waits: waits)
            savingEdits[message.guid] = nil
            guard let failure else { return }
            sendErrors[chat.id] = failure.reason
            // Back in the box, unless they've started on something else.
            if failure.retry, editing[chat.id] == nil, textDrafts[chat.id] == nil, message.canEdit() {
                editing[chat.id] = (message, nil)
                textDrafts[chat.id] = text
            }
        }
    }

    private func commit(_ text: String, to message: Message, in chat: Chat, waits: [Duration]) async -> (reason: String, retry: Bool)? {
        guard MessagesApp.hidden == nil else { return ("Messages is hidden. Show it, then save again.", true) }
        let started = Date.now
        var refusal: String?
        do {
            try await HiddenMessages.edit(message.guid, to: text, chat: chat.guid)
        } catch let error as HiddenMessages.Failure {
            return (error.sentence, true)
        } catch {
            refusal = error.sentence  // Messages can save the edit even if its automation gave up
        }
        for wait in [Duration.zero] + waits {
            if wait > .zero { try? await Task.sleep(for: wait) }
            switch try? await db?.result(of: text, editing: message, in: chat.id, since: started) {
            case .saved:
                if let i = threads[chat.id]?.firstIndex(where: { $0.guid == message.guid }) {
                    threads[chat.id]?[i].text = text
                    threads[chat.id]?[i].edited = true
                }
                return nil
            case .sentAsNew: return ("Messages sent your edit as a new message.", false)
            case .waiting, nil: continue
            }
        }
        return (refusal ?? "Messages didn’t save your edit.", true)
    }

    /// Messages' Undo Send. The message goes only once chat.db says it's gone.
    @discardableResult
    func unsend(_ message: Message, in chat: Chat, waits: [Duration] = [.milliseconds(200), .milliseconds(400), .seconds(1), .seconds(2), .seconds(3)]) -> Task<Void, Never>? {
        guard message.canUndo(), !unsending.contains(message.guid) else {
            sendErrors[chat.id] = "Messages only allows Undo Send for 2 minutes."
            return nil
        }
        guard MessagesApp.hidden == nil else {
            sendErrors[chat.id] = "Messages is hidden. Show it, then undo again."
            return nil
        }
        if editing[chat.id]?.message.guid == message.guid { stopEditing(in: chat) }
        sendErrors[chat.id] = nil
        unsending.insert(message.guid)
        return Task {
            defer { unsending.remove(message.guid) }
            var refusal: String?
            do { try await HiddenMessages.unsend(message.guid, chat: chat.guid) } catch { refusal = error.sentence }
            for wait in [Duration.zero] + waits {
                if wait > .zero { try? await Task.sleep(for: wait) }
                if (try? await db?.isUnsent(message)) == true {
                    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        unsent.insert(message.guid)
                        try? await Task.sleep(for: .seconds(Collapse.end + 0.05))  // its row has closed up by then
                    }
                    threads[chat.id]?.removeAll { $0.guid == message.guid }
                    unsent.remove(message.guid)
                    return
                }
            }
            sendErrors[chat.id] = refusal ?? "Messages didn’t take it back. They may have it."
        }
    }

    func showNotifyFailure(in chat: Chat) { sendErrors[chat.id] = "Messages didn’t notify them. Try it in Messages." }

    /// The chat with exactly these people, if there is one.
    func chat(with people: [Recipient]) -> Chat? {
        let keys = Set(people.map(\.id))
        return chats.first { $0.isGroup == (keys.count > 1) && $0.groupName == nil && Set($0.handles.map(ContactBook.key)) == keys }
    }

    /// Sends the new message, in the chat these people already have or a new one, then opens it.
    @discardableResult
    func sendNewChat(waits: Int = 20) -> Task<Void, Never>? {
        guard let new = newChat, !new.sending, !new.to.isEmpty else { return nil }
        let text = new.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let chat = chat(with: new.to) {
            newChat = nil
            withAnimation(.smooth(duration: 0.3)) { panelChat = chat }
            return Task { if await !send(text, to: chat) { textDrafts[chat.id] = text } }
        }
        newChat?.sending = true
        newChat?.error = nil
        return Task {
            var refusal: String?
            do { try await HiddenMessages.start(with: new.to.map(\.handle), text: text) } catch { refusal = error.sentence }
            // Messages can start the chat even if its automation gave up, and a second try would send twice.
            for _ in 0..<(refusal == nil ? waits : 4) {
                await poll()
                if let chat = chat(with: new.to) {
                    guard newChat != nil else { return }  // they went back meanwhile
                    newChat = nil
                    withAnimation(.smooth(duration: 0.3)) { panelChat = chat }
                    return
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            newChat?.sending = false
            newChat?.error = refusal ?? "Couldn’t confirm it. Check Messages before sending again."
        }
    }

    func react(_ emoji: String, to message: Message, in chat: Chat) {
        setReaction(reactions.mine(message) == emoji ? nil : emoji, on: message, in: chat)
    }

    func retryReaction(on message: Message, in chat: Chat) {
        guard let change = reactions.changes[message.guid], change.phase != .sending else { return }
        Task {
            if change.phase == .messagesHidden { await MessagesApp.showIfHidden() }
            guard reactions.changes[message.guid]?.id == change.id else { return }
            setReaction(change.desired, on: message, in: chat)
        }
    }

    private func setReaction(_ desired: String?, on message: Message, in chat: Chat) {
        reactions.set(desired, for: message.guid) {
            guard let db = self.db else { throw DBError(message: "Messages is unavailable.") }
            return try await db.myReaction(on: message, chat: chat)
        } send: { emoji, on in
            guard MessagesApp.hidden == nil else { throw HiddenMessages.ReactionBlock.messagesHidden }
            try await HiddenMessages.react(emoji, on: on, message: message.guid, chat: chat.guid)
        } confirmed: { mine in
            guard let index = self.threads[chat.id]?.firstIndex(where: { $0.guid == message.guid }),
                  var row = self.threads[chat.id]?[index], row.mine != mine else { return }
            if let old = row.mine, let i = row.reactions.firstIndex(of: old) { row.reactions.remove(at: i) }
            if let mine { row.reactions.append(mine) }
            row.mine = mine
            self.threads[chat.id]?[index] = row
        }
    }

    func remind(_ message: Message, in chat: Chat, at date: Date) async {
        let content = UNMutableNotificationContent()
        content.title = name(chat)
        content.body = message.text.isEmpty ? "Attachment" : message.text
        let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let request = UNNotificationRequest(identifier: message.guid, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else {
            sendErrors[chat.id] = "Allow notifications for Perch in System Settings to get reminders."
            return
        }
        guard (try? await center.add(request)) != nil else {
            sendErrors[chat.id] = "Couldn't set the reminder."
            return
        }
        withAnimation(.smooth) { reminders[message.guid] = date }
    }

    /// Starts a voice note, or a screen recording, which hides the panel: out of the toolbar's way and out of the shot.
    func record(_ kind: Recorder.Kind, for chat: Chat) {
        Task {
            do {
                try await recorder.start(kind, for: chat)
                sendErrors[chat.id] = nil
                if kind == .screen { hidePanel() }
            } catch {
                sendErrors[chat.id] = error.sentence
            }
        }
    }

    /// Stops the voice note and sends it.
    func finishRecording(to chat: Chat, replyingTo original: Message?) {
        Task {
            if let file = await recorder.stop() { await send(file: file, to: chat, replyingTo: original) }
        }
    }

    /// Reloads the chat list when chat.db changes, and the open chat's thread when it has changed since that loaded.
    private func poll() async {
        do {
            let db = try self.db ?? MessagesDB(path: MessagesDB.path)
            self.db = db
            let mark = try await db.mark()
            needsAccess = false
            readError = nil
            if mark != lastMark {
                let saved = menuBar.pins + menuBar.hidden
                refreshChats(try await db.chats(including: saved), syncingReads: syncReads)
                recentEmoji = HiddenMessages.recentEmoji()
                lastMark = mark  // only once loaded, so a failed load tries again next tick
            }
            refreshMuted()  // Hide Alerts lives in Messages' settings, which chat.db doesn't mark
            if let id = panelChat?.id, loadedAt[id] != mark {
                let from = threadStart?.chat == id ? threadStart?.message : nil
                var thread = try await db.messages(chat: id, from: from)
                if from == nil, let oldest = thread.first { threadStart = (id, oldest.id) }
                for p in pending where p.chatID == id {
                    guard let m = p.landed(in: thread.filter { sentAs[$0.guid] == nil }) else { continue }
                    sentAs[m.guid] = p.id
                    pending.removeAll { $0.id == p.id }
                }
                for i in thread.indices { if let sent = sentAs[thread[i].guid] { thread[i].id = sent } }
                // Messages has emptied these, but they're still to burst.
                for held in threads[id] ?? [] where unsending.contains(held.guid) && !thread.contains(where: { $0.guid == held.guid }) {
                    thread.insert(held, at: thread.firstIndex { $0.date > held.date } ?? thread.endIndex)
                }
                loadedAt[id] = mark
                if let last = thread.last, !last.fromMe, let old = threads[id]?.last, last.date > old.date { activity.answered() }
                if threads[id] != thread { threads[id] = thread }
                reactions.reconcile(thread)
            }
            if panelShown {
                readVisibleChat()
                activity.follow(panelChat)
            }
        } catch {
            (db, lastMark, loadedAt) = (nil, nil, [:])  // the next connection counts marks afresh
            needsAccess = !MessagesDB.readable
            readError = needsAccess ? nil : "\(error)"
        }
    }
}

extension Error {
    /// What to show for a failure: Perch's own errors read as sentences; platform-imessage's read like log lines (it logs
    /// them itself).
    var sentence: String { (self as? LocalizedError)?.errorDescription ?? "Messages didn't respond. Try again." }
}

/// Messages can take several polls to clear an unread row. Retry on reopening, not on every poll.
struct VisibleRead {
    private var id: Chat.ID?
    private var row: Int64?

    mutating func update(_ chat: Chat, markedUnread: Bool) -> Bool {
        let opening = id != chat.id
        defer {
            id = chat.id
            row = chat.latestIncoming ?? chat.unread
        }
        if opening { return markedUnread || chat.unread != nil }
        return chat.unread != nil && chat.unread != row
    }
}
