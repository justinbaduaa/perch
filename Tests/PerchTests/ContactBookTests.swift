import AppKit
import Testing
@testable import Perch

@Test func contactsLoadAfterSetupClosesAndRecoverFromAnEmptyFirstRead() async {
    var granted = false
    var attempts = 0
    let person = ContactBook.Entry(name: "Sam Lee", shortName: "Sam", photo: nil)
    let book = ContactBook(canRead: { granted }) {
        attempts += 1
        if attempts == 1 { throw CocoaError(.fileReadNoPermission) }
        if attempts == 2 { return ([:], nil) }
        return (["sam@example.test": person], person)
    }

    #expect(book.refresh() == nil)
    granted = true
    await book.refresh(retryDelays: [.zero, .zero])?.value
    #expect(book.shortName("SAM@example.test") == "Sam")
    #expect(book.me?.name == "Sam Lee")
    #expect(book.refresh() == nil)
    #expect(attempts == 3)

    granted = false
    book.refresh()
    #expect(book.name("sam@example.test") == "sam@example.test")
    #expect(book.me == nil)
}

@Test func contactChangesReplaceCachedPhotosAndPreserveNamesOnFailure() async throws {
    let data = try #require(NSImage(systemSymbolName: "person", accessibilityDescription: nil)?.tiffRepresentation)
    var person = ContactBook.Entry(name: "Sam", shortName: "Sam", photo: data)
    var fails = false
    let book = ContactBook(canRead: { true }) {
        if fails { throw CocoaError(.fileReadUnknown) }
        return (["12345": person], person)
    }
    await book.refresh()?.value
    #expect(book.photo("12345") != nil)
    #expect(book.myPhoto != nil)
    fails = true
    await book.refresh(force: true, retryDelays: [])?.value
    #expect(book.failed && book.name("12345") == "Sam")
    fails = false
    person = ContactBook.Entry(name: "Alex", shortName: "Alex", photo: nil)
    await book.refresh(force: true)?.value
    #expect(!book.failed && book.name("12345") == "Alex")
    #expect(book.photo("12345") == nil && book.myPhoto == nil)
}

@Test func contactPicturesShrinkToAvatarsAndStaySeeThrough() throws {
    let big = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 320, pixelsHigh: 320, bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    for x in 100..<220 { for y in 100..<220 { big.setColor(NSColor(red: CGFloat(x * y % 255) / 255, green: 0.5, blue: 0.2, alpha: 1), atX: x, y: y) } }
    let data = try #require(big.representation(using: .png, properties: [:]))
    let small = ContactBook.avatarSized(data), image = try #require(NSBitmapImageRep(data: small))
    #expect(small.count < data.count && image.pixelsWide == 96)
    #expect(image.colorAt(x: 1, y: 1)?.alphaComponent == 0)
    #expect(ContactBook.avatarSized(Data([1, 2, 3])) == Data([1, 2, 3]))  // not a picture, so left alone
}
