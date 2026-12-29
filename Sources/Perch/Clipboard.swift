import AppKit
import UniformTypeIdentifiers

/// Copying attachments out of the thread, and pasting files and pictures into the message box.
enum Clipboard {
    /// Copies files the way Finder does, with the picture itself alongside each image, so apps that take only
    /// pictures (a browser, Figma) can paste them too.
    static func copy(_ files: [URL], to pb: NSPasteboard = .general) {
        let items = files.map { url in
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
               let png = NSImage(contentsOf: url).flatMap(pngData) {
                item.setData(png, forType: .png)
            }
            return item
        }
        pb.clearContents()
        pb.writeObjects(items)
    }

    /// Files to put in the message box from the clipboard: files copied in Finder or Perch, or a bare picture.
    /// Nil when the clipboard holds text, which the text field pastes as usual.
    static func pastedFiles(from pb: NSPasteboard = .general) -> [URL]? {
        let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !files.isEmpty { return files }
        guard pb.string(forType: .string) == nil else { return nil }
        return picture(from: pb).map { [$0] }
    }

    /// A picture on a pasteboard (a screenshot, Copy Image in a browser, one dragged off a page), saved as a PNG.
    static func picture(from pb: NSPasteboard) -> URL? {
        guard let png = NSImage(pasteboard: pb).flatMap(pngData) else { return nil }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = dir.appending(path: "Image.png")
        guard (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
              (try? png.write(to: url)) != nil else { return nil }
        return url
    }

    /// From its pixels: by way of a TIFF, a photo's 50 MB were in memory three times over. A drawing, or a picture in
    /// several sizes, still goes that way.
    private static func pngData(_ image: NSImage) -> Data? {
        let bitmap: NSBitmapImageRep?
        if image.representations.count == 1, let only = image.representations[0] as? NSBitmapImageRep, let pixels = only.cgImage {
            bitmap = NSBitmapImageRep(cgImage: pixels)
            bitmap?.size = only.size  // its resolution
        } else {
            bitmap = image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
        }
        return bitmap?.representation(using: .png, properties: [:])
    }
}
