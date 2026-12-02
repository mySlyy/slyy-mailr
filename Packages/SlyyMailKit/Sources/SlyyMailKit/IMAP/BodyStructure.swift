import Foundation

/// One node of an IMAP BODYSTRUCTURE (RFC 3501 7.4.2): the shape of a message without its content,
/// so the reader can fetch the text parts first and the attachments only when asked.
public struct BodyStructure: Sendable, Equatable {
    /// IMAP section of this part ("1", "1.2"); "" for a multipart message root.
    public var section: String
    /// Lowercased MIME type, e.g. "text/plain", "multipart/alternative".
    public var type: String
    /// Content-Type parameters, keys lowercased, values as the server sent them (RFC 2231 / encoded words not decoded).
    public var params: [String: String]
    public var id: String?
    /// Lowercased Content-Transfer-Encoding ("base64", "quoted-printable", "7bit" …).
    public var encoding: String?
    /// Encoded size in bytes (0 for multiparts).
    public var size: Int
    /// Lowercased disposition ("inline", "attachment") and its parameters.
    public var disposition: String?
    public var dispositionParams: [String: String]
    /// message/rfc822: the attached mail's subject from its envelope.
    public var subject: String?
    /// Parts of a multipart (an attached message/rfc822 is a leaf here).
    public var children: [BodyStructure]

    public var isMultipart: Bool { type.hasPrefix("multipart/") }
    public var leaves: [BodyStructure] { isMultipart ? children.flatMap(\.leaves) : [self] }

    /// Parses the value after `BODYSTRUCTURE`; nil for anything unexpected (the caller then fetches the whole message).
    public static func parse(_ value: IMAPValue) -> BodyStructure? {
        node(value, section: "", depth: 0)
    }

    private static func node(_ value: IMAPValue, section: String, depth: Int) -> BodyStructure? {
        guard depth < 20, let items = value.list, !items.isEmpty else { return nil }
        if items[0].list != nil {
            // body-type-mpart: 1*body SP media-subtype [SP body-ext-mpart (params, disposition, …)]
            var children: [BodyStructure] = []
            var k = 0
            while k < items.count, items[k].list != nil {
                let s = section.isEmpty ? "\(k + 1)" : "\(section).\(k + 1)"
                guard let child = node(items[k], section: s, depth: depth + 1) else { return nil }
                children.append(child)
                k += 1
            }
            guard k < items.count, let subtype = items[k].text, !subtype.isEmpty else { return nil }
            let (d, dp) = k + 2 < items.count ? disposition(items[k + 2]) : (nil, [:])
            return BodyStructure(section: section, type: "multipart/" + subtype.lowercased(), params: k + 1 < items.count ? pairs(items[k + 1]) : [:],
                                 id: nil, encoding: nil, size: 0, disposition: d, dispositionParams: dp, subject: nil, children: children)
        }
        // body-type-1part: type subtype params id description encoding size [type-specific] [md5 disposition …]
        guard items.count >= 7, let t = items[0].text, let st = items[1].text, let size = items[6].int else { return nil }
        let type = "\(t)/\(st)".lowercased()
        var md5 = 7
        var subject: String?
        if type == "message/rfc822", items.count >= 10 {
            // envelope body lines
            subject = items[7].list.flatMap { $0.count > 1 ? $0[1].text : nil }
            md5 = 10
        } else if t.lowercased() == "text" {
            md5 = 8 // lines
        }
        let (d, dp) = md5 + 1 < items.count ? disposition(items[md5 + 1]) : (nil, [:])
        return BodyStructure(section: section.isEmpty ? "1" : section, type: type, params: pairs(items[2]), id: items[3].text,
                             encoding: items[5].text?.lowercased(), size: size, disposition: d, dispositionParams: dp, subject: subject, children: [])
    }

    private static func pairs(_ value: IMAPValue) -> [String: String] {
        guard let l = value.list else { return [:] }
        var out: [String: String] = [:]
        var k = 0
        while k + 1 < l.count {
            if let key = l[k].text?.lowercased(), let v = l[k + 1].text { out[key] = v }
            k += 2
        }
        return out
    }

    private static func disposition(_ value: IMAPValue) -> (String?, [String: String]) {
        guard let l = value.list, let d = l.first?.text else { return (nil, [:]) }
        return (d.lowercased(), l.count > 1 ? pairs(l[1]) : [:])
    }

    /// Parameters decoded like a header's (RFC 2231 continuations and charsets, encoded words).
    static func decoded(_ params: [String: String]) -> [String: String] {
        params.isEmpty ? [:] : HeaderValue("x" + header(params)).params
    }

    /// `; key="value"` for each parameter, as in a header.
    static func header(_ params: [String: String]) -> String {
        params.sorted { $0.key < $1.key }.map { "; \($0.key)=\"\($0.value.replacingOccurrences(of: "\"", with: "'"))\"" }.joined()
    }

    /// The decoded file name: disposition filename, else Content-Type name.
    var filename: String? {
        BodyStructure.decoded(dispositionParams)["filename"] ?? BodyStructure.decoded(params)["name"]
    }

    /// Displayed inline (not a file chip), as `ParsedMessage` decides it.
    var isInline: Bool { disposition == "inline" || (id != nil && disposition != "attachment") }

    var contentID: String? { id.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) } }
}

/// An attachment known only by its metadata (text-first fetch); its content comes from `MailService.attachmentData`.
public struct AttachmentInfo: Sendable, Hashable, Identifiable {
    /// IMAP section to pass to `MailService.attachmentData(_:part:priority:)`.
    public var part: String
    public var filename: String
    public var mimeType: String
    /// Approximate decoded size in bytes (base64 parts: 3/4 of the encoded size).
    public var size: Int
    public var contentID: String?
    /// An inline part (e.g. a cid: image the HTML may reference) rather than a file chip.
    public var isInline: Bool

    public var id: String { part }

    public init(part: String, filename: String, mimeType: String, size: Int, contentID: String? = nil, isInline: Bool = false) {
        self.part = part
        self.filename = filename
        self.mimeType = mimeType
        self.size = size
        self.contentID = contentID
        self.isInline = isInline
    }

    /// An attached mail: open it with `ParsedMessage(data:)` once loaded.
    public var isMessage: Bool { mimeType == "message/rfc822" || filename.lowercased().hasSuffix(".eml") }

    /// The attachment once its content is loaded (`MailService.attachmentData`): previewed, saved, shared and opened
    /// like any other. `id` must not clash with the message's loaded attachments (chips are keyed by it).
    public func attachment(_ data: Data, id: Int) -> Attachment {
        Attachment(id: id, filename: filename, mimeType: mimeType, data: data, contentID: contentID, isInline: isInline)
    }
}

/// Which parts a text-first fetch loads, and how the result is put together.
enum TextFirst {
    /// Inline images (Content-ID, not an attachment) are loaded with the text while all of them together are this
    /// small (encoded bytes): logos and signature images then show at once in the same round trip, while a mail
    /// with large embedded photos still shows its text first and loads the rest with the full fetch.
    static let inlineImageBudget = 512 * 1024

    struct Plan {
        var fetch: [BodyStructure]
        var pending: [BodyStructure]
    }

    /// nil when a text-first fetch would not help: a single-part message, or nothing to leave out.
    static func plan(_ root: BodyStructure) -> Plan? {
        guard root.isMultipart else { return nil }
        let leaves = root.leaves
        func isInlineImage(_ p: BodyStructure) -> Bool { p.type.hasPrefix("image/") && p.id != nil && p.disposition != "attachment" }
        let imagesFit = leaves.filter(isInlineImage).reduce(0) { $0 + $1.size } <= inlineImageBudget
        var plan = Plan(fetch: [], pending: [])
        for leaf in leaves {
            switch leaf.type {
            case "text/calendar", "application/ics":
                plan.fetch.append(leaf) // invitations: small, and the reader shows them with the text
            case "text/plain" where leaf.disposition != "attachment", "text/html" where leaf.disposition != "attachment":
                plan.fetch.append(leaf)
            default:
                if imagesFit && isInlineImage(leaf) { plan.fetch.append(leaf) } else { plan.pending.append(leaf) }
            }
        }
        return plan.pending.isEmpty ? nil : plan
    }

    /// The message from its header, structure and the fetched sections (raw, transfer-encoded);
    /// nil when a planned section is missing.
    static func message(header: Data, structure: BodyStructure, plan: Plan, bodies: [String: Data]) -> ParsedMessage? {
        let wanted = Set(plan.fetch.map(\.section))
        var missing = false
        func build(_ n: BodyStructure) -> MIMEPart? {
            if n.isMultipart {
                let children = n.children.compactMap(build)
                return children.isEmpty ? nil : MIMEPart(headers: MessageHeaders(), contentType: n.type, params: BodyStructure.decoded(n.params), body: Data(), children: children)
            }
            guard wanted.contains(n.section) else { return nil }
            guard let raw = bodies[n.section.uppercased()] else { missing = true; return nil }
            var headers = MessageHeaders()
            if let d = n.disposition {
                headers.add("Content-Disposition", d + BodyStructure.header(n.dispositionParams))
            }
            if let id = n.id { headers.add("Content-ID", id) }
            return MIMEPart(headers: headers, contentType: n.type, params: BodyStructure.decoded(n.params),
                            body: MIMEParser.decodeTransfer(raw, encoding: n.encoding), children: [])
        }
        var root = build(structure) ?? MIMEPart(headers: MessageHeaders(), contentType: structure.type, params: [:], body: Data(), children: [])
        guard !missing else { return nil }
        root.headers = MessageHeaders(parsing: header)
        var m = ParsedMessage(root: root)
        m.pendingAttachments = plan.pending.enumerated().map { i, p in
            let name = p.filename
                ?? (p.type == "message/rfc822" ? messageName(p.subject) : ParsedMessage.defaultName(p.type, index: m.attachments.count + i))
            return AttachmentInfo(part: p.section, filename: name, mimeType: p.type, size: p.encoding == "base64" ? p.size * 3 / 4 : p.size,
                                  contentID: p.contentID, isInline: p.isInline)
        }
        return m
    }

    /// Like `ParsedMessage.messageFilename`: the attached mail's subject + ".eml", else "message.eml".
    static func messageName(_ subject: String?) -> String {
        let s = EncodedWord.decode(subject ?? "")
            .components(separatedBy: CharacterSet(charactersIn: "/\\:").union(.controlCharacters)).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? "message.eml" : String(s.prefix(80)) + ".eml"
    }
}
