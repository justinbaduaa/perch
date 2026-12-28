import Foundation
import SQLite3
import UniformTypeIdentifiers

/// A conversation in chat.db. `guid` is the id Messages' AppleScript uses for the chat.
nonisolated struct Chat: Identifiable, Hashable {
    let id: Int64
    let guid: String
    let identifier: String
    let groupName: String?
    let handles: [String]
    /// What Messages' Hide Alerts list calls a group chat. A 1:1 chat goes by its identifier there.
    var groupID: String?
    var lastActive = Date.distantPast
    /// ROWID of their newest unread message, unless I've written since, which means I read it.
    var unread: Int64?
    /// A group's own picture, set in Messages.
    var photo: URL?

    var isGroup: Bool { guid.contains(";+;") }
    /// The other person in a one-to-one chat. A group down to one other member is still a group.
    var person: String? { isGroup ? nil : handles.first }
    /// What Messages' Hide Alerts list calls this chat.
    var muteKey: String { isGroup ? groupID ?? "" : identifier }
}

nonisolated struct Attachment: Hashable {
    let url: URL
    let mime: String
    var isAudio: Bool { mime.hasPrefix("audio/") }
    var isImage: Bool { mime.hasPrefix("image/") }
    var isVideo: Bool { mime.hasPrefix("video/") }
}

/// A link's preview card, as Messages saved it when the link was sent.
nonisolated struct LinkPreview: Hashable {
    let url: URL
    let title: String?
    let site: String?
    /// The page's picture, which Messages keeps as one of the message's attachments.
    var image: URL?
}

/// How far a message of mine has got, as Messages writes under the last one.
nonisolated enum Receipt: Equatable {
    case sending, sent, delivered, read(Date), failed
    /// Delivered while their notifications were silenced, and they haven't been notified since.
    case quiet
}

nonisolated struct Message: Identifiable, Equatable {
    /// Its ROWID, or for one just sent from here, the id its bubble had before it was saved (see `Store.poll`).
    var id: Int64
    let guid: String
    let date: Date
    let fromMe: Bool
    let sender: String?
    var text: String
    var attachments: [Attachment] = []
    var reactions: [String] = []
    /// My own tapback on it, if any.
    var mine: String?
    /// The guid of the message this replies to, in a thread.
    var replyTo: String?
    var link: LinkPreview?
    /// Mine only.
    var receipt: Receipt?
    var edited = false
    /// A plain iMessage that hasn't used up its five edits.
    var takesEdits = false

    /// An iMessage, so Messages can take it back.
    var takesUndo = false

    /// Sent from here, and not in chat.db yet.
    var isPending: Bool { guid.isEmpty }

    /// The guid of the message its thread starts with, which is itself until someone replies.
    var thread: String { replyTo ?? guid }

    /// Messages allows Undo Send for two minutes.
    func canUndo(at now: Date = .now) -> Bool { fromMe && takesUndo && receipt != .failed && now.timeIntervalSince(date) < 2 * 60 }

    /// Messages allows an edit for 15 minutes after sending.
    func canEdit(at now: Date = .now) -> Bool {
        fromMe && takesEdits && receipt != .failed && now.timeIntervalSince(date) < 15 * 60
    }

    /// Photos, videos and other files: what shows as thumbnails, and what Quick Look steps through.
    var media: [Attachment] { attachments.filter { !$0.isAudio } }
}

nonisolated struct DBError: Error { let message: String }

/// Read-only view of the Messages database, read off the main thread. Opening it needs Full Disk Access.
actor MessagesDB {
    static let path = ProcessInfo.processInfo.environment["PERCH_DB"]
        ?? URL.homeDirectory.appending(path: "Library/Messages/chat.db").path
    /// A fixture database has no Messages behind it, so sends and chat actions only pretend.
    static let isFixture = ProcessInfo.processInfo.environment["PERCH_DB"] != nil
    /// The most messages a thread loads.
    static let threadLength: Int64 = 80

    /// Whether Perch can open chat.db, which only Full Disk Access allows.
    static var readable: Bool { FileHandle(forReadingAtPath: path) != nil }

    private var db: OpaquePointer?
    let file: String

    /// Opens without reading, so a missing Full Disk Access shows on the first read, not here.
    init(path: String) throws {
        file = path
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            defer { sqlite3_close(db) }
            throw DBError(message: String(cString: sqlite3_errmsg(db)))
        }
    }

    isolated deinit { sqlite3_close(db) }

    /// Changes whenever Messages writes anything: a message, an edit or unsend, a read, a receipt, a download finishing.
    /// It counts per connection, so marks from two connections can't be compared.
    func mark() throws -> Int64 {
        var version: Int64 = 0
        try query("PRAGMA data_version") { version = $0.int(0) }
        return version
    }

    /// Most recently active conversations first. Messages' index gives each chat's last date without reading the chat.
    /// Unread rows are found once through Messages' unread index, and whether I've written since by walking each chat back
    /// from its end to there: a MAX over each chat's messages took 250 ms on 300k messages.
    func chats(including saved: [String] = []) throws -> [Chat] {
        // Keep chosen chats and the controls to unhide older threads past the recent 100.
        let guids = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        var out: [Chat] = []
        var photos: [(chat: Int, guid: String)] = []
        try query("""
            WITH activity AS MATERIALIZED (
              SELECT ROWID AS id, (SELECT MAX(message_date) FROM chat_message_join WHERE chat_id = chat.ROWID) AS last
              FROM chat WHERE last IS NOT NULL),
            top AS (
              SELECT a.id, c.guid, c.chat_identifier, c.display_name, c.group_id, a.last
              FROM activity a JOIN chat c ON c.ROWID = a.id
              WHERE a.id IN (SELECT id FROM activity ORDER BY last DESC, id DESC LIMIT 100)
                OR c.guid IN (SELECT value FROM json_each(?))),
            unread AS MATERIALIZED (
              SELECT j.chat_id, MAX(m.ROWID) AS row FROM message m CROSS JOIN chat_message_join j
              WHERE j.message_id = m.ROWID AND m.is_from_me = 0 AND m.is_read = 0
                AND m.item_type = 0 AND m.associated_message_type = 0
              GROUP BY j.chat_id)
            SELECT id, guid, chat_identifier, display_name,
              (SELECT group_concat(h.id, ',') FROM chat_handle_join j
                 JOIN handle h ON h.ROWID = j.handle_id WHERE j.chat_id = top.id),
              last, group_id, unread.row,
              (SELECT j.message_id FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
                 WHERE j.chat_id = top.id AND j.message_id > unread.row AND m.is_from_me = 1
                 ORDER BY j.message_id DESC LIMIT 1),
              (SELECT properties FROM chat WHERE ROWID = top.id)
            FROM top LEFT JOIN unread ON unread.chat_id = top.id ORDER BY last DESC, id DESC
            """, guids) { r in
            let unread = r.int(7), mine = r.int(8)  // 0 when there is none
            out.append(Chat(
                id: r.int(0), guid: r.text(1) ?? "", identifier: r.text(2) ?? "",
                groupName: r.text(3).flatMap { $0.isEmpty ? nil : $0 },
                handles: r.text(4)?.split(separator: ",").map(String.init) ?? [],
                groupID: r.text(6),
                lastActive: appleDate(r.int(5)),
                unread: unread > mine ? unread : nil))
            // A group's picture is an attachment, named by `groupPhotoGuid` in the chat's properties plist.
            if out[out.count - 1].isGroup, let data = r.data(9),
               let properties = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let guid = properties["groupPhotoGuid"] as? String {
                photos.append((out.count - 1, guid))
            }
        }
        for (i, guid) in photos {
            try query("SELECT filename FROM attachment WHERE guid = ?", guid) { r in
                out[i].photo = r.text(0).map { URL(filePath: ($0 as NSString).expandingTildeInPath) }
            }
        }
        return out
    }

    /// A chat's rows, oldest first, with tapbacks folded onto their targets: its last `threadLength`, or with `from` (a
    /// message's ROWID) every row since that one, so new messages add to the end and none drop off the top. Bounded at
    /// 1000 in case that message is gone.
    func messages(chat: Int64, from: Int64? = nil) throws -> [Message] {
        var rows: [Message] = []
        var tapbacks: [(target: String, sender: String, type: Int64, emoji: String?)] = []
        var linkImages: [Int64: Int] = [:]  // message ROWID to which of its preview files is the picture
        try query("""
            SELECT m.ROWID, m.guid, m.date, m.is_from_me, h.id, m.text, m.attributedBody,
                   m.associated_message_type, m.associated_message_guid, m.associated_message_emoji,
                   m.thread_originator_guid, m.balloon_bundle_id, m.payload_data,
                   m.is_sent, m.is_delivered, m.date_read, m.error, m.date_edited, m.service, m.message_summary_info,
                   m.was_delivered_quietly, m.did_notify_recipient
            FROM chat_message_join cmj
            JOIN message m ON m.ROWID = cmj.message_id
            LEFT JOIN handle h ON h.ROWID = m.handle_id
            WHERE cmj.chat_id = ? AND m.item_type = 0
              AND cmj.message_date >= COALESCE(
                (SELECT message_date FROM chat_message_join WHERE chat_id = ? AND message_id = ?), 0)
            ORDER BY cmj.message_date DESC, cmj.message_id DESC LIMIT ?
            """, chat, chat, from ?? -1, from == nil ? Self.threadLength : 1000) { r in
            let fromMe = r.int(3) != 0
            if r.int(7) == 0 {
                let edited = r.int(17) != 0
                let text = body(plain: r.text(5), attributed: r.data(6), edited: edited, summary: r.data(19))
                var message = Message(id: r.int(0), guid: r.text(1) ?? "", date: appleDate(r.int(2)),
                                      fromMe: fromMe, sender: fromMe ? nil : r.text(4), text: text, replyTo: r.text(10))
                if r.text(11) == "com.apple.messages.URLBalloonProvider", let preview = r.data(12).flatMap(linkPreview) {
                    message.link = preview.link
                    linkImages[message.id] = preview.image
                }
                message.edited = edited && !text.isEmpty
                if fromMe {
                    message.receipt = r.receipt(at: 13)
                    if message.receipt == .delivered, r.int(20) != 0, r.int(21) == 0 { message.receipt = .quiet }
                    message.takesUndo = r.text(18) == "iMessage"
                    message.takesEdits = message.takesUndo && r.text(11) == nil && !text.isEmpty && editCount(r.data(19)) < 5
                }
                rows.append(message)
            } else if let target = r.text(8) {
                if fromMe {
                    let receipt = r.receipt(at: 13)
                    guard receipt != .failed && receipt != .sending else { return }
                }
                tapbacks.append((target, fromMe ? "me" : r.text(4) ?? "", r.int(7), r.text(9)))
            }
        }
        rows.reverse()

        let index = Dictionary(uniqueKeysWithValues: rows.enumerated().map { ($1.id, $0) })
        var previewFiles: [Int: [URL]] = [:]  // row index to its link preview's files, in order
        // Exactly the rows above (ids are integers, so nothing to escape).
        try query("""
            SELECT maj.message_id, a.filename, a.mime_type
            FROM message_attachment_join maj JOIN attachment a ON a.ROWID = maj.attachment_id
            WHERE maj.message_id IN (\(index.keys.map(String.init).joined(separator: ",")))
            ORDER BY a.ROWID
            """) { r in
            guard let i = index[r.int(0)], let name = r.text(1) else { return }
            let url = URL(filePath: (name as NSString).expandingTildeInPath)
            if name.hasSuffix("pluginPayloadAttachment") { return previewFiles[i, default: []].append(url) }
            guard FileManager.default.fileExists(atPath: url.path) else { return }  // pruned or offloaded to iCloud
            let mime = r.text(2) ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? ""
            rows[i].attachments.append(Attachment(url: url, mime: mime))
            rows[i].takesEdits = false  // a caption is one part of several, and Perch edits whole messages
        }
        for (i, files) in previewFiles {
            guard let n = linkImages[rows[i].id], files.indices.contains(n),
                  FileManager.default.fileExists(atPath: files[n].path) else { continue }
            rows[i].link?.image = files[n]
        }

        // One tapback per person per message: a later one replaces it, a 3000-series row removes it.
        var current: [String: [String: String]] = [:]
        for t in tapbacks.reversed() {
            var target = String(t.target.split(separator: "/").last ?? "")  // "p:0/GUID" or "bp:GUID"
            if target.hasPrefix("bp:") { target.removeFirst(3) }
            if Self.isTapback(t.type) {
                current[target, default: [:]][t.sender] = Self.emoji(type: t.type, custom: t.emoji)
            }
        }
        for i in rows.indices {
            rows[i].reactions = current[rows[i].guid]?.values.sorted() ?? []
            rows[i].mine = current[rows[i].guid]?["me"]
        }

        return rows.filter { !$0.text.isEmpty || !$0.attachments.isEmpty }
    }

    /// Whether Messages took `message` back, which leaves its row with nothing in it.
    func isUnsent(_ message: Message) throws -> Bool {
        var gone = true
        try query("SELECT text, attributedBody, date_edited, message_summary_info FROM message WHERE ROWID = ? AND guid = ?",
                  message.id, message.guid) { r in gone = !unsentParts(r.data(3)).isEmpty }
        return gone
    }

    enum EditResult { case saved, sentAsNew, waiting }

    /// What became of an edit begun at `started`. Messages takes it through its own window, where the new text can end up in
    /// the message box and go out as another message.
    func result(of text: String, editing message: Message, in chat: Int64, since started: Date) throws -> EditResult {
        var result = EditResult.waiting
        try query("""
            SELECT m.ROWID, m.date, m.date_edited, m.text, m.attributedBody
            FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
            WHERE j.chat_id = ? AND m.is_from_me = 1 AND m.ROWID >= ? ORDER BY m.ROWID
            """, chat, message.id) { r in
            let since = started.addingTimeInterval(-1)
            if r.int(0) == message.id {
                if r.int(2) != 0, appleDate(r.int(2)) >= since { result = .saved }
            } else if result == .waiting, appleDate(r.int(1)) >= since, body(plain: r.text(3), attributed: r.data(4), edited: false, summary: nil) == text {
                result = .sentAsNew
            }
        }
        return result
    }

    private static func isTapback(_ type: Int64) -> Bool {
        (2000...2006).contains(type) || (3000...3006).contains(type)
    }

    private static func emoji(type: Int64, custom: String?) -> String? {
        if type == 2006 { return custom }
        let index = Int(type - 2000)
        return HiddenMessages.tapbacks.indices.contains(index) ? HiddenMessages.tapbacks[index].emoji : nil
    }

    /// Read just this bubble even after a chat switch. A missing target cannot confirm a removal.
    func myReaction(on message: Message, chat: Chat) throws -> ReactionState {
        var start: Int64?
        try query("""
            SELECT j.message_date FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
            WHERE j.chat_id = ? AND j.message_id = ? AND m.guid = ?
            """, chat.id, message.id, message.guid) { start = $0.int(0) }
        guard let start else { throw DBError(message: "Message no longer available.") }
        var state = ReactionState.confirmed(nil)
        try query("""
            SELECT m.associated_message_type, m.associated_message_emoji, m.is_sent, m.is_delivered, m.date_read, m.error
            FROM chat_message_join j JOIN message m ON m.ROWID = j.message_id
            WHERE j.chat_id = ? AND j.message_date >= ? AND m.is_from_me = 1 AND m.item_type = 0
              AND COALESCE(m.error, 0) = 0
              AND (m.associated_message_type BETWEEN 2000 AND 2006 OR m.associated_message_type BETWEEN 3000 AND 3006)
              AND REPLACE(SUBSTR(m.associated_message_guid, INSTR(m.associated_message_guid, '/') + 1), 'bp:', '') = ?
            ORDER BY j.message_date DESC, j.message_id DESC LIMIT 1
            """, chat.id, start, message.guid) { r in
            state = r.receipt(at: 2) == .sending ? .sending : .confirmed(Self.emoji(type: r.int(0), custom: r.text(1)))
        }
        return state
    }

    private func query(_ sql: String, _ args: any Bindable..., row: (Row) -> Void) throws {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DBError(message: String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() { arg.bind(stmt, Int32(i + 1)) }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: row(Row(stmt: stmt))
            case SQLITE_DONE: return
            default: throw DBError(message: String(cString: sqlite3_errmsg(db)))
            }
        }
    }
}

/// What a `?` in a query can stand for.
nonisolated private protocol Bindable { func bind(_ stmt: OpaquePointer, _ index: Int32) }
nonisolated extension Int64: Bindable { func bind(_ stmt: OpaquePointer, _ index: Int32) { sqlite3_bind_int64(stmt, index, self) } }
nonisolated extension String: Bindable {
    func bind(_ stmt: OpaquePointer, _ index: Int32) {
        sqlite3_bind_text(stmt, index, self, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))  // SQLITE_TRANSIENT: sqlite copies it
    }
}

nonisolated private struct Row {
    let stmt: OpaquePointer
    /// The four consecutive columns is_sent, is_delivered, date_read and error.
    func receipt(at start: Int32) -> Receipt {
        if int(start + 3) != 0 { return .failed }
        if int(start + 2) > 0 { return .read(appleDate(int(start + 2))) }
        if int(start + 1) != 0 { return .delivered }
        return int(start) != 0 ? .sent : .sending
    }
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(stmt, i) }
    func text(_ i: Int32) -> String? { sqlite3_column_text(stmt, i).map { String(cString: $0) } }
    func data(_ i: Int32) -> Data? {
        sqlite3_column_blob(stmt, i).map { Data(bytes: $0, count: Int(sqlite3_column_bytes(stmt, i))) }
    }
}

/// Reads the preview Messages saved for a link: an NSKeyedArchiver plist of Messages' own classes, walked as plain
/// dictionaries (as Beeper's platform-imessage does). The picture is an index into the message's preview files.
nonisolated func linkPreview(_ data: Data) -> (link: LinkPreview, image: Int?)? {
    guard let archive = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
          let objects = archive["$objects"] as? [Any],
          let root = (archive["$top"] as? [String: Any])?["root"] else { return nil }
    func resolve(_ value: Any, _ depth: Int) -> Any? {
        guard depth < 32 else { return nil }  // archives can refer back to themselves
        if let uid = archiveUID(value) { return objects.indices.contains(uid) ? resolve(objects[uid], depth + 1) : nil }
        switch value {
        case let string as String:
            return string == "$null" ? nil : string
        case let dict as [String: Any]:
            if let keys = dict["NS.keys"] as? [Any], let values = dict["NS.objects"] as? [Any] {
                var out: [String: Any] = [:]
                for (k, v) in zip(keys, values) { if let k = resolve(k, depth + 1) as? String { out[k] = resolve(v, depth + 1) } }
                return out
            }
            if let values = dict["NS.objects"] as? [Any] { return values.compactMap { resolve($0, depth + 1) } }
            var out: [String: Any] = [:]
            for (k, v) in dict where k != "$class" { out[k] = resolve(v, depth + 1) }
            return out
        default:
            return value
        }
    }
    guard let meta = (resolve(root, 0) as? [String: Any])?["richLinkMetadata"] as? [String: Any] else { return nil }
    func string(_ v: Any?) -> String? { (v as? String) ?? ((v as? [String: Any])?["NS.string"] as? String) }
    func url(_ v: Any?) -> URL? { string((v as? [String: Any])?["NS.relative"] ?? v).flatMap(URL.init(string:)) }
    guard let link = url(meta["originalURL"]) ?? url(meta["URL"]) else { return nil }
    let title = string(meta["title"]).flatMap { $0.isEmpty ? nil : $0 }
    let image = (meta["image"] as? [String: Any])?["richLinkImageAttachmentSubstituteIndex"] as? Int
    return (LinkPreview(url: link, title: title, site: string(meta["siteName"]), image: nil), image)
}

/// A keyed archive's reference to another of its objects. Binary plists hold these as an opaque CF type.
nonisolated private func archiveUID(_ value: Any) -> Int? {
    if let dict = value as? [String: Any] { return dict.count == 1 ? dict["CF$UID"] as? Int : nil }
    if value is String || value is Data || value is NSNumber || value is [Any] { return nil }
    let text = String(describing: value)  // "<CFKeyedArchiverUID 0x…>{value = 7}"
    guard text.contains("CFKeyedArchiverUID"), let r = text.range(of: #"value = \d+"#, options: .regularExpression) else { return nil }
    return Int(text[r].dropFirst("value = ".count))
}

/// chat.db stores dates as nanoseconds since 2001-01-01, which is Foundation's reference date.
nonisolated private func appleDate(_ ns: Int64) -> Date { Date(timeIntervalSinceReferenceDate: Double(ns) / 1_000_000_000) }

/// Messages keeps most text only in `attributedBody`, an NSArchiver typedstream of an NSAttributedString.
/// A message's words. An edit rewrites the attributed text and can leave the plain one as it was.
nonisolated private func body(plain: String?, attributed: Data?, edited: Bool, summary: Data?) -> String {
    let plain = unsentParts(summary).isEmpty ? plain.flatMap { $0.isEmpty ? nil : $0 } : nil  // it can outlive an Undo Send
    let raw = (edited ? attributed.flatMap(decodeAttributedBody) ?? plain : plain ?? attributed.flatMap(decodeAttributedBody)) ?? ""
    return raw.replacingOccurrences(of: "\u{FFFC}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Which parts of a message Undo Send took back.
nonisolated private func unsentParts(_ summary: Data?) -> [Any] {
    guard let summary, let info = try? PropertyListSerialization.propertyList(from: summary, format: nil) as? [String: Any] else { return [] }
    return info["rp"] as? [Any] ?? []
}

/// How many times a message has been edited: its history in the summary Messages keeps, less the original.
nonisolated private func editCount(_ summary: Data?) -> Int {
    guard let summary, let info = try? PropertyListSerialization.propertyList(from: summary, format: nil) as? [String: Any],
          let history = info["ec"] as? [String: Any] else { return 0 }
    return max(0, (history.values.compactMap { ($0 as? [Any])?.count }.max() ?? 1) - 1)
}

nonisolated private func decodeAttributedBody(_ data: Data) -> String? {
    (NSUnarchiver(forReadingWith: data)?.decodeObject() as? NSAttributedString)?.string
}
