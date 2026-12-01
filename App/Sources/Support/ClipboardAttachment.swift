import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Images and files that come into the writer by ⌘V or drag and drop, not by the attach button:
/// a screenshot copied to the clipboard (⌃⇧⌘4), an image copied in Preview, Safari or Slack, an image dragged
/// from a browser. The text editors are plain text and take none of these themselves.
enum ClipboardAttachment {
    /// What ⌘V in the mail text does with what is on the clipboard.
    enum Kind: Equatable {
        /// Files copied in the Finder (with their name as text and their icon as image): the files are attached.
        case files
        /// Image data without text (or only with the image's web address, as browsers copy it): attached as an image.
        case image
        /// Anything with text (also text with a picture of it, as Word and Pages copy): pasted as text, as before.
        case text
    }

    static func kind(of types: [String]) -> Kind {
        let utis = types.compactMap { UTType($0) }
        if utis.contains(where: { $0.conforms(to: .fileURL) }) { return .files }
        guard pick(types) != nil else { return .text }
        // "Copy Image" in a browser also puts the image's address on the clipboard, as text: the image wins.
        let web = utis.contains { $0.conforms(to: .url) }
        return utis.contains(where: { $0.conforms(to: .plainText) }) && !web ? .text : .image
    }

    /// The image type to take from what is offered, and whether it is converted to PNG first.
    /// PNG, JPEG and GIF are sent as they are (a photo as PNG would be several times larger, a GIF would stop moving);
    /// TIFF (Preview, Safari and screenshots on the Mac), HEIC and other image types become PNG.
    static func pick(_ types: [String]) -> (type: String, convert: Bool)? {
        for keep in [UTType.png, .jpeg, .gif] {
            if let t = types.first(where: { UTType($0) == keep }) { return (t, false) }
        }
        if let t = types.first(where: { UTType($0)?.conforms(to: .image) == true }) { return (t, true) }
        return nil
    }

    /// "Pasted image 1.png", "Pasted image 2.png", …: the first number not taken by an attachment of the mail.
    /// A name the source suggests (a dragged image's file name) is kept, with the extension of the data sent.
    static func filename(base: String, suggested: String? = nil, ext: String, existing: [String]) -> String {
        if let s = suggested.map({ ($0 as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines) }), !s.isEmpty {
            return "\(s).\(ext)"
        }
        var n = 1
        while existing.contains("\(base) \(n).\(ext)") { n += 1 }
        return "\(base) \(n).\(ext)"
    }

    /// The image data to attach, of the type `pick` chose: converted to PNG when `convert` says so; nil if it can't be
    /// read as an image. Converting a large TIFF takes a moment: call it off the main thread.
    static func image(_ data: Data, type: String, convert: Bool) -> (data: Data, type: UTType)? {
        guard convert else { return (data, UTType(type) ?? .png) }
        #if os(macOS)
        guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else { return nil }
        #else
        guard let png = UIImage(data: data)?.pngData() else { return nil }
        #endif
        return (png, .png)
    }

    static func fileExtension(_ type: UTType) -> String {
        type == .jpeg ? "jpg" : type.preferredFilenameExtension ?? "png"
    }
}
