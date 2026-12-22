import AppKit
import Contacts
import ImageIO

/// Resolves iMessage handles (phone numbers, emails) to Contacts names and photos.
@Observable final class ContactBook {
    struct Entry: Sendable {
        let name: String
        let shortName: String
        let photo: Data?
        /// The number or email this entry is under, as Contacts has it.
        var handle = ""
    }

    private var entries: [String: Entry] = [:]
    private(set) var me: Entry?
    @ObservationIgnored private var photos: [String: NSImage] = [:]
    @ObservationIgnored private var authorized = false
    @ObservationIgnored private var load: Task<Void, Never>?
    private(set) var failed = false
    private let canRead: () -> Bool
    private let fetch: () async throws -> ([String: Entry], Entry?)

    init(canRead: @escaping () -> Bool = { CNContactStore.authorizationStatus(for: .contacts) == .authorized },
         fetch: @escaping () async throws -> ([String: Entry], Entry?) = ContactBook.fetchAll) {
        self.canRead = canRead
        self.fetch = fetch
    }

    /// The menu bar stays alive after setup closes. Only fetch on a grant, a change or a manual reload.
    @discardableResult
    func refresh(force: Bool = false, retryDelays: [Duration] = [.milliseconds(400), .seconds(2)]) -> Task<Void, Never>? {
        let allowed = canRead()
        guard authorized != allowed || (allowed && force) else { return nil }
        authorized = allowed
        load?.cancel()
        failed = false
        guard allowed else {
            photos.removeAll()
            entries = [:]
            me = nil
            return nil
        }

        load = Task {
            // A new grant can arrive before the address book is ready.
            for (attempt, delay) in ([Duration.zero] + retryDelays).enumerated() {
                if delay > .zero { try? await Task.sleep(for: delay) }
                guard !Task.isCancelled else { return }
                let result = try? await fetch()
                guard !Task.isCancelled else { return }
                guard canRead() else {
                    refresh()
                    return
                }
                guard let (people, owner) = result else { continue }
                if people.isEmpty && attempt < retryDelays.count { continue }
                photos.removeAll()
                entries = people
                me = owner
                return
            }
            failed = true
        }
        return load
    }

    func name(_ handle: String) -> String { entries[Self.key(handle)]?.name ?? handle }
    func shortName(_ handle: String) -> String { entries[Self.key(handle)]?.shortName ?? handle }

    /// People to write to whose name, number or email has `text`, names starting with it first.
    func recipients(matching text: String) -> [Recipient] {
        let digits = text.filter(\.isNumber)
        let found = entries.values.filter { person in
            !person.handle.isEmpty && (person.name.localizedCaseInsensitiveContains(text) || person.handle.localizedCaseInsensitiveContains(text)
                || digits.count >= 3 && person.handle.filter(\.isNumber).contains(digits))
        }
        func starts(_ name: String) -> Bool { name.range(of: text, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil }
        return found.sorted { (starts($0.name) ? 0 : 1, $0.name, $0.handle) < (starts($1.name) ? 0 : 1, $1.name, $1.handle) }
            .map { Recipient(name: $0.name, handle: $0.handle) }
    }

    func photo(_ handle: String) -> NSImage? { image(Self.key(handle), entries[Self.key(handle)]) }
    var myPhoto: NSImage? { image("me", me) }

    private func image(_ key: String, _ entry: Entry?) -> NSImage? {
        if let cached = photos[key] { return cached }
        guard let data = entry?.photo, let image = NSImage(data: data) else { return nil }
        photos[key] = image
        return image
    }

    /// Emails compare case-insensitively; phones by their last 10 digits, which ignores formatting and country code.
    nonisolated static func key(_ handle: String) -> String {
        handle.contains("@") ? handle.lowercased() : String(handle.filter(\.isNumber).suffix(10))
    }

    /// `data` at the size avatars draw. Contacts' own pictures run to 60 KB each, and this keeps one for everyone.
    nonisolated static func avatarSized(_ data: Data) -> Data {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 96,
                       kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary
        let out = NSMutableData()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return data }
        let clear = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[kCGImagePropertyHasAlpha] as? Bool == true
        guard let to = CGImageDestinationCreateWithData(out, (clear ? "public.png" : "public.jpeg") as CFString, 1, nil) else { return data }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(to) && out.length < data.count ? out as Data : data
    }

    @concurrent static func fetchAll() async throws -> ([String: Entry], Entry?) {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactThumbnailImageDataKey as CNKeyDescriptor,
        ]
        func entry(_ c: CNContact) -> Entry {
            let name = CNContactFormatter.string(from: c, style: .fullName) ?? ""
            return Entry(name: name, shortName: c.givenName.isEmpty ? name : c.givenName, photo: c.thumbnailImageData.map(avatarSized))
        }
        var out: [String: Entry] = [:]
        try store.enumerateContacts(with: CNContactFetchRequest(keysToFetch: keys)) { c, _ in
            guard !c.phoneNumbers.isEmpty || !c.emailAddresses.isEmpty else { return }
            autoreleasepool {
                let e = entry(c)
                guard !e.name.isEmpty else { return }
                for handle in c.phoneNumbers.map(\.value.stringValue) + c.emailAddresses.map({ $0.value as String }) {
                    var entry = e
                    entry.handle = handle
                    out[key(handle)] = entry
                }
            }
        }
        return (out, (try? store.unifiedMeContactWithKeys(toFetch: keys)).map(entry))
    }
}
