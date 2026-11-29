import Foundation

/// What the reader shows of a parsed message, computed once per message (not on every redraw):
/// the HTML for the web view (inline images as `data:` URIs, plain text escaped), the first invite,
/// whether the HTML loads remote content, and the attachments shown as chips.
public struct RenderedMessage: Sendable {
    public let html: String
    /// The invite / reply / cancellation carried in a text/calendar part, with its iTIP method ("PUBLISH" when none).
    public let invite: (event: CalendarEvent, method: String)?
    public let hasRemoteContent: Bool
    /// Real attachments: everything except inline parts referenced by Content-ID.
    public let files: [Attachment]

    public init(_ m: ParsedMessage) {
        html = m.htmlBody.map { InlineImages.resolve($0, attachments: m.attachments) } ?? HTMLText.fromPlain(m.textBody ?? "")
        invite = Self.invite(in: m)
        hasRemoteContent = Self.hasRemoteContent(m)
        files = m.attachments.filter { !$0.isInline || $0.contentID == nil }
    }

    static func hasRemoteContent(_ m: ParsedMessage) -> Bool {
        guard let html = m.htmlBody?.lowercased() else { return false }
        return html.contains("src=\"http") || html.contains("src='http") || html.contains("url(http") || html.contains("background=\"http")
    }

    static func invite(in m: ParsedMessage) -> (event: CalendarEvent, method: String)? {
        for part in m.calendarParts {
            let r = ICalendarReader.read(part)
            if let e = r.events.first(where: { $0.recurrenceID == nil }) ?? r.events.first {
                return (e, r.method ?? "PUBLISH")
            }
        }
        return nil
    }
}
