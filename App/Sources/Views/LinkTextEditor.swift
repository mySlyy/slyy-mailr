import SwiftUI
import SlyyMailKit

/// The writer's text: plain text whose only formatting is links (blue, underlined words; the address hidden).
/// The binding keeps the `[words](https://…)` markup that drafts store and sending turns into HTML.
struct LinkTextEditor {
    @Binding var markup: String
    var size: CGFloat = 14
    var color: Color = Slyy.ink
    var lineSpacing: CGFloat = 4
    /// The writer wants the keyboard here (taken once when this turns true) / the text took it.
    var focused = false
    var onFocus: () -> Void = {}

    final class Coordinator: NSObject {
        var parent: LinkTextEditor
        /// The markup last sent to (or loaded from) the binding: a different binding means it was changed outside.
        var emitted: String?
        var style = ""
        var wasFocused = false
        init(_ p: LinkTextEditor) { parent = p }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// Base attributes of the text (links add only `.link`).
    func attributes() -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = lineSpacing
        #if os(macOS)
        let font = NSFont(name: "HankenGrotesk-Regular", size: size) ?? .systemFont(ofSize: size)
        return [.font: font, .foregroundColor: NSColor(color), .paragraphStyle: p]
        #else
        let font = UIFont(name: "HankenGrotesk-Regular", size: size) ?? .systemFont(ofSize: size)
        return [.font: font, .foregroundColor: UIColor(color), .paragraphStyle: p]
        #endif
    }

    static func attributed(_ markup: String, _ base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let (text, links) = LinkMarkup.spans(markup)
        let a = NSMutableAttributedString(string: text, attributes: base)
        for l in links { a.addAttribute(.link, value: l.url, range: l.range) }
        return a
    }

    static func markup(of a: NSAttributedString) -> String {
        var links: [(range: NSRange, url: String)] = []
        a.enumerateAttribute(.link, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            if let v { links.append((r, (v as? URL)?.absoluteString ?? "\(v)")) }
        }
        return LinkMarkup.markup(a.string, links: links)
    }

    /// The link at the cursor or selection: its range and address.
    static func link(in a: NSAttributedString, at sel: NSRange) -> (range: NSRange, url: String)? {
        guard a.length > 0 else { return nil }
        var r = NSRange()
        let i = min(sel.length > 0 ? sel.location : max(sel.location - 1, 0), a.length - 1)
        guard let v = a.attribute(.link, at: i, longestEffectiveRange: &r, in: NSRange(location: 0, length: a.length)) else { return nil }
        return (r, (v as? URL)?.absoluteString ?? "\(v)")
    }

    /// Only the words and their links of pasted text (no fonts or colours from elsewhere).
    static func clean(_ a: NSAttributedString, _ base: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let out = NSMutableAttributedString(string: a.string, attributes: base)
        a.enumerateAttribute(.link, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            if let v { out.addAttribute(.link, value: (v as? URL)?.absoluteString ?? "\(v)", range: r) }
        }
        return out
    }

    /// Loads outside changes and style changes; `set` writes the text, `text` reads it.
    func sync(_ c: Coordinator, set: (NSAttributedString) -> Void) {
        c.parent = self
        let style = "\(size)|\(lineSpacing)|\(color)"
        if markup != c.emitted || style != c.style {
            c.style = style
            c.emitted = markup
            set(Self.attributed(markup, attributes()))
        }
    }
}

#if os(macOS)
final class SlyyLinkTextView: NSTextView {
    var base: [NSAttributedString.Key: Any] = [:]
    var onFocus: () -> Void = {}

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocus() }
        return ok
    }

    override func paste(_ sender: Any?) {
        guard let a = NSPasteboard.general.readObjects(forClasses: [NSAttributedString.self])?.first as? NSAttributedString else {
            return super.pasteAsPlainText(sender)
        }
        replace(selectedRange(), with: LinkTextEditor.clean(a, base))
    }

    /// Replaces a range (undoable) and puts the cursor after it.
    func replace(_ range: NSRange, with a: NSAttributedString) {
        guard let ts = textStorage, shouldChangeText(in: range, replacementString: a.string) else { return }
        ts.replaceCharacters(in: range, with: a)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + a.length, length: 0))
        typingAttributes = base
    }

    /// ⌘K: the words become a link to `url`.
    func link(_ range: NSRange, text: String, url: String) {
        var attrs = base
        attrs[.link] = url
        window?.makeFirstResponder(self)
        replace(range, with: NSAttributedString(string: text, attributes: attrs))
    }

    var linkAtSelection: (range: NSRange, url: String)? {
        textStorage.flatMap { LinkTextEditor.link(in: $0, at: selectedRange()) }
    }
}

extension LinkTextEditor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSScrollView {
        let sv = NSScrollView()
        let tv = SlyyLinkTextView(frame: NSRect(origin: .zero, size: sv.contentSize))
        tv.isRichText = true
        tv.allowsUndo = true
        tv.isContinuousSpellCheckingEnabled = true
        tv.drawsBackground = false
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        tv.linkTextAttributes = [.foregroundColor: NSColor(Slyy.accent), .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        tv.delegate = context.coordinator
        sv.documentView = tv
        sv.hasVerticalScroller = true
        sv.autohidesScrollers = true
        sv.drawsBackground = false
        return sv
    }

    func updateNSView(_ sv: NSScrollView, context: Context) {
        guard let tv = sv.documentView as? SlyyLinkTextView else { return }
        tv.base = attributes()
        tv.onFocus = onFocus
        sync(context.coordinator) { a in
            tv.textStorage?.setAttributedString(a)
            tv.typingAttributes = tv.base
        }
        if focused && !context.coordinator.wasFocused, tv.window?.firstResponder !== tv {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv) }
        }
        context.coordinator.wasFocused = focused
    }
}

extension LinkTextEditor.Coordinator: NSTextViewDelegate {
    func textDidChange(_ n: Notification) {
        guard let tv = n.object as? NSTextView else { return }
        let m = LinkTextEditor.markup(of: tv.attributedString())
        emitted = m
        if parent.markup != m { parent.markup = m }
    }

    /// Typing next to a link writes plain words.
    func textViewDidChangeSelection(_ n: Notification) {
        guard let tv = n.object as? SlyyLinkTextView else { return }
        tv.typingAttributes = tv.base
    }

    /// A click on a link selects it (⌘K then changes its address) instead of opening it.
    func textView(_ tv: NSTextView, clickedOnLink link: Any, at i: Int) -> Bool {
        if let l = (tv as? SlyyLinkTextView)?.textStorage.flatMap({ LinkTextEditor.link(in: $0, at: NSRange(location: i, length: 1)) }) {
            tv.setSelectedRange(l.range)
        }
        return true
    }
}
#else
extension LinkTextEditor: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.backgroundColor = .clear
        tv.delegate = context.coordinator
        tv.linkTextAttributes = [.foregroundColor: UIColor(Slyy.accent), .underlineStyle: NSUnderlineStyle.single.rawValue]
        return tv
    }

    func updateUIView(_ tv: UITextView, context: Context) {
        sync(context.coordinator) { a in
            tv.attributedText = a
            tv.typingAttributes = attributes()
        }
        if focused && !context.coordinator.wasFocused, !tv.isFirstResponder {
            DispatchQueue.main.async { tv.becomeFirstResponder() }
        }
        context.coordinator.wasFocused = focused
    }
}

extension LinkTextEditor.Coordinator: UITextViewDelegate {
    func textViewDidChange(_ tv: UITextView) {
        let m = LinkTextEditor.markup(of: tv.attributedText)
        emitted = m
        if parent.markup != m { parent.markup = m }
    }

    func textViewDidBeginEditing(_ tv: UITextView) { parent.onFocus() }

    func textViewDidChangeSelection(_ tv: UITextView) { tv.typingAttributes = parent.attributes() }

    func textView(_ tv: UITextView, shouldInteractWith url: URL, in range: NSRange, interaction: UITextItemInteraction) -> Bool { false }
}
#endif
