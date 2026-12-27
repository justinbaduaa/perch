import AppKit
import AVFoundation
import SQLite3
import Testing
@testable import Perch

/// Builds a chat.db with the columns Perch reads and checks what comes back.
@Test func readsTextAttachmentsAndTapbacks() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let photo = dir.appending(path: "photo.jpg")
    try Data([0xFF]).write(to: photo)
    let archived = NSArchiver.archivedData(withRootObject: NSAttributedString(string: "from attributedBody"))
    let blob = archived.map { String(format: "%02x", $0) }.joined()
    // A link preview as Messages saves it: the metadata archived, its picture swapped for the index of a file.
    let preview = dir.appending(path: "AB12.pluginPayloadAttachment")
    try Data([0xFF]).write(to: preview)
    let payload = try NSKeyedArchiver.archivedData(withRootObject: ["richLinkMetadata": [
        "title": "Cobalt", "siteName": "American Express", "URL": NSURL(string: "https://americanexpress.com/x")!,
        "image": ["richLinkImageAttachmentSubstituteIndex": 0],
    ]] as NSDictionary, requiringSecureCoding: false).map { String(format: "%02x", $0) }.joined()
    // A group's picture, as Messages names it in the chat's properties.
    let properties = try PropertyListSerialization.data(fromPropertyList: ["groupPhotoGuid": "GP1"], format: .binary, options: 0)
        .map { String(format: "%02x", $0) }.joined()

    let path = dir.appending(path: "chat.db").path
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    let sql = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier TEXT, display_name TEXT, group_id TEXT,
          properties BLOB);
        CREATE TABLE chat_handle_join (chat_id INTEGER, handle_id INTEGER);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER,
          date INTEGER, is_from_me INTEGER, item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0,
          associated_message_guid TEXT, associated_message_emoji TEXT, is_read INTEGER DEFAULT 0,
          thread_originator_guid TEXT, balloon_bundle_id TEXT, payload_data BLOB, is_sent INTEGER DEFAULT 0,
          is_delivered INTEGER DEFAULT 0, date_read INTEGER DEFAULT 0, error INTEGER DEFAULT 0,
          date_edited INTEGER DEFAULT 0, service TEXT DEFAULT 'iMessage', message_summary_info BLOB,
          was_delivered_quietly INTEGER DEFAULT 0, did_notify_recipient INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, guid TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);

        INSERT INTO handle VALUES (1, '+15551234567');
        INSERT INTO chat VALUES (1, 'any;-;+15551234567', '+15551234567', '', 'U1', NULL),
          (2, 'any;+;chat9', 'chat9', 'Team', 'U2', X'\(properties)');
        INSERT INTO chat_handle_join VALUES (1, 1), (2, 1);
        INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, date, is_from_me, item_type,
                             associated_message_type, associated_message_guid) VALUES
          (1, 'A', 'hello', NULL, 1, 1000, 0, 0, 0, NULL),
          (2, 'B', NULL, X'\(blob)', 0, 2000, 1, 0, 0, NULL),
          (3, 'C', char(65532), NULL, 1, 3000, 0, 0, 0, NULL),
          (4, 'R1', NULL, NULL, 1, 4000, 0, 0, 2000, 'p:0/B'),
          (5, 'R2', NULL, NULL, 0, 5000, 1, 0, 2003, 'p:0/A'),
          (6, 'R3', NULL, NULL, 1, 6000, 0, 0, 3000, 'p:0/B'),
          (7, 'G', NULL, NULL, 1, 7000, 0, 1, 0, NULL),
          (8, 'D', NULL, NULL, 1, 8000, 0, 0, 0, NULL),
          (9, 'Z', 'old group', NULL, 1, 500, 0, 0, 0, NULL);
        INSERT INTO chat_message_join SELECT 1, ROWID, date FROM message WHERE ROWID < 9;
        INSERT INTO message (ROWID, guid, text, handle_id, date, is_from_me, is_read, balloon_bundle_id, payload_data)
          VALUES (10, 'L', 'https://americanexpress.com/x', 1, 400, 0, 1, 'com.apple.messages.URLBalloonProvider', X'\(payload)');
        INSERT INTO chat_message_join VALUES (2, 9, 500), (2, 10, 400);
        INSERT INTO attachment VALUES (1, '\(photo.path)', 'image/jpeg', 'P1'), (2, '/nope/gone.jpg', 'image/jpeg', 'P2'),
          (3, '\(preview.path)', NULL, 'P3'), (4, '~/Library/Messages/Attachments/gp.jpeg', 'image/jpeg', 'GP1');
        INSERT INTO message_attachment_join VALUES (3, 1), (8, 2), (10, 3);
        UPDATE message SET thread_originator_guid = 'A' WHERE ROWID = 3;
        UPDATE message SET is_read = 1 WHERE ROWID IN (1, 3);
        UPDATE message SET is_sent = 1, is_delivered = 1, date_read = 9000000000 WHERE ROWID = 2;
        UPDATE message SET is_sent = 1 WHERE ROWID = 5;
        """
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)

    let messages = try MessagesDB(path: path)
    let chats = try await messages.chats()
    #expect(chats.map(\.groupName) == [nil, "Team"])
    #expect(chats.first?.handles == ["+15551234567"])
    #expect(chats.map(\.unread) == [8, 9])  // their unread D came after my last message (R2)
    #expect(chats.map(\.isGroup) == [false, true])
    #expect(chats.map(\.photo?.path) == [nil, NSHomeDirectory() + "/Library/Messages/Attachments/gp.jpeg"])

    let rows = try await messages.messages(chat: 1)
    #expect(rows.map(\.text) == ["hello", "from attributedBody", ""])
    #expect(rows.map(\.reactions) == [["😂"], [], []])  // B's ❤️ was removed by the 3000 row
    #expect(rows.map(\.mine) == ["😂", nil, nil])  // the 😂 on A is mine
    #expect(rows[1].fromMe && rows[0].sender == "+15551234567")
    #expect(rows[2].attachments.map(\.url.path) == [photo.path])
    #expect(rows.map(\.replyTo) == [nil, nil, "A"])
    #expect(rows.map(\.receipt) == [nil, .read(Date(timeIntervalSinceReferenceDate: 9)), nil])  // only mine have one
    // Silenced notifications: quiet until they've been notified.
    func deliverQuietly(notified: Int) throws {
        #expect(sqlite3_open(path, &db) == SQLITE_OK)
        #expect(sqlite3_exec(db, "UPDATE message SET date_read = 0, was_delivered_quietly = 1, did_notify_recipient = \(notified) WHERE ROWID = 2", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)
    }
    try deliverQuietly(notified: 0)
    #expect(try await messages.messages(chat: 1)[1].receipt == .quiet)
    try deliverQuietly(notified: 1)
    #expect(try await messages.messages(chat: 1)[1].receipt == .delivered)
    // From a message on, the thread starts there, so later loads add to the end instead of sliding.
    #expect(try await messages.messages(chat: 1, from: 2).map(\.text) == ["from attributedBody", ""])

    let link = try #require(try await messages.messages(chat: 2).first?.link)
    #expect(link.title == "Cobalt" && link.site == "American Express")
    #expect(link.url.absoluteString == "https://americanexpress.com/x")
    #expect(link.image?.path == preview.path)  // the preview file isn't shown as an attachment of its own

    #expect(ContactBook.key("+1 (555) 123-4567") == ContactBook.key("5551234567"))

    #expect(try await messages.myReaction(on: rows[0], chat: chats[0]) == .confirmed("😂"))
    await #expect(throws: DBError.self) { try await messages.myReaction(on: rows[0], chat: chats[1]) }

    func write(_ sql: String) throws {
        var writer: OpaquePointer?
        try #require(sqlite3_open(path, &writer) == SQLITE_OK)
        defer { sqlite3_close(writer) }
        try #require(sqlite3_exec(writer, sql, nil, nil, nil) == SQLITE_OK)
    }
    try write("""
        INSERT INTO message (ROWID, guid, date, is_from_me, associated_message_type,
                             associated_message_guid, associated_message_emoji, is_sent, error) VALUES
          (11, 'R4', 11000, 1, 2006, 'bp:A', '🔥', 0, 0),
          (12, 'R5', 12000, 1, 2000, 'p:0/A', NULL, 0, 1),
          (13, 'R6', 13000, 0, 2001, 'p:0/A', NULL, 1, 0),
          (14, 'R7', 14000, 1, 2003, 'p:0/B', NULL, 1, 0);
        INSERT INTO chat_message_join SELECT 1, ROWID, date FROM message WHERE ROWID >= 11;
        """)
    #expect(try await messages.myReaction(on: rows[0], chat: chats[0]) == .sending)
    #expect(try await messages.messages(chat: 1).first?.mine == "😂")
    try write("UPDATE message SET is_sent = 1 WHERE ROWID = 11")
    #expect(try await messages.myReaction(on: rows[0], chat: chats[0]) == .confirmed("🔥"))
    #expect(try await messages.messages(chat: 1).first?.mine == "🔥")
    try write("""
        INSERT INTO message (ROWID, guid, date, is_from_me, associated_message_type, associated_message_guid, is_sent)
          VALUES (15, 'R8', 15000, 1, 3006, 'p:1/A', 1);
        INSERT INTO chat_message_join VALUES (1, 15, 15000);
        """)
    #expect(try await messages.myReaction(on: rows[0], chat: chats[0]) == .confirmed(nil))
    #expect(try await messages.messages(chat: 1).first?.mine == nil)

    // Messages reuses the same incoming row for Mark as Unread, even after my reply.
    let suite = "perch-read-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set([chats[0].guid: 8], forKey: "seen")
    let store = Store(chats: chats, readDefaults: defaults)
    #expect(!store.isUnread(chats[0]))
    try write("""
        UPDATE message SET is_read = 1 WHERE ROWID = 8;
        INSERT INTO message (ROWID, guid, date, is_from_me) VALUES (16, 'reply', 16000, 1);
        INSERT INTO chat_message_join VALUES (1, 16, 16000);
        """)
    store.refreshChats(try await messages.chats(), syncingReads: false)
    #expect(!store.isUnread(store.chats[0]))
    var visible = VisibleRead()
    let opened = visible.update(store.chats[0], markedUnread: false)
    #expect(!opened)
    try write("UPDATE message SET is_read = 0 WHERE ROWID = 8")
    store.refreshChats(try await messages.chats(), syncingReads: false)
    #expect(store.isUnread(store.chats[0]))
    let autoRead = visible.update(store.chats[0], markedUnread: false)
    #expect(!autoRead)

    // With sync on, even a read → unread cycle entirely between polls must show the ring.
    defaults.set([chats[0].guid: 8], forKey: "seen")
    let synced = Store(chats: chats, readDefaults: defaults)
    synced.refreshChats(chats, syncingReads: true)
    #expect(synced.isUnread(chats[0]))

    try write("""
        WITH RECURSIVE ids(n) AS (VALUES(3) UNION ALL SELECT n + 1 FROM ids WHERE n < 102)
        INSERT INTO chat (ROWID, guid) SELECT n, 'new-' || n FROM ids;
        INSERT INTO chat_message_join SELECT ROWID, 1, 20000 + ROWID FROM chat WHERE ROWID >= 3;
        """)
    let recent = try await messages.chats()
    #expect(recent.count == 100 && recent.last?.id == 3)
    let saved = try await messages.chats(including: [chats[1].guid, "new-5", "deleted"])
    #expect(saved.map(\.id) == recent.map(\.id) + [2])
}

/// A pending send stops showing once a matching row from me lands, and not before.
@Test func pendingSendSettlesWhenItsRowLands() {
    let sent = Date.now
    let text = Pending(id: -1, chatID: 1, text: "on it", file: nil, date: sent)
    let file = Pending(id: -2, chatID: 1, text: "", file: URL(filePath: "/tmp/a/IMG_1.heic"), date: sent)
    func row(_ text: String, fromMe: Bool = true, at date: Date = sent, file: String? = nil) -> Message {
        Message(id: 1, guid: "g", date: date, fromMe: fromMe, sender: nil, text: text,
                attachments: file.map { [Attachment(url: URL(filePath: $0), mime: "image/heic")] } ?? [])
    }
    #expect(text.landed(in: [row("on it", fromMe: false)]) == nil)
    #expect(text.landed(in: [row("on it", at: sent.addingTimeInterval(-60))]) == nil)  // an older identical message
    #expect(text.landed(in: [row("on it")]) != nil)
    #expect(file.landed(in: [row("on it")]) == nil)
    // Messages saves text with a link in it as several messages.
    let link = Pending(id: -3, chatID: 1, text: "look at\nhttps://example.com now", file: nil, date: sent)
    let rows = [row("before"), row("look at"), row("https://example.com"), row("now")]
    #expect(link.landed(in: rows) == rows[1] && link.landed(in: Array(rows.dropLast())) == nil)
    #expect(file.landed(in: [row("", file: "/Users/x/Library/Messages/Attachments/ab/IMG_1.heic")]) != nil)
}

/// The item is as wide as the stack, and the stack sits in the middle of the spread strip, so it opens out from its centre.
@Test func stripSpreadsFromTheStacksCentre() {
    for count in 1...(MenuBarSettings.limits.upperBound + 1) {
        let width = AvatarStrip.width(count)
        for spread in [false, true] {
            #expect(AvatarStrip.layout(count, spread: spread).allSatisfy { $0 >= 0 && $0 + AvatarStrip.size <= width })
        }
        let rest = AvatarStrip.layout(count, spread: false)
        #expect(abs(rest[0] - (width - rest[count - 1] - AvatarStrip.size)) <= 1)  // centred in the spread strip, to the half point
        #expect(abs(rest[count - 1] + AvatarStrip.size - rest[0] - AvatarStrip.stackWidth(count)) <= 1)  // fills the item, whose width is even
    }
}

/// Only a video in a capture folder made after recording started counts; old captures and screenshots don't.
@Test func picksUpOnlyANewCleanShotCapture() throws {
    let media = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: media) }
    func capture(_ folder: String, _ file: String) throws -> URL {
        let dir = media.appending(path: folder)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: file)
        try Data([0]).write(to: url)
        return url
    }
    _ = try capture("media_old", "CleanShot old.mp4")
    let since = Date.now
    #expect(Recorder.capture(in: media, since: since) == nil)
    let shot = try capture("media_new", "CleanShot shot.png")  // All-In-One can make a screenshot as well as a video
    let found = Recorder.capture(in: media, since: since)
    #expect(found?.resolvingSymlinksInPath() == shot.resolvingSymlinksInPath(), "found \(String(describing: found)) want \(shot)")
}

/// ⌘V takes copied files, and a bare picture as a PNG, but leaves text to the text field.
/// A cancelled CleanShot take leaves no file, only its windows going away.
@Test func cleanShotTakeEndsWhenItsWindowsGo() {
    #expect(!Recorder.cancelled(sawCleanShot: true, quiet: 2, ticks: 50))  // gone a moment: a file may still land
    #expect(Recorder.cancelled(sawCleanShot: true, quiet: 3, ticks: 50))
    #expect(!Recorder.cancelled(sawCleanShot: false, quiet: 19, ticks: 19))  // still opening
    #expect(Recorder.cancelled(sawCleanShot: false, quiet: 20, ticks: 20))
}

@Test func pastesFilesAndPicturesButNotText() throws {
    let pb = NSPasteboard(name: .init("perch-test-\(UUID().uuidString)"))
    defer { pb.releaseGlobally() }
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let image = NSImage(size: NSSize(width: 4, height: 4), flipped: false) { NSColor.red.setFill(); $0.fill(); return true }
    let file = dir.appending(path: "photo.png")
    try NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: file)

    Clipboard.copy([file], to: pb)  // Perch's Copy: the file, and the picture for apps that want one
    #expect(Clipboard.pastedFiles(from: pb)?.map(\.lastPathComponent) == ["photo.png"])
    #expect(pb.data(forType: .png) != nil)

    pb.clearContents()
    pb.writeObjects([image])  // a screenshot copied to the clipboard
    #expect(Clipboard.pastedFiles(from: pb)?.map(\.pathExtension) == ["png"])

    pb.clearContents()
    pb.setString("hello", forType: .string)
    #expect(Clipboard.pastedFiles(from: pb) == nil)
}

/// A quiet voice note comes back with its loudest moment just under full scale, under the same name.
@Test func voiceNotesComeUpToANormalLevel() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let quiet = dir.appending(path: "Voice note.m4a")
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100)!
    tone.frameLength = 44_100
    for i in 0..<44_100 { tone.floatChannelData![0][i] = 0.03 * sin(Float(i) * 2 * .pi * 220 / 44_100) }  // peaks at -30 dBFS
    do {
        let file = try AVAudioFile(forWriting: quiet, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100,
                                                                 AVNumberOfChannelsKey: 1])
        try file.write(from: tone)
    }

    let loud = await Recorder.louder(quiet)
    #expect(loud.lastPathComponent == "Voice note.m4a" && loud != quiet)
    let read = try AVAudioFile(forReading: loud)
    let buffer = AVAudioPCMBuffer(pcmFormat: read.processingFormat, frameCapacity: AVAudioFrameCount(read.length))!
    try read.read(into: buffer)
    let peak = (0..<Int(buffer.frameLength)).map { abs(buffer.floatChannelData![0][$0]) }.max() ?? 0
    #expect(peak > 0.7 && peak <= 1, "peak \(peak)")
}

/// The tapback picker's recent row is Messages' own: emoji only, newest first, in the tone platform-imessage sends,
/// without the six that already have a row (👍🏽 comes out as 👍, which does).
@Test func recentEmojiMatchMessagesRow() {
    let order = ["emoji:🥀", "emoji:👨🏿‍❤️‍💋‍👨🏿", "sticker:B7576BAE", "emoji:😭", "emoji:❤️", "emoji:👍🏽", "emoji:🥀"]
    #expect(HiddenMessages.recentEmoji(order) == ["🥀", "👨‍❤️‍💋‍👨", "😭"])
}

/// A voice note's bars follow its loudness over time: a loud second, then a quiet one.
@Test func waveformFollowsLoudness() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "note.caf")
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88_200)!
    tone.frameLength = 88_200
    for i in 0..<88_200 { tone.floatChannelData![0][i] = (i < 44_100 ? 0.5 : 0.05) * sin(Float(i) * 2 * .pi * 220 / 44_100) }
    do { try AVAudioFile(forWriting: url, settings: format.settings).write(from: tone) }

    let bars = waveform(url)
    #expect(bars.count == 28)
    #expect(bars.prefix(13).allSatisfy { $0 > 0.9 } && bars.suffix(13).allSatisfy { $0 < 0.2 }, "\(bars)")
}

@Test func releaseTagsCompareAsVersions() {
    #expect(Updater.isNewer("v1.10", than: "1.9"))
    #expect(Updater.isNewer("v1.4.1", than: "1.4"))
    #expect(!Updater.isNewer("v1.4", than: "1.4"))
    #expect(!Updater.isNewer("v1.3", than: "1.4"))
}

@Test func updateTurnedDownWaitsForTheNextRelease() {
    #expect(Updater.installsItself("v1.5", over: "1.4", declined: nil))
    #expect(!Updater.installsItself("v1.5", over: "1.4", declined: "v1.5"))
    #expect(Updater.installsItself("v1.6", over: "1.4", declined: "v1.5"))
}

/// Runs `body` against a chat.db holding one chat with these rows: rowid, text, attributed text, sent, edited, service, history.
private func withThread(_ rows: [(id: Int, text: String?, attributed: String?, date: Date, edited: Date?, service: String, edits: Int)],
                        _ body: (MessagesDB) async throws -> Void) async throws {
    let path = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).db").path
    defer { try? FileManager.default.removeItem(atPath: path) }
    var db: OpaquePointer?
    sqlite3_open(path, &db)
    func hex(_ data: Data) -> String { "X'" + data.map { String(format: "%02x", $0) }.joined() + "'" }
    func stamp(_ date: Date?) -> Int64 { date.map { Int64($0.timeIntervalSinceReferenceDate * 1e9) } ?? 0 }
    var sql = """
        CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT);
        CREATE TABLE message (ROWID INTEGER PRIMARY KEY, guid TEXT, text TEXT, attributedBody BLOB, handle_id INTEGER, date INTEGER,
          is_from_me INTEGER DEFAULT 1, item_type INTEGER DEFAULT 0, associated_message_type INTEGER DEFAULT 0,
          associated_message_guid TEXT, associated_message_emoji TEXT, thread_originator_guid TEXT, balloon_bundle_id TEXT,
          payload_data BLOB, is_sent INTEGER DEFAULT 1, is_delivered INTEGER DEFAULT 1, date_read INTEGER DEFAULT 0,
          error INTEGER DEFAULT 0, date_edited INTEGER, service TEXT, message_summary_info BLOB,
          was_delivered_quietly INTEGER DEFAULT 0, did_notify_recipient INTEGER DEFAULT 0);
        CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER, message_date INTEGER);
        CREATE TABLE attachment (ROWID INTEGER PRIMARY KEY, filename TEXT, mime_type TEXT, guid TEXT);
        CREATE TABLE message_attachment_join (message_id INTEGER, attachment_id INTEGER);
        """
    for row in rows {
        let text = row.text.map { "'\($0)'" } ?? "NULL"
        let attributed = row.attributed.map { hex(NSArchiver.archivedData(withRootObject: NSAttributedString(string: $0))) } ?? "NULL"
        let history = row.edits == 0 ? "NULL" : hex(try PropertyListSerialization.data(
            fromPropertyList: ["ec": ["0": Array(repeating: ["d": 1], count: row.edits + 1)]], format: .binary, options: 0))
        sql += """
            INSERT INTO message (ROWID, guid, text, attributedBody, handle_id, date, date_edited, service, message_summary_info)
              VALUES (\(row.id), 'g\(row.id)', \(text), \(attributed), 0, \(stamp(row.date)), \(stamp(row.edited)), '\(row.service)', \(history));
            INSERT INTO chat_message_join VALUES (1, \(row.id), \(stamp(row.date)));
            """
    }
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
    try await body(MessagesDB(path: path))
}

@Test func editsShowTheirNewWordsAndFollowMessagesRules() async throws {
    let now = Date.now
    try await withThread([
        (1, "old words", "new words", now - 60, now - 30, "iMessage", 1),
        (2, "five times", "five times", now - 50, now - 20, "iMessage", 5),
        (3, "a text message", nil, now - 40, nil, "SMS", 0),
        (4, "fresh", nil, now - 30, nil, "iMessage", 0),
        (5, "long ago", nil, now - 16 * 60, nil, "iMessage", 0),
    ]) { db in
        let thread = Dictionary(uniqueKeysWithValues: try await db.messages(chat: 1).map { ($0.id, $0) })
        #expect(thread[1]?.text == "new words" && thread[1]?.edited == true && thread[1]?.canEdit() == true)
        #expect(thread[2]?.canEdit() == false)  // Messages stops at five
        #expect(thread[3]?.canEdit() == false)  // green bubbles can't be edited
        #expect(thread[4]?.edited == false && thread[4]?.canEdit() == true)
        #expect(thread[5]?.canEdit() == false)  // past 15 minutes
    }
}

@Test func anEditCountsOnlyOnceTheOriginalChanged() async throws {
    let started = Date.now
    let original = Message(id: 1, guid: "g1", date: started - 60, fromMe: true, sender: nil, text: "teh plan")
    func result(_ rows: [(id: Int, text: String?, attributed: String?, date: Date, edited: Date?, service: String, edits: Int)]) async throws -> MessagesDB.EditResult {
        var out = MessagesDB.EditResult.waiting
        try await withThread(rows) { out = try await $0.result(of: "the plan", editing: original, in: 1, since: started) }
        return out
    }
    let before = (1, Optional("teh plan"), String?.none, started - 60, Date?.none, "iMessage", 0)
    #expect(try await result([before]) == .waiting)
    #expect(try await result([(1, "teh plan", "the plan", started - 60, started + 1, "iMessage", 1)]) == .saved)
    #expect(try await result([before, (2, "the plan", nil, started + 1, nil, "iMessage", 0)]) == .sentAsNew)
    // An older edit, or an older message with the same words, proves nothing.
    #expect(try await result([(1, "teh plan", "teh plan", started - 60, started - 30, "iMessage", 1)]) == .waiting)
    #expect(try await result([before, (2, "the plan", nil, started - 20, nil, "iMessage", 0)]) == .waiting)
}

@Test func editingBorrowsTheMessageBoxAndGivesItBack() {
    let chat = Chat(id: 1, guid: "any;-;Theo", identifier: "Theo", groupName: nil, handles: ["Theo"])
    let store = Store(chats: [chat], menuBar: MenuBarSettings())
    var message = Message(id: 1, guid: "g1", date: .now, fromMe: true, sender: nil, text: "teh plan")
    store.startEditing(message, in: chat)
    #expect(store.editing[1] == nil && store.sendErrors[1] != nil)  // not one Messages would take

    message.takesEdits = true
    store.textDrafts[1] = "half a thought"
    store.startEditing(message, in: chat)
    #expect(store.textDrafts[1] == "teh plan" && store.sendErrors[1] == nil)
    store.stopEditing(in: chat)
    #expect(store.textDrafts[1] == "half a thought" && store.editing[1] == nil)

    store.startEditing(message, in: chat)
    #expect(store.saveEdit(in: chat) == nil)  // unchanged, so Messages isn't bothered
    #expect(store.textDrafts[1] == "half a thought" && store.savingEdits.isEmpty)
}

/// Undo Send empties a message's row and leaves it in chat.db, sometimes with its old words.
@Test func unsentMessagesAreGoneOnlyWhenMessagesSaysSo() async throws {
    let now = Date.now
    try await withThread([(1, "oops", nil, now - 30, nil, "iMessage", 0), (2, "kept", nil, now - 20, nil, "iMessage", 0),
                          (3, "a text", nil, now - 10, nil, "SMS", 0), (4, "older", nil, now - 3 * 60, nil, "iMessage", 0)]) { db in
        let before = try await db.messages(chat: 1)
        let oops = try #require(before.first { $0.id == 1 })
        #expect(oops.canUndo() && before.first { $0.id == 3 }?.canUndo() == false && before.first { $0.id == 4 }?.canUndo() == false)
        #expect(try await !db.isUnsent(oops))
        var handle: OpaquePointer?
        sqlite3_open(await db.file, &handle)
        let summary = try PropertyListSerialization.data(fromPropertyList: ["rp": [0]], format: .binary, options: 0).map { String(format: "%02x", $0) }.joined()
        #expect(sqlite3_exec(handle, "UPDATE message SET message_summary_info = X'\(summary)', date_edited = 5 WHERE ROWID = 1", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)
        #expect(try await db.isUnsent(oops))
        #expect(try await db.messages(chat: 1).map(\.id).contains(1) == false)
    }
}
