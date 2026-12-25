import Foundation

/// What the reader shows of a parsed message, computed once per message (not on every redraw): the HTML for the web view (inline images as
/// `data:` URIs, plain text escaped), the first invite, whether the HTML loads remote content, and the attachments shown as chips.
public struct RenderedMessage: Sendable {
    public let html: String
    /// The invite / reply / cancellation carried in a text/calendar part, with its iTIP method ("PUBLISH" when none).
    public let invite: (event: CalendarEvent, method: String)?
    /// Every text/calendar part with its iTIP method, so the app can act on REPLY/CANCEL without parsing again.
    public let calendarParts: [(ics: String, method: String?)]
    public let hasRemoteContent: Bool
    /// Only the sender's own words, the quoted history (and a repeat of the invitation card) folded; nil: nothing to fold.
    public let clean: CleanCopy?
    /// Real attachments (`ParsedMessage.files`).
    public let files: [Attachment]
    /// Attachments a text-first fetch left out, shown as chips that load when clicked (`ParsedMessage.pendingFiles`).
    public let pendingFiles: [AttachmentInfo]

    public init(_ m: ParsedMessage, labels: CleanCopy.Labels = CleanCopy.Labels()) {
        html = m.htmlBody.map { HTMLText.linkify(InlineImages.resolve($0, attachments: m.attachments)) } ?? HTMLText.fromPlain(m.textBody ?? "")
        let reads = m.calendarParts.map { (ics: $0, read: ICalendarReader.read($0)) }
        calendarParts = reads.map { ($0.ics, $0.read.method) }
        invite = reads.lazy.compactMap { p in
            (p.read.events.first { $0.recurrenceID == nil } ?? p.read.events.first).map { ($0, p.read.method ?? "PUBLISH") }
        }.first
        clean = CleanCopy.make(html, subject: m.subject, inviteTitle: invite?.event.summary, labels: labels)
        hasRemoteContent = Self.hasRemoteContent(m)
        files = m.files
        pendingFiles = m.pendingFiles
    }

    static func hasRemoteContent(_ m: ParsedMessage) -> Bool {
        guard let html = m.htmlBody?.lowercased() else { return false }
        return html.contains("src=\"http") || html.contains("src='http") || html.contains("url(http") || html.contains("background=\"http")
    }
}

public extension RenderedMessage {
    /// What the web view shows: the clean copy (quoted text folded or unfolded), or the mail as is.
    func shown(quoted: Bool) -> String { clean.map { quoted ? $0.unfolded : $0.folded } ?? html }

    /// Only the reader's own about: page loads in place: a mail's meta refresh to a data: page would drop its CSP and load blocked images.
    static func loadsInPlace(_ url: URL) -> Bool { url.scheme?.lowercased() == "about" }
}
