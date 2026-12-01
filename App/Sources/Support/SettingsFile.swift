import Foundation
import SlyyMailKit
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif

extension UTType {
    /// `.slyysettings` (backlog #200), declared in project.yml as an exported type and a document type of both apps.
    static let slyySettings = UTType(exportedAs: "ai.slyy.mailr.settings")
}

/// A settings file waiting in the import sheet.
struct SettingsImportRequest: Identifiable {
    let id = UUID()
    let transfer: SettingsTransfer
    /// Where it came from, to offer moving it to the Trash after the import (it holds passwords). nil: none.
    let url: URL?
}

/// Reading, writing and discarding `.slyysettings` files.
enum SettingsFile {
    static func isSettingsFile(_ url: URL) -> Bool {
        url.isFileURL && url.pathExtension.lowercased() == SettingsTransfer.fileExtension
    }

    /// Reads and checks a file (security-scoped when it came from a picker or another app).
    static func read(_ url: URL) throws -> SettingsTransfer {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        guard size <= SettingsTransfer.maxSize else { throw SettingsTransfer.FileError.tooLarge(size) }
        return try SettingsTransfer.decode(Data(contentsOf: url))
    }

    /// Writes the file readable by its owner only (0600): v1 holds the passwords in clear text.
    static func write(_ transfer: SettingsTransfer, to url: URL) throws {
        let data = try transfer.encoded()
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        guard fm.createFile(atPath: url.path, contents: data, attributes: attributes) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// After the import: the Mac moves the file to the Trash; iOS deletes it (an opened file is a copy in the app's
    /// Inbox folder, a picked one the user's file).
    static func discard(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        #if os(macOS)
        try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        #else
        try FileManager.default.removeItem(at: url)
        #endif
    }

    /// "Slyy Mailr settings 2026-12-01 (contains passwords).slyysettings"
    static func defaultName(date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let day = f.string(from: date)
        return String(localized: "Slyy Mailr settings \(day) (contains passwords)") + "." + SettingsTransfer.fileExtension
    }

    /// Why a file can't be imported, in plain words.
    static func explain(_ error: Error) -> String {
        switch error {
        case SettingsTransfer.FileError.notSettingsFile:
            return String(localized: "This is not a Slyy Mailr settings file.")
        case SettingsTransfer.FileError.newerVersion:
            return String(localized: "This file is from a newer Slyy Mailr. Update Mailr, then open it again.")
        case SettingsTransfer.FileError.tooLarge:
            return String(localized: "This file is too large for a Slyy Mailr settings file.")
        case SettingsTransfer.FileError.damaged:
            return String(localized: "This settings file is damaged and cannot be read. Export it again on the other device.")
        default:
            return String(localized: "The settings file could not be read: \(error.userText)")
        }
    }

    #if os(macOS)
    /// Mac: asks where to save (Downloads first) and writes the file; nil when cancelled.
    @MainActor
    static func saveWithPanel(_ transfer: SettingsTransfer) throws -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.slyySettings]
        panel.nameFieldStringValue = defaultName()
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        try write(transfer, to: url)
        return url
    }
    #endif
}

/// Short plain lines about a settings file (export sheet and import preview).
enum TransferText {
    /// "Conversation view, text size 115 %, send after 10 s, …"
    static func preferences(_ p: SettingsTransfer.Preferences) -> String {
        var parts: [String] = []
        if let t = p.threaded { parts.append(t ? String(localized: "conversation view") : String(localized: "single messages")) }
        if let z = p.bodyZoom, z.isFinite { parts.append(String(localized: "text size") + " \(Int((z * 100).rounded())) %") }
        if let d = p.sendDelay { parts.append(d == 0 ? String(localized: "send at once") : String(localized: "send after \(d) s")) }
        if let b = p.blueReplies { parts.append(b ? String(localized: "my text in colour") : String(localized: "my text in black")) }
        if let a = p.autoSave { parts.append(a ? String(localized: "auto-save") : String(localized: "no auto-save")) }
        if let n = p.notifyNewMail { parts.append(n ? String(localized: "new-mail notifications") : String(localized: "no new-mail notifications")) }
        let line = parts.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    /// "312 recent recipients, 4 image senders, 2 not-junk senders"
    static func lists(_ l: SettingsTransfer.LocalLists) -> String {
        String(localized: "\(l.recentRecipients.count) recent recipients, \(l.imageSenders.count) image senders, \(l.notJunkSenders.count) not-junk senders")
    }
}
