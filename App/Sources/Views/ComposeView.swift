import SwiftUI
import SlyyMailKit
import UniformTypeIdentifiers
#if os(iOS)
import PhotosUI
import GameController
#endif

struct ComposeView: View {
    @Environment(AppModel.self) var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: ComposeDraft
    @State private var sending = false
    @State private var sendingLater = false
    @State private var importing = false
    #if os(iOS)
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var takingPhoto = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    @State private var confirmClose = false
    /// Opened from the Drafts folder: the top-left button deletes it, Esc saves and closes (no question).
    @State private var editingSavedDraft: Bool
    @State private var editingMeeting = false
    /// Preview (⇧⌘P in the footer): the mail's HTML, taken when it opens (the editors are disabled meanwhile); nil while writing.
    @State private var previewHTML: String?
    var previewing: Bool { previewHTML != nil }
    /// Haven's requests from this window; its draft is reviewed in place of my text (HavenReviewViews.swift).
    @State var haven: HavenRun
    @State var showsMine = false
    @State var havenChoice: HavenChoice?
    /// The preview or Haven's draft lies over the editors.
    var covered: Bool { previewing || (reviewing && !showsMine) }
    @State private var previewHeight: CGFloat = 200
    /// Why Send failed, shown on this sheet / window (not on the main window behind it).
    @State private var sendError: String?
    /// Closed by Cancel / Send / Save Draft (not by the window's close button).
    @State private var closed = false
    /// Autosave paused (Send, Discard) and a save running now: Send and Discard wait, so no copy is stored after sending.
    @State private var stopAutosave = false
    @State private var savingNow = false
    @State private var lastSaved: String = ""
    /// The content as the window opened (signature left out), to tell whether anything was written since.
    @State private var openedKey: String?
    /// `!untouched`, kept up to date when the content changes (not worked out again on every redraw).
    @State private var dirty = false
    /// "Attached: Pasted image 1.png" for a few seconds in the attachment strip, after ⌘V, a drop or the attach button.
    @State private var attachNotice: String?
    /// Auto's pick by a rule (nil: the From address's default), worked out when To, From or my text's language change.
    @State private var autoRule: (id: String, reason: String)?
    /// A pick that would replace an edited signature block: asked first ("Replace your edited signature?").
    @State private var pendingPick: SignatureChoice?
    /// After a pick by hand: "Always use … for @domain?" (the signature's id and the domain).
    @State private var learnRule: (id: String, domain: String)?
    @Environment(\.undoManager) private var undoManager
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #else
    @State private var editingSignatures = false
    #endif
    @FocusState var focus: Field?

    enum Field: Hashable { case to, cc, bcc, subject, body }

    @MainActor init(draft: ComposeDraft, haven: HavenRun? = nil) {
        _draft = State(initialValue: draft)
        _haven = State(initialValue: haven ?? HavenRun())
        _editingSavedDraft = State(initialValue: draft.draftUID != nil)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if model.senderAccounts.flatMap(\.identities).count > 1 { fromRow }
            AddressField(label: "To", text: $draft.to, focus: $focus, field: .to) {
                if !draft.showCcBcc {
                    Button("Cc / Bcc") { draft.showCcBcc = true }.buttonStyle(.plain).font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
                }
            }
            if draft.showCcBcc {
                AddressField(label: "Cc", text: $draft.cc, focus: $focus, field: .cc) { EmptyView() }
                AddressField(label: "Bcc", text: $draft.bcc, focus: $focus, field: .bcc) { EmptyView() }
            }
            HStack(spacing: 10) {
                Text("Subject").foregroundStyle(Slyy.muted).frame(width: 56, alignment: .leading)
                // One line only: no wrapping, pasted line breaks become spaces, Return goes on to the text.
                TextField("", text: $draft.subject).textFieldStyle(.plain).lineLimit(1).focused($focus, equals: .subject)
                    .onChange(of: draft.subject) { _, s in
                        let one = OutgoingMessage.oneLine(s)
                        if one != s { draft.subject = one }
                    }.onSubmit { focus = .body }
            }.padding(.horizontal, 16).padding(.vertical, 10).bottomHairline()

            if !draft.attachments.isEmpty || attachNotice != nil { attachmentStrip }
            havenSwitch

            // No scrolling page around the text: each text area scrolls itself, so the wheel works wherever the pointer is (a text area
            // inside a scroll view kept the wheel). My text takes the free space. The texts sit in the reader's mail column (same width,
            // inset, size and ⌘+ / ⌘− zoom); the fields above stay as wide as the window.
            let zoom = CGFloat(model.bodyZoom)
            VStack(alignment: .leading, spacing: 12) {
                // Cards line up with the column's padding, as the reader's header does.
                Group {
                    if let m = draft.meeting { meetingCard(m) }
                    if let v = draft.videoURL { videoCard(v) }
                }.padding(.horizontal, compact ? 0 : Slyy.mailColumnPadding - Slyy.mailViewInset)
                // The editors stay in place while previewing (the preview lies over them): swapping them out made
                // a fresh text view take the keyboard and scroll the whole window up under its title bar.
                VStack(alignment: .leading, spacing: 12) {
                let textHeight = bodyHeight
                TextEditor(text: $draft.body).font(Slyy.font(Slyy.mailFontSize(zoom: zoom))).lineSpacing(4 * zoom)
                    .foregroundStyle(myColor)
                    .focused($focus, equals: .body).scrollContentBackground(.hidden).padding(.horizontal, editorInset(zoom))
                    // With a quote: as tall as my text (grows as I write), the quote gets the rest. Both give way when the window is short
                    // (many recipients, long quote): the header must never go under the title bar; the texts scroll inside instead.
                    .frame(minHeight: draft.quoted.isEmpty ? 80 : 44, maxHeight: draft.quoted.isEmpty ? .infinity : textHeight)
                    .layoutPriority(2)
                signatureChip.padding(.horizontal, editorInset(zoom) + 5)
                if !draft.quoted.isEmpty {
                    TextEditor(text: $draft.quoted)
                        .font(Slyy.font(Slyy.mailFontSize(zoom: zoom))).lineSpacing(4 * zoom).foregroundStyle(Slyy.ink2)
                        .scrollContentBackground(.hidden).padding(.horizontal, editorInset(zoom))
                        .frame(minHeight: 60, maxHeight: .infinity).layoutPriority(1)
                        .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }.accessibilityLabel("Quoted message")
                }
                }.opacity(covered ? 0 : 1).disabled(covered) // no typing into the hidden text
                .overlay { if previewing { preview.background(Color.white) } else if covered, let p = haven.draft { havenPane(p) } }
            }.padding(.vertical, 16).padding(.horizontal, compact ? 16 : Slyy.mailViewInset)
            .frame(maxWidth: Slyy.mailColumnWidth(zoom: zoom), maxHeight: .infinity, alignment: .top)
            // Left, under To and Subject (which span the window): centred, a wide window put the text far to their right.
            .frame(maxWidth: .infinity, alignment: .leading)

            havenActions
            if model.havenState == .connected {
                AskHavenBar(
                    context: {
                        var d = draft
                        if let p = haven.draft { d.apply(p) } // "Shorten" means the draft under review
                        return .forDraft(d, from: currentIdentity?.email ?? model.account?.email ?? "")
                    },
                    quickActions: QuickAction.writer,
                    placeholder: reviewing ? "Ask Haven to change this draft…" : "Ask Haven to write, shorten, translate, look something up…",
                    reviewsDrafts: true, run: haven
                )
            }
            footer
        }.font(Slyy.body).foregroundStyle(Slyy.ink).background(Color.white).tint(Slyy.accent).preferredColorScheme(.light)
        .overlay { if confirmClose { closePrompt } }
        #if os(macOS)
        // Sheet: opens at the ideal size. Own window: resizable from the minimum up, no maximum.
        .frame(minWidth: 680, idealWidth: 860, maxWidth: .infinity, minHeight: 560, idealHeight: 680, maxHeight: .infinity, alignment: .top) // too tall: cut at the bottom, never the header
        .navigationTitle(title)
        // Esc also while the cursor is in the text (the text view would keep Esc for word completion); ⌘V of an image.
        .background(WriterKeyCatcher(onEscape: { cancelTapped() }, onPaste: { pasteAttachments() }, onMarkdown: { applyMarkdown($0) }))
        .onDisappear {
            // Window closed with its close button: the text is kept in Drafts instead of being lost.
            guard !closed, !untouched else { return }
            let d = draft
            Task { await keepInDrafts(d) }
        }
        #else
        .background(hiddenShortcut("Close", .cancelAction) { cancelTapped() }) // Esc on an iPad keyboard
        #endif
        .interactiveDismissDisabled(dirty).onAppear {
            if openedKey == nil { openedKey = currentKey }
            dirty = !untouched
        }.alert("Not sent", isPresented: Binding(get: { sendError != nil }, set: { if !$0 { sendError = nil } })) {
            Button("OK", role: .cancel) { sendError = nil }
        } message: { Text(sendError ?? "") }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            for url in urls { addAttachment(url) }
        }
        // Files, and images dragged from a browser, Preview or Slack (image data, no file).
        .onDrop(of: [.fileURL, .image], isTargeted: nil) { providers in
            for p in providers {
                if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    _ = p.loadObject(ofClass: URL.self) { url, _ in if let url { Task { @MainActor in addAttachment(url) } } }
                } else if let pick = ClipboardAttachment.pick(p.registeredTypeIdentifiers) {
                    let name = p.suggestedName
                    _ = p.loadDataRepresentation(forTypeIdentifier: pick.type) { data, _ in
                        if let data { Task { @MainActor in addImage(data, type: pick.type, convert: pick.convert, suggested: name) } }
                    }
                }
            }
            return true
        }.task(id: attachNotice) {
            guard attachNotice != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { attachNotice = nil }
        }
        #if os(iOS)
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: draft.body) { if previewing { previewHTML = draft.html } } // Haven may rewrite the text while previewing
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await addPhotos(items) }
        }.fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker { image in if let data = PhotoAttachment.jpeg(image) { addPhoto(data) } }.ignoresSafeArea()
        }
        #endif
        .task { await autosave() }.onChange(of: journalKey) { dirty = !untouched }
        .onChange(of: haven.draft) { _, new in
            showsMine = false
            if new != nil { previewHTML = nil }
        }
        // Auto follows To and From at once, the language of my text after a second's pause (only when a rule asks for one).
        .task(id: [currentIdentity?.email ?? "", draft.to, draft.cc, draft.bcc]) { await followAuto() }
        .task(id: model.signatureRules.contains { !$0.language.isEmpty } ? HTMLText.splitSignature(draft.body).text : "") {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { await followAuto() }
        }
        #if os(macOS)
        .task(id: draft.body + (draft.signatureColor ?? "")) { colorSignature() }
        #else
        .sheet(isPresented: $editingSignatures) { ScrollView { SignaturesForm().padding(18) }.environment(model) }
        #endif
        .confirmationDialog("Replace your edited signature?", isPresented: Binding(get: { pendingPick != nil },
                                                                                   set: { if !$0 { pendingPick = nil } })) {
            Button("Replace") { if let p = pendingPick { pick(p, replace: true) } }
            Button("Keep mine", role: .cancel) { pendingPick = nil }
        } message: {
            Text("You changed this block since it was put in. The other signature would replace it, your edits included.")
        }
        // Crash safety: written to disk a second after the last change.
        .task(id: journalKey) {
            // Untouched (as opened) there is nothing to lose: no crash copy, so none is left to "recover".
            guard model.autoSave, !untouched else { return }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            DraftJournal.standard.save(draft)
        }.onAppear {
            focus = draft.to.isEmpty ? .to : .body
            #if os(macOS)
            // Replies and forwards start on the first line (above the signature and quote), not at the end.
            if draft.inReplyTo != nil || !draft.quoted.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { bodyTextView()?.moveToBeginningOfDocument(nil) }
            }
            #endif
        }
    }

    #if os(iOS)
    func addPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            if let jpeg = UIImage(data: data).flatMap(PhotoAttachment.jpeg) { addPhoto(jpeg) }
        }
    }

    func addPhoto(_ jpeg: Data) {
        let n = draft.attachments.filter { $0.filename.hasPrefix("Photo ") }.count + 1
        draft.attachments.append(OutgoingAttachment(filename: "Photo \(n).jpg", mimeType: "image/jpeg", data: jpeg))
    }

    /// "Paste Image" in the attach menu: an image on the clipboard (a screenshot, an image copied in Safari or Slack)
    /// is attached; the plain text view would paste nothing. ⌘V on an iPad keyboard stays the text view's own.
    @discardableResult
    func pasteAttachments() -> Bool {
        let pb = UIPasteboard.general
        guard ClipboardAttachment.kind(of: pb.types) == .image, let pick = ClipboardAttachment.pick(pb.types),
              let data = pb.data(forPasteboardType: pick.type) else { return false }
        addImage(data, type: pick.type, convert: pick.convert)
        return true
    }

    var compact: Bool { sizeClass == .compact }
    /// Shortcut hints (⇧⌘P) only with a keyboard: on iPhone and iPad only while one is attached.
    var hasKeyboard: Bool { GCKeyboard.coalesced != nil }
    #else
    var compact: Bool { false }
    var hasKeyboard: Bool { true }
    #endif

    /// The colour of my text (Settings → Mail).
    var myColor: Color { draft.blueReply ? (Color(sixDigitHex: draft.replyColor) ?? Slyy.accent) : Slyy.ink }

    var title: String { draft.subject.isEmpty ? String(localized: "New Message") : draft.subject }

    #if os(macOS)
    /// ⌘V in my text or the quote (see `WriterKeyCatcher`): clipboard images and Finder files are attached (plain text views would paste
    /// nothing, or the file name); copied rich text goes into my text as Markdown (`pasteRichText`). False: the text view pastes as usual.
    func pasteAttachments() -> Bool {
        guard !covered else { return false }
        let pb = NSPasteboard.general
        let types = (pb.types ?? []).map(\.rawValue)
        switch ClipboardAttachment.kind(of: types) {
        case .text:
            return pasteRichText(pb)
        case .files:
            let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty else { return false }
            for url in urls { addAttachment(url) }
            return true
        case .image:
            guard let pick = ClipboardAttachment.pick(types), let data = pb.data(forType: NSPasteboard.PasteboardType(pick.type)) else { return false }
            addImage(data, type: pick.type, convert: pick.convert)
            return true
        }
    }

    /// Rich text (Safari, Mail, Pages, Word) into my text: its bold, italic, links, lists and headings as Markdown at the cursor, one undo
    /// step. False (plain text, text without formatting, the quote): the text view pastes as before. ⇧⌘V stays plain (Paste as Quotation).
    func pasteRichText(_ pb: NSPasteboard) -> Bool {
        guard let tv = bodyTextView(), let type = pb.availableType(from: [.rtfd, .rtf, .html]), let data = pb.data(forType: type),
              let rich = try? NSAttributedString(data: data, options: [.documentType: type == .html ? NSAttributedString.DocumentType.html
                  : type == .rtf ? NSAttributedString.DocumentType.rtf : .rtfd, .characterEncoding: String.Encoding.utf8.rawValue], documentAttributes: nil),
              case let md = RichTextMarkdown.markdown(rich), md != rich.string.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        tv.insertText(md, replacementRange: tv.selectedRange())
        return true
    }

    /// My own text's editor while it has the cursor: not the quote below (a text box too), not a field editor.
    func bodyTextView() -> NSTextView? {
        guard let tv = NSApp.keyWindow?.firstResponder as? NSTextView, tv.isEditable, !tv.isFieldEditor, tv.string == draft.body else { return nil }
        return tv
    }

    /// ⌘B, ⌘I, ⌘E, ⇧⌘8, ⇧⌘7, ⇧⌘9, ⌥⌘C, ⌥⌘1 … ⌥⌘4 (see `WriterKeyCatcher`) and the footer's Markdown menu: Markdown for the selection
    /// in my text, one undo step (insertText registers it). False outside my text: the key goes on as usual.
    @discardableResult func applyMarkdown(_ action: MarkdownEdit.Action) -> Bool {
        guard !covered, let tv = bodyTextView() else { return false }
        let c = MarkdownEdit.apply(action, to: tv.string, selection: tv.selectedRange())
        tv.insertText(c.text, replacementRange: c.range)
        tv.setSelectedRange(c.selection)
        // The text box re-reads its text right after; put the selection back once that has happened (as ⌘K).
        DispatchQueue.main.async { if NSMaxRange(c.selection) <= (tv.string as NSString).length { tv.setSelectedRange(c.selection) } }
        return true
    }
    #endif

    /// Pastes my booking link (Settings → Calendar → Booking Link) where the cursor is in my text, else at its end.
    /// Icon: a person with a clock (the recipient picks a time with me), unlike the calendar icon of the invitation.
    func bookingButton(_ link: String) -> some View {
        IconOutlineButton(icon: "person.badge.clock", label: "Insert booking link", tooltip: "Insert booking link: the recipient picks a time with you") { paste(link) }
    }

    func paste(_ text: String) {
        #if os(macOS)
        // At the cursor in my text (never in the quote, out of sight); otherwise above the signature.
        if let tv = bodyTextView() { return tv.insertText(text, replacementRange: tv.selectedRange()) }
        #endif
        let body = draft.body
        // Before the signature if there is one, else at the end.
        if let sig = body.range(of: "\n-- \n") {
            let head = body[..<sig.lowerBound].trimmingCharacters(in: .newlines)
            draft.body = (head.isEmpty ? "" : head + "\n") + text + "\n" + body[sig.lowerBound...]
        } else { draft.body = body.isEmpty || body.hasSuffix("\n") ? body + text : body + "\n" + text }
    }

    /// ⇧⌘V: the copied text (e.g. a passage of the original below) as a "> " quote at the cursor in my text, on lines
    /// of its own, so a long mail is answered point by point; the full original stays below.
    func pasteQuote() {
        #if os(macOS)
        let clip = NSPasteboard.general.string(forType: .string) ?? ""
        #else
        let clip = UIPasteboard.general.string ?? ""
        #endif
        let quote = QuoteSplit.quoted(clip)
        guard !quote.isEmpty else { return }
        #if os(macOS)
        if let tv = bodyTextView() {
            let r = tv.selectedRange(), text = tv.string as NSString
            let lineStart = r.location == 0 || text.character(at: r.location - 1) == 10
            tv.insertText((lineStart ? "" : "\n") + quote + "\n\n", replacementRange: r)
            return
        }
        #endif
        paste(quote + "\n")
    }

    /// ⌘K (Mac): the selection becomes a Markdown link [words](address), address from the clipboard, else typed in the brackets.
    func markLink() {
        #if os(macOS)
        guard let tv = bodyTextView() else { return }
        let r = tv.selectedRange(), words = (tv.string as NSString).substring(with: r)
        let clip = NSPasteboard.general.string(forType: .string).flatMap { $0.contains(".") ? LinkMarkup.normalizedURL($0) : nil }
        let w = LinkMarkup.wrap(words, address: clip)
        tv.insertText(w.text, replacementRange: r)
        let caret = NSRange(location: r.location + w.cursor, length: 0)
        tv.setSelectedRange(caret)
        // The text box re-reads its text right after; put the cursor back once that has happened.
        DispatchQueue.main.async { if NSMaxRange(caret) <= (tv.string as NSString).length { tv.setSelectedRange(caret) } }
        #endif
    }

    @ViewBuilder var attachButton: some View {
        #if os(iOS)
        Menu {
            Button { pickingPhotos = true } label: { Label("Photo Library", systemImage: "photo.on.rectangle") }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button { takingPhoto = true } label: { Label("Take Photo", systemImage: "camera") }
            }
            Button { importing = true } label: { Label("Files", systemImage: "folder") }
            Button {
                if !pasteAttachments() { attachNotice = String(localized: "No image on the clipboard.") }
            } label: { Label("Paste Image", systemImage: "doc.on.clipboard") }
        } label: { IconOutlineButton.outline(SlyyIcon.attach) }.accessibilityLabel("Attach")
        #else
        IconOutlineButton(icon: SlyyIcon.attach, label: "Attach file") { importing = true }
        #endif
    }

    var topBar: some View {
        HStack(spacing: 8) {
            if editingSavedDraft {
                Button("Delete") { Task { await deleteDraft() } }
                    .buttonStyle(SlyyOutlineButtonStyle(danger: true)).help("Delete this draft")
            } else {
                Button("Cancel") { cancelTapped() }.buttonStyle(.slyyOutline)
            }
            Text(title).font(Slyy.font(15, .semibold)).lineLimit(1).frame(maxWidth: .infinity)
            attachButton
                #if os(macOS)
                .background(hiddenShortcut("Insert link", KeyboardShortcut("k", modifiers: .command)) { markLink() })
                #endif
                .background(hiddenShortcut("Paste as Quotation", KeyboardShortcut("v", modifiers: [.command, .shift])) { pasteQuote() })
            if let booking = model.sendingAccount(draft)?.bookingURL, !booking.isEmpty { bookingButton(booking) }
            IconOutlineButton(icon: SlyyIcon.video, label: "Add video link") { addVideo() }
                .disabled(draft.videoURL != nil || draft.meeting?.videoURL != nil)
            if model.hasCalendar {
                IconOutlineButton(icon: "calendar.badge.plus", label: "Add meeting invitation") { editingMeeting = true }
                    .popover(isPresented: $editingMeeting, arrowEdge: .bottom) {
                        MeetingEditor(
                            meeting: draft.meeting ?? newMeeting(), isNew: draft.meeting == nil, newVideoURL: { model.newMeetingURL() },
                            onDone: { setMeeting($0) }, onCancel: { editingMeeting = false }
                        )
                    }
            }
            Button {
                Task { await send() }
            } label: { if sending { ProgressView().controlSize(.small).tint(.white) } else { Label("Send", systemImage: SlyyIcon.send) } }
            .buttonStyle(.slyyAccent(height: 34)).keyboardShortcut(.return, modifiers: .command)
            .contextMenu { Button("Send Later…") { sendingLater = true } } // right-click / long-press
            .popover(isPresented: $sendingLater) {
                SendLaterPicker(onPick: { at in sendingLater = false; Task { await send(at: at) } }, onCancel: { sendingLater = false })
            }
            // With a meeting, Send stays on and asks for the people to invite. Off until Haven's draft is chosen or discarded.
            .disabled(sending || reviewing || (draft.meeting == nil && draft.to.trimmingCharacters(in: .whitespaces).isEmpty && draft.cc.isEmpty && draft.bcc.isEmpty))
        }.padding(.horizontal, 14).padding(.vertical, 10).bottomHairline()
    }

    var currentIdentity: SenderIdentity? { draft.from ?? model.sendingAccount(draft)?.defaultIdentity ?? model.identities.first }

    /// The default signature of the current sender (in the account the mail goes out through).
    var defaultSignature: String { currentIdentity.map { model.signature(for: $0, in: model.sendingAccount(draft)) } ?? "" }

    /// The signature put in last (until a swap, the sender's default).
    var currentSignature: String { draft.signatureText ?? defaultSignature }

    /// "From" with every sender address: with several accounts grouped by account (its name and colour), and a note
    /// which account the mail goes out through; with one account its address and aliases, as before.
    var fromRow: some View {
        let accounts = model.senderAccounts
        let sending = model.sendingAccount(draft)
        return HStack(spacing: 10) {
            Text("From").foregroundStyle(Slyy.muted).frame(width: 56, alignment: .leading)
            Menu {
                if accounts.count > 1 {
                    ForEach(accounts) { a in
                        Section(model.label(of: a)) { ForEach(a.identities) { id in senderButton(id, of: a, dot: model.color(of: a)) } }
                    }
                } else if let a = accounts.first { ForEach(a.identities) { id in senderButton(id, of: a, dot: nil) } }
            } label: {
                HStack(spacing: 6) {
                    if accounts.count > 1, let sending { Circle().fill(model.color(of: sending)).frame(width: 8, height: 8) }
                    if let c = currentIdentity {
                        Text(c.name.isEmpty ? c.email : c.name).font(Slyy.font(14, .semibold))
                        if !c.name.isEmpty { Text(c.email).font(Slyy.font(13)).foregroundStyle(Slyy.ink2) }
                    }
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(Slyy.muted)
                }.foregroundStyle(Slyy.ink)
            }.menuStyle(.button).buttonStyle(.plain).fixedSize()
            if accounts.count > 1, let sending {
                Text("sent via \(model.label(of: sending))").font(Slyy.font(12)).foregroundStyle(Slyy.muted).lineLimit(1)
            }
            Spacer()
        }.padding(.horizontal, 16).padding(.vertical, 9).bottomHairline()
    }

    /// One address in the From menu (with its account's colour dot when there are several accounts).
    func senderButton(_ id: SenderIdentity, of a: AccountSettings, dot: Color?) -> some View {
        Button { switchIdentity(to: id, of: a) } label: {
            let text = id.name.isEmpty ? id.email : "\(id.name) <\(id.email)>"
            if let dot { Label { Text(text) } icon: { Image(systemName: "circle.fill").foregroundStyle(dot) } } else { Text(text) }
        }
    }

    /// Changes the sender, swapping the signature block if the old one is still in the text. Another account's address moves the mail there
    /// (sent and saved through it); a copy autosave stored moves to its Drafts: saved there first, then removed from the old Drafts.
    func switchIdentity(to id: SenderIdentity, of a: AccountSettings) {
        Task {
            while savingNow { try? await Task.sleep(nanoseconds: 50_000_000) } // not while a save to the old account runs
            if draft.accountID == nil { draft.accountID = model.account?.id } // nil = the shown account: say which
            let old = draft
            let oldSignature = currentSignature
            // Auto: the new address's default (a rule may swap it next); a pick by hand stays.
            let new = draft.signatureChoice == nil ? model.signature(for: id, in: a) : oldSignature
            draft.switchSender(to: id, account: a.id, oldSignature: oldSignature, newSignature: new)
            guard old.accountID != draft.accountID, old.draftUID != nil || old.lastSaved != nil else { return }
            savingNow = true
            let saved = await model.saveDraft(draft)
            savingNow = false
            guard saved.draftUID != nil else { return } // not saved there (e.g. no password): the old copy stays
            if saved.accountID == draft.accountID {
                draft.draftUID = saved.draftUID
                draft.lastSaved = Date()
            }
            await model.discardDraft(old)
        }
    }

    /// A card above the text for what the mail carries (video link, meeting): icon, details, its buttons.
    func inviteCard<Content: View, Buttons: View>(icon: String, @ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(Slyy.accent)
            VStack(alignment: .leading, spacing: 2) { content() }
            Spacer()
            buttons().buttonStyle(SlyyOutlineButtonStyle(strong: true, height: 32))
        }.padding(12).background(Slyy.tint).overlay(Rectangle().stroke(Slyy.accent, lineWidth: 1))
    }

    func videoCard(_ v: URL) -> some View {
        inviteCard(icon: SlyyIcon.video) {
            Text("Join video call / Videokonferenz beitreten").font(Slyy.font(14, .semibold))
            VideoLinkField(url: v) { draft.videoURL = $0 }
        } buttons: { Button("Remove") { draft.videoURL = nil } }
    }

    func meetingCard(_ m: MeetingInvite) -> some View {
        inviteCard(icon: "calendar") {
            Text(meetingTitle(m)).font(Slyy.font(14, .semibold))
            Text(m.start.formatted(date: .complete, time: .shortened) + " – " + m.end.formatted(date: .omitted, time: .shortened))
                .font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
            if let v = m.videoURL { VideoLinkField(url: v) { draft.meeting?.videoURL = $0 } }
            Text(MeetingEditor.inviteHint).hint()
        } buttons: {
            if model.hasCalendar { Button("Edit") { editingMeeting = true } }
            Button("Remove") { draft.meeting = nil }
        }
    }

    func meetingTitle(_ m: MeetingInvite) -> String {
        let t = m.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
        return draft.subject.isEmpty ? String(localized: "Meeting") : draft.subject
    }

    /// A new meeting: the subject as title, the next half hour, 30 minutes, with a video link (the mail's own, if it has one).
    func newMeeting() -> MeetingInvite {
        MeetingInvite(title: draft.subject, start: AppModel.nextHalfHour(), minutes: 30, videoURL: draft.videoURL ?? model.newMeetingURL())
    }

    func setMeeting(_ m: MeetingInvite) {
        draft.meeting = m
        // The meeting card shows the link; the mail's own video card would repeat it.
        if let v = m.videoURL, v == draft.videoURL { draft.videoURL = nil }
        if draft.subject.isEmpty { draft.subject = m.title.isEmpty ? String(localized: "Meeting") : m.title }
        editingMeeting = false
    }

    /// Cancel button and Esc: closes an untouched message, else asks; with the question open, Esc keeps editing.
    /// A draft opened from Drafts: Esc keeps the changes in Drafts and closes, without asking.
    func cancelTapped() {
        if confirmClose {
            confirmClose = false
        } else if untouched {
            close()
        } else if editingSavedDraft {
            Task { await saveAndClose() }
        } else {
            focus = nil // so Return answers the question instead of typing a new line
            confirmClose = true
        }
    }

    /// "Save this message as a draft?" in Slyy's own style, over the dimmed editor.
    var closePrompt: some View {
        ZStack {
            Color.black.opacity(0.18).ignoresSafeArea().contentShape(Rectangle()).onTapGesture {}
            VStack(alignment: .leading, spacing: 16) {
                Text("Save this message as a draft?").font(Slyy.font(16, .semibold)).foregroundStyle(Slyy.ink)
                Text("Saved drafts are in the Drafts folder.").font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
                HStack(spacing: 8) {
                    Button("Discard") { Task { await deleteDraft() } }.buttonStyle(SlyyOutlineButtonStyle(danger: true))
                    Spacer(minLength: 16)
                    Button("Keep Editing") { confirmClose = false }.buttonStyle(.slyyOutline)
                    Button("Save Draft") { Task { await saveAndClose() } }
                        .buttonStyle(.slyyPrimary(height: 34)).keyboardShortcut(.defaultAction)
                }
            }.padding(20).frame(maxWidth: 420).background(Color.white).hairlineBorder().padding(24).accessibilityAddTraits(.isModal)
        }.font(Slyy.body)
    }

    var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(draft.attachments.enumerated()), id: \.offset) { i, a in
                    HStack(spacing: 6) {
                        Image(systemName: SlyyIcon.doc).imageScale(.small)
                        Text("\(a.filename) · \(ByteCountFormatter.string(fromByteCount: Int64(a.data.count), countStyle: .file))").lineLimit(1)
                        Button { draft.attachments.remove(at: i) } label: { Image(systemName: "xmark").imageScale(.small) }
                            .buttonStyle(.plain).accessibilityLabel("Remove attachment")
                    }.font(Slyy.font(13)).padding(.horizontal, 10).padding(.vertical, 5).background(Slyy.panel)
                }
                if let attachNotice {
                    Text(attachNotice).font(Slyy.font(12)).foregroundStyle(Slyy.accent).lineLimit(1)
                } else { Text("Drop files anywhere to attach").hint() }
            }.padding(.horizontal, 16).padding(.vertical, 10)
        }.bottomHairline()
    }

    /// The mail as it will be sent (the same HTML), scrolling inside the writer.
    var preview: some View {
        ScrollView {
            MailHTMLView(html: previewHTML ?? "", allowRemoteContent: false, zoom: model.bodyZoom, textSize: Slyy.mailTextSize,
                         onHeight: { previewHeight = min(max($0, 60), 20000) }).frame(height: previewHeight)
        }.frame(maxHeight: .infinity).overlay(alignment: .leading) { Rectangle().fill(Slyy.accent).frame(width: 2) }
        .accessibilityLabel("Preview")
    }

    /// The draft status, Preview / Write (⇧⌘P), and a warning if the mail would go out unencrypted.
    var footer: some View {
        let unencrypted = model.sendingAccount(draft)?.smtp.security == .plain // the server it goes out through
        return HStack(spacing: 12) {
                if let learnRule { learnPrompt(learnRule) } else if draft.recovered {
                    Text("Recovered after Mailr quit unexpectedly").foregroundStyle(Slyy.accent)
                } else if let saved = draft.lastSaved { Text("Draft saved \(saved.formatted(date: .omitted, time: .shortened))") }
                Spacer()
                if unencrypted {
                    Label("Not encrypted: this mail is sent without TLS", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Slyy.danger).lineLimit(1)
                }
                #if os(macOS)
                if !covered { markdownMenu }
                #endif
                Button { previewHTML = previewing ? nil : draft.html } label: {
                    Text(previewing ? LocalizedStringKey("Write") : LocalizedStringKey("Preview")).underline() + Text(verbatim: hasKeyboard ? "  ⇧⌘P" : "").foregroundColor(Slyy.muted)
                }.buttonStyle(.plain).foregroundStyle(Slyy.ink2).keyboardShortcut("p", modifiers: [.command, .shift]).disabled(reviewing)
                .help(previewing ? LocalizedStringKey("Back to writing (⇧⌘P)") : LocalizedStringKey("Preview: the mail as the recipient sees it (⇧⌘P)"))
            }.font(Slyy.font(12)).foregroundStyle(Slyy.muted).padding(.horizontal, 16).padding(.vertical, 8)
            .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
    }

    #if os(macOS)
    /// The formatting `applyMarkdown` and ⌘K offer, with their keys; for the selection in my text.
    var markdownMenu: some View {
        let items: [(LocalizedStringKey, String, MarkdownEdit.Action?)] = [("Bold", "⌘B", .bold), ("Italic", "⌘I", .italic),
            ("Inline code", "⌘E", .code), ("Link", "⌘K", nil), ("Bulleted list", "⇧⌘8", .bullets), ("Numbered list", "⇧⌘7", .numbers),
            ("Quote", "⇧⌘9", .quote), ("Code block", "⌥⌘C", .codeBlock)]
            + (1...4).map { n -> (LocalizedStringKey, String, MarkdownEdit.Action?) in ("Heading \(n)", "⌥⌘\(n)", .heading(n)) }
        return Menu {
            ForEach(items.indices, id: \.self) { i in
                Button { if let a = items[i].2 { applyMarkdown(a) } else { markLink() } } label: { Text(items[i].0) + Text(verbatim: "  " + items[i].1) }
                if i == 3 || i == 7 { Divider() }
            }
        } label: { Text(verbatim: "Markdown") }.menuStyle(.button).buttonStyle(.plain).fixedSize()
        .help("Formatting for the selection; shown formatted in the Preview")
    }
    #endif

    func send(at: Date? = nil) async {
        sending = true
        defer { sending = false }
        await quietAutosave()
        // Wrong recipients are said here, in the writer; then the mail waits its send delay (Stop send).
        if let problem = model.sendProblem(draft) { sendError = problem; stopAutosave = false; return }
        model.queueSend(draft, at: at)
        close(keepingCrashCopy: true) // until the mail is out (`queueSend`)
    }

    /// Stops autosave and waits for a save that is already running.
    func quietAutosave() async {
        stopAutosave = true
        while savingNow { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    func addVideo() {
        draft.videoURL = model.newMeetingURL()
        if draft.subject.isEmpty { draft.subject = String(localized: "Video call") }
    }

    func addAttachment(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            model.errorMessage = String(localized: "Could not read \(url.lastPathComponent).")
            return
        }
        let type = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        draft.attachments.append(OutgoingAttachment(filename: url.lastPathComponent, mimeType: type, data: data))
        attachNotice = String(localized: "Attached: \(url.lastPathComponent)")
    }

    /// Image data from the clipboard or a drop, attached as "Pasted image 1.png" (or under the name it came with);
    /// TIFF and other image types become PNG, off the main thread (see `ClipboardAttachment`).
    func addImage(_ data: Data, type: String, convert: Bool, suggested: String? = nil) {
        Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) { ClipboardAttachment.image(data, type: type, convert: convert) }.value
            guard let image else {
                attachNotice = String(localized: "The image could not be read.")
                return
            }
            let name = ClipboardAttachment.filename(base: String(localized: "Pasted image"), suggested: suggested,
                                                    ext: ClipboardAttachment.fileExtension(image.type),
                                                    existing: draft.attachments.map(\.filename))
            draft.attachments.append(OutgoingAttachment(filename: name, mimeType: image.type.preferredMIMEType ?? "image/png", data: image.data))
            attachNotice = String(localized: "Attached: \(name)")
        }
    }

    /// Saves to Drafts every 10 s while there are unsaved changes. Changes whenever the mail does (or autosave stored it under a new UID).
    var journalKey: Int {
        var h = Hasher()
        h.combine(draft.fingerprint)
        h.combine(draft.draftUID)
        return h.finalize()
    }

    /// Height for my text above a quote: its lines (long ones wrap at ~90 characters), 4 to 14 lines, at the zoom.
    var bodyHeight: CGFloat {
        let lines = draft.body.components(separatedBy: "\n").reduce(0) { $0 + max(1, ($1.count + 89) / 90) }
        return CGFloat(min(max(lines, 4), 14)) * (Slyy.mailTextSize + 8) * CGFloat(model.bodyZoom) + 16
    }

    /// Side inset of the editors: text starts where the preview's (reader's) does, the zoomed margin less the 5 pt line padding.
    func editorInset(_ zoom: CGFloat) -> CGFloat { compact ? 0 : Slyy.mailTextInset(zoom: zoom) - Slyy.mailViewInset - 5 }

    var currentKey: String { draft.contentKey(signature: currentSignature) }

    /// Empty, or exactly as opened (a new mail with only the signature, an unanswered reply): closes without asking.
    /// A draft recovered after a crash always asks, so its text isn't dropped by accident.
    var untouched: Bool { draft.isEmpty || (!draft.recovered && openedKey == currentKey) }

    /// Delete (a saved draft) / Discard: every copy in Drafts goes, the window closes.
    func deleteDraft() async {
        await quietAutosave()
        await model.discardDraft(draft)
        close()
    }

    /// Esc on a saved draft, Save Draft: the latest text into Drafts, then close.
    func saveAndClose() async {
        await quietAutosave()
        await keepInDrafts(draft)
        close()
    }

    /// Saves to Drafts; once it is there, the crash copy is no longer needed.
    func keepInDrafts(_ d: ComposeDraft) async {
        if await model.saveDraft(d).draftUID != nil { DraftJournal.standard.remove(d.id) }
    }

    /// Normal close (saved to Drafts, discarded): the crash copy is not needed. A sent mail keeps it while it waits for its send delay.
    func close(keepingCrashCopy: Bool = false) {
        closed = true
        confirmClose = false
        if !keepingCrashCopy { DraftJournal.standard.remove(draft.id) }
        dismiss()
    }

    func autosave() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard model.autoSave else { continue }
            let fingerprint = draft.fingerprint
            guard !untouched, fingerprint != lastSaved, !sending, !stopAutosave, !savingNow else { continue }
            savingNow = true
            let saved = await model.saveDraft(draft)
            savingNow = false
            // Not when From moved the mail to another account meanwhile (that UID is in the old account's Drafts).
            if saved.accountID == draft.accountID, saved.draftUID != nil || draft.draftUID == nil {
                draft.draftUID = saved.draftUID
                draft.lastSaved = Date()
            }
            lastSaved = fingerprint
        }
    }
}

// MARK: Signature chip (wireframe SignaturesAC: A's chip at the block, C's Auto as one of its options)

extension ComposeView {
    /// The signature the chip asks for (Auto: the rule's, else the From address's default) and its own colour, if any.
    var wantedSignature: (text: String, color: String?) {
        switch draft.signatureChoice ?? .auto {
        case .none: return ("", nil)
        case .id(let id): return (model.signature(id)?.text ?? "", model.signature(id)?.colorHex)
        case .auto:
            if let rule = autoRule.flatMap({ model.signature($0.id) }) { return (rule.text, rule.colorHex) }
            return (defaultSignature, model.signature(defaultID)?.colorHex)
        }
    }

    var defaultID: String? {
        currentIdentity.flatMap { SignatureLibrary.defaultID(for: $0, in: model.sendingAccount(draft)) }
    }

    /// Puts the wanted signature in place of the block, one ⌘Z step back to `previous`. An edited block stays
    /// unless `force` (Replace): false then.
    @discardableResult func putSignature(force: Bool = false, previous: ComposeDraft) -> Bool {
        let old = currentSignature, want = wantedSignature
        draft.signatureColor = want.color ?? model.signatureColorHex
        guard want.text != old || force else { return true }
        guard force || !draft.signatureEdited(old) else { return false }
        #if os(macOS)
        // The swap resets my text, which sent the cursor to its end: it stays where it was (e.g. a reply's first line).
        let caret = bodyTextView()?.selectedRange()
        defer { DispatchQueue.main.async { if let caret, let tv = bodyTextView(), NSMaxRange(caret) <= tv.string.utf16.count { tv.setSelectedRange(caret) } } }
        #endif
        draft.swapSignature(old, want.text, force: force)
        let (body, text, choice) = (previous.body, previous.signatureText, previous.signatureChoice)
        undoManager?.registerUndo(withTarget: model) { _ in
            MainActor.assumeIsolated { (draft.body, draft.signatureText, draft.signatureChoice) = (body, text, choice) }
        }
        return true
    }

    /// Auto: the rules' pick (else the default) goes in at once while the block is as it was put in; an edited block
    /// stays and Auto stops following, without asking.
    func followAuto() async {
        let mine = HTMLText.splitSignature(draft.body).text
        let context = SignatureContext(
            from: currentIdentity?.email ?? "", recipients: recipients.map(\.address),
            kind: draft.inReplyTo == nil && draft.quoted.isEmpty ? .new : .reply,
            language: model.signatureRules.contains { !$0.language.isEmpty } ? AppModel.language(of: mine) : nil,
            signatures: model.signatures)
        autoRule = await model.signatureChooser.choose(context)
        if draft.signatureChoice == nil { putSignature(previous: draft) }
    }

    var recipients: [EmailAddress] { EmailAddress.parseList([draft.to, draft.cc, draft.bcc].joined(separator: ", ")) }

    /// A pick in the chip's menu or by ⌃⌥⌘0…9 (Auto off for this mail, except Auto itself). An edited block asks
    /// first; a signature picked by hand may become a rule for the first recipient's domain.
    func pick(_ choice: SignatureChoice, replace: Bool = false) {
        let previous = draft
        draft.signatureChoice = choice == .auto ? nil : choice
        pendingPick = nil
        guard putSignature(force: replace, previous: previous) else {
            draft.signatureChoice = previous.signatureChoice
            pendingPick = choice
            return
        }
        learnRule = nil
        if case .id(let id) = choice, let domain = recipients.first?.domain, !domain.isEmpty,
           !model.signatureRules.contains(where: { $0.recipient.lowercased() == "@" + domain && $0.signatureID == id }) {
            learnRule = (id, domain)
        }
    }

    /// "Signature: Auto · Simplify-ERP™ · short ▾" in the signature's colour, under my text; its menu and ⌃⌥⌘0…9.
    var signatureChip: some View {
        let pinned = Array(model.signatures.filter(\.pinned).prefix(9)), choice = draft.signatureChoice
        let rest = model.signatures.filter { s in !pinned.contains { $0.id == s.id } }
        let autoName = autoRule.flatMap { model.signature($0.id)?.name } ?? model.signature(defaultID)?.name
            ?? (defaultSignature.isEmpty ? String(localized: "No signature") : String(localized: "Default"))
        return Menu {
            Toggle(isOn: Binding(get: { choice == nil }, set: { _ in pick(.auto) })) {
                Text("Auto · \(autoName)") + Text(verbatim: "  ⌃⌥⌘0")
                Text(autoRule?.reason ?? String(localized: "the From address's default"))
            }
            Divider()
            ForEach(Array(pinned.enumerated()), id: \.element.id) { n, s in signatureToggle(s, key: "  ⌃⌥⌘\(n + 1)") }
            if rest.count > 8 {
                ForEach(Array(Set(rest.map(\.brand))).sorted(), id: \.self) { brand in
                    Menu(brand.isEmpty ? String(localized: "No brand") : brand) {
                        ForEach(rest.filter { $0.brand == brand }) { signatureToggle($0) }
                    }
                }
            } else { ForEach(rest) { signatureToggle($0) } }
            Divider()
            Toggle("No signature", isOn: Binding(get: { choice == SignatureChoice.none }, set: { _ in pick(.none) }))
            Button("Edit signatures…") {
                #if os(macOS)
                model.settingsRequest = .signatures
                openSettings()
                #else
                editingSignatures = true
                #endif
            }
        } label: {
            HStack(spacing: 4) {
                if choice == nil { Text("Signature: Auto · \(autoName)") } else if case .id(let id)? = choice {
                    Text("Signature: \(model.signature(id)?.name ?? "")")
                } else { Text("Signature: none") }
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }.font(Slyy.font(12)).foregroundStyle(Color(sixDigitHex: draft.signatureColor ?? "") ?? Slyy.muted)
        }.menuStyle(.button).buttonStyle(.plain).fixedSize().disabled(previewing)
        .help("The signature of this mail. Auto picks by your rules, else the From address's default.")
        .background {
            hiddenShortcut("Auto signature", KeyboardShortcut("0", modifiers: [.command, .option, .control])) { pick(.auto) }
            ForEach(Array(pinned.enumerated()), id: \.element.id) { n, s in
                let key = KeyEquivalent(Character("\(n + 1)"))
                hiddenShortcut("", KeyboardShortcut(key, modifiers: [.command, .option, .control])) { pick(.id(s.id)) }
            }
        }
    }

    func signatureToggle(_ s: Signature, key: String = "") -> some View {
        Toggle(isOn: Binding(get: { draft.signatureChoice == .id(s.id) }, set: { _ in pick(.id(s.id)) })) {
            Text(verbatim: s.name) + Text(verbatim: s.language.isEmpty ? key : " · \(s.language.uppercased())\(key)")
        }
    }

    /// "Always use “…” for @domain? Add rule ×" in the footer after a pick by hand; it puts the rule on top.
    func learnPrompt(_ learn: (id: String, domain: String)) -> some View {
        HStack(spacing: 8) {
            Text("Always use “\(model.signature(learn.id)?.name ?? "")” for @\(learn.domain)?").lineLimit(1)
            Button("Add rule") {
                model.signatureRules.insert(SignatureRule(recipient: "@" + learn.domain, signatureID: learn.id), at: 0)
                learnRule = nil
            }.buttonStyle(.plain).underline().foregroundStyle(Slyy.accent)
            Button { learnRule = nil } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
    }

    #if os(macOS)
    /// Draws the signature block of my text in its colour, as display-only attributes: the text itself stays plain.
    func colorSignature() {
        func textViews(_ v: NSView) -> [NSTextView] { (v as? NSTextView).map { [$0] } ?? v.subviews.flatMap(textViews) }
        guard let root = NSApp.keyWindow?.contentView,
              let tv = textViews(root).first(where: { $0.string == draft.body && $0.isEditable }),
              let lm = tv.layoutManager else { return }
        let text = draft.body as NSString, block = text.range(of: "\n" + ComposeDraft.signatureDelimiter)
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: text.length))
        guard block.location != NSNotFound, let color = Color(sixDigitHex: draft.signatureColor ?? "") else { return }
        let range = NSRange(location: block.location + 1, length: text.length - block.location - 1)
        lm.addTemporaryAttribute(.foregroundColor, value: NSColor(color), forCharacterRange: range)
    }
    #endif
}

/// Recipient row: label, chips for complete addresses, a text field for the one being typed, suggestions below.
struct AddressField<Trailing: View>: View {
    @Environment(AppModel.self) private var model
    let label: LocalizedStringKey
    @Binding var text: String
    var focus: FocusState<ComposeView.Field?>.Binding
    let field: ComposeView.Field
    @ViewBuilder var trailing: () -> Trailing
    /// The suggestion ↑/↓ move to; Return or Tab takes it.
    @State private var highlighted = 0
    /// The body reads `suggestions` several times per redraw: the contacts are searched once per text typed.
    @State private var memo = SuggestionMemo()
    /// The chip Backspace or a click selected (highlighted): the next Backspace/Delete removes it, other keys deselect.
    @State private var selected: Int?

    /// Contacts matching what is being typed (none once it is exactly one of them).
    var suggestions: [EmailAddress] {
        guard editing, !current.isEmpty else { return [] }
        return memo.value(for: current) { AddressEntry.offered(model.contacts.suggestions(for: $0), current: $0) }
    }

    var editing: Bool { focus.wrappedValue == field }

    /// Finished addresses; while the field isn't being edited every entry is one (e.g. a reply's prefilled To).
    var chipTexts: [String] { editing ? AddressEntry.chips(text) : AddressEntry.entries(text) }

    var chips: [EmailAddress] { chipTexts.map { EmailAddress.parseList($0).first ?? EmailAddress(name: "", address: $0) } }

    var current: String { editing ? (AddressEntry.tokens(text).last ?? "") : "" }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(label).foregroundStyle(Slyy.muted).frame(width: 56, alignment: .leading)
                // Chips and the typing field flow on one line and wrap, the cursor right after the last chip.
                AddressFlow(spacing: 6) {
                    ForEach(Array(chips.enumerated()), id: \.offset) { i, a in
                        HStack(spacing: 6) {
                            Text(a.name.isEmpty ? a.address : a.name).lineLimit(1)
                            if !a.name.isEmpty { Text(a.address).font(Slyy.font(12)).foregroundStyle(Slyy.muted).lineLimit(1) }
                            Button { remove(at: i) } label: { Image(systemName: "xmark").imageScale(.small) }
                                .buttonStyle(.plain).accessibilityLabel("Remove \(a.address)")
                        }.padding(.horizontal, 8).padding(.vertical, 4)
                        .background(i == selected ? Slyy.tint : a.isValid ? Slyy.panel : Slyy.orangeTint)
                        .overlay(Rectangle().stroke(i == selected ? Slyy.accent : .clear, lineWidth: 1))
                        .help(a.isValid ? a.headerValue : String(localized: "Not a complete address"))
                        .onTapGesture {
                            // Selected, with the keys going to this field (its entries all stay chips).
                            if !editing { text = AddressEntry.commit(text) }
                            focus.wrappedValue = field
                            selected = i
                        }
                    }
                    TextField("", text: Binding(get: { current }, set: { setCurrent($0) }))
                        .textFieldStyle(.plain).focused(focus, equals: field).onKeyPress(phases: .down, action: chipKey)
                        .onSubmit { if !ContactSuggestions.take(suggestions, at: highlighted, pick) { text = AddressEntry.commit(text) } }
                        .contactSuggestionKeys(suggestions, highlighted: $highlighted, query: current, pick: pick)
                        .serverField(email: true, onMac: false).frame(minWidth: 140)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).onTapGesture { focus.wrappedValue = field }
                trailing()
            }.onChange(of: editing) { _, now in
                guard !now else { return }
                selected = nil
                text = AddressEntry.entries(text).joined(separator: ", ") // tidy when leaving the field
            }.padding(.horizontal, 16).padding(.vertical, 8)
            let shown = suggestions
            if !shown.isEmpty {
                ContactSuggestions(suggestions: shown, highlighted: $highlighted, pick: pick).padding(.leading, 82).padding(.bottom, 6)
            }
        }.bottomHairline()
    }

    func setCurrent(_ value: String) { text = AddressEntry.typing(value, chips: chipTexts) }

    /// Backspace (a Mac sends `.deleteForward`, U+007F; an iPad keyboard `.delete`) or Delete selects the last chip,
    /// then removes the selected one; any other key (typing, moving the cursor) deselects and keeps its meaning.
    func chipKey(_ press: KeyPress) -> KeyPress.Result {
        let delete = [KeyEquivalent.delete, .deleteForward].contains(press.key)
        switch delete ? AddressEntry.deleteKey(selected: selected, chips: chipTexts.count, current: current) : .ignore {
        case .ignore:
            selected = nil
            return .ignored
        case .select(let i): selected = i
        case .remove(let i): remove(at: i)
        }
        return .handled
    }

    func remove(at index: Int) {
        var list = chipTexts
        selected = nil
        guard list.indices.contains(index) else { return }
        list.remove(at: index)
        text = editing ? AddressEntry.join(list, current: current) : list.joined(separator: ", ")
    }

    func pick(_ a: EmailAddress) { text = AddressEntry.join(chipTexts + [a.headerValue], current: "") }
}

/// The suggestions of the last query, kept until the query changes (`AddressField`).
final class SuggestionMemo {
    private var query: String?
    private var result: [EmailAddress] = []

    func value(for query: String, _ compute: (String) -> [EmailAddress]) -> [EmailAddress] {
        if query != self.query { self.query = query; result = compute(query) }
        return result
    }
}

/// The contacts offered under an address input, in the writer and the event editor. The highlighted row is the one
/// ↑/↓ move to and Return/Tab take (`contactSuggestionKeys` on the text field); hovering a row highlights it.
struct ContactSuggestions: View {
    let suggestions: [EmailAddress]
    @Binding var highlighted: Int
    var pick: (EmailAddress) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(suggestions.enumerated()), id: \.element.id) { i, s in
                Button { pick(s) } label: {
                    HStack(spacing: 6) {
                        Text(s.name.isEmpty ? s.address : s.name).font(Slyy.font(14, .semibold))
                        if !s.name.isEmpty { Text(s.address).font(Slyy.font(13)).foregroundStyle(Slyy.ink2) }
                        Spacer()
                    }.padding(.horizontal, 10).padding(.vertical, 8).background(i == highlighted ? Slyy.tint : Color.white)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).onHover { inside in if inside { highlighted = i } }
            }
        }.frame(maxWidth: 420).overlay(Rectangle().stroke(Slyy.lineStrong, lineWidth: 1))
    }

    /// Return or Tab: picks the highlighted suggestion; false when none shows (the field then does its own thing).
    static func take(_ suggestions: [EmailAddress], at highlighted: Int, _ pick: (EmailAddress) -> Void) -> Bool {
        guard suggestions.indices.contains(highlighted) else { return false }
        pick(suggestions[highlighted])
        return true
    }
}

extension View {
    /// Keys for ContactSuggestions on the address field: ↑/↓ move the highlight (only while suggestions show; else the keys keep their
    /// meaning), Tab takes it; a new `query` starts again at the first row. Return goes through onSubmit with `ContactSuggestions.take`.
    func contactSuggestionKeys(_ suggestions: [EmailAddress], highlighted: Binding<Int>, query: String,
                               pick: @escaping (EmailAddress) -> Void) -> some View {
        func move(_ step: Int) -> KeyPress.Result {
            let count = suggestions.count
            guard count > 0 else { return .ignored }
            highlighted.wrappedValue = (highlighted.wrappedValue + step + count) % count
            return .handled
        }
        return onKeyPress(.downArrow) { move(+1) }.onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.tab) { ContactSuggestions.take(suggestions, at: highlighted.wrappedValue, pick) ? .handled : .ignored }
            .onChange(of: query) { _, _ in highlighted.wrappedValue = 0 }
    }
}

/// Left-to-right flow that wraps; the last item (the typing field) takes the rest of its line unless `lastFills` is off.
struct AddressFlow: Layout {
    var spacing: CGFloat = 6
    var lastFills = true

    /// The line breaking itself is ChipFlow.lines (unit-tested in the library); here only sizes and heights.
    private func rows(_ width: CGFloat, _ subviews: Subviews) -> [(range: Range<Int>, height: CGFloat)] {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        return ChipFlow.lines(widths: sizes.map { Double($0.width) }, available: Double(width), spacing: Double(spacing), lastMinWidth: lastFills ? 140 : 0)
            .map { r in (r, r.map { sizes[$0].height }.max() ?? 0) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let r = rows(width, subviews)
        return CGSize(width: width, height: r.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, r.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.range {
                let s = subviews[i].sizeThatFits(.unspecified)
                let isLast = lastFills && i == subviews.count - 1
                let w = isLast ? max(140, bounds.maxX - x) : min(s.width, bounds.width)
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - s.height) / 2), proposal: ProposedViewSize(width: w, height: s.height))
                x += w + spacing
            }
            y += row.height + spacing
        }
    }
}

/// The video link on a writer card, editable. Only a full http(s) link is taken; else a hint shows, the last valid link stays.
struct VideoLinkField: View {
    let url: URL
    var onChange: (URL) -> Void
    @State private var text: String
    @State private var invalid = false

    init(url: URL, onChange: @escaping (URL) -> Void) {
        self.url = url
        self.onChange = onChange
        _text = State(initialValue: url.absoluteString)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            TextField("https://…", text: $text)
                .textFieldStyle(.plain).font(Slyy.mono(12)).foregroundStyle(Slyy.ink).padding(.horizontal, 6)
                .padding(.vertical, 4).background(Color.white).hairlineBorder(invalid ? Slyy.danger : Slyy.line)
                .serverField(onMac: false).onChange(of: text) { _, t in take(t) }.onSubmit { take(text) }.onChange(of: url) { _, new in
                    // Changed elsewhere (the meeting editor): show the new link.
                    if JitsiRoom.parseLink(text) != new { text = new.absoluteString; invalid = false }
                }.accessibilityLabel("Video link")
            if invalid {
                Text("Enter a full link, e.g. https://…")
                    .font(Slyy.font(12)).foregroundStyle(Slyy.danger)
            }
        }.frame(maxWidth: 520, alignment: .leading)
    }

    func take(_ t: String) {
        guard let u = JitsiRoom.parseLink(t) else {
            invalid = true
            return
        }
        invalid = false
        if u != url { onChange(u) }
    }
}

/// "Add meeting invitation": title, day, start, length and an optional video link for the meeting this mail invites to.
struct MeetingEditor: View {
    @State var meeting: MeetingInvite
    @State private var withVideo: Bool
    let isNew: Bool
    let newVideoURL: () -> URL
    var onDone: (MeetingInvite) -> Void
    var onCancel: () -> Void

    init(meeting: MeetingInvite, isNew: Bool, newVideoURL: @escaping () -> URL, onDone: @escaping (MeetingInvite) -> Void, onCancel: @escaping () -> Void) {
        _meeting = State(initialValue: meeting)
        _withVideo = State(initialValue: meeting.videoURL != nil || isNew)
        self.isNew = isNew
        self.newVideoURL = newVideoURL
        self.onDone = onDone
        self.onCancel = onCancel
    }

    static let inviteHint: LocalizedStringKey = "Everyone in To and Cc is invited. Saved in your calendar when you send."

    var durations: [Int] {
        var list = [15, 30, 45, 60, 90, 120]
        if !list.contains(meeting.minutes) { list.append(meeting.minutes); list.sort() }
        return list
    }

    static func durationText(_ minutes: Int) -> String {
        let f = DateComponentsFormatter()
        f.allowedUnits = [.hour, .minute]
        f.unitsStyle = .short
        return f.string(from: TimeInterval(minutes * 60)) ?? "\(minutes)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "Add meeting invitation" : "Meeting invitation").font(Slyy.font(16, .semibold))
            row("Title") {
                TextField("Title", text: $meeting.title).textFieldStyle(SlyyFieldStyle(padding: 8))
            }
            HStack(spacing: 10) {
                row("Date") { DatePicker("Date", selection: $meeting.start, displayedComponents: [.date]).boxedControl() }
                row("Starts") { DatePicker("Starts", selection: $meeting.start, displayedComponents: [.hourAndMinute]).boxedControl() }
            }
            row("Duration") {
                Picker("Duration", selection: $meeting.minutes) {
                    ForEach(durations, id: \.self) { m in Text(Self.durationText(m)).tag(m) }
                }.boxedControl()
            }
            Toggle(isOn: $withVideo) { Text("Video link").font(Slyy.font(14)) }.toggleStyle(SlyySwitchStyle())
            Text(Self.inviteHint).hint().fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(.slyyOutline).keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Done") {
                    var m = meeting
                    m.videoURL = withVideo ? (m.videoURL ?? newVideoURL()) : nil
                    onDone(m)
                }.buttonStyle(.slyyPrimary(height: 34)).keyboardShortcut(.defaultAction)
            }
        }.font(Slyy.body).foregroundStyle(Slyy.ink).tint(Slyy.accent).padding(18)
        #if os(macOS)
        .frame(width: 360)
        #else
        .frame(minWidth: 320).presentationDetents([.medium, .large])
        #endif
        .background(Color.white)
    }

    func row<Content: View>(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        settingsField(title, font: Slyy.font(12), color: Slyy.muted, spacing: 4, content: content)
    }
}

#if os(macOS)
/// Esc anywhere in the editor's window calls `onEscape`, also while the cursor is in the text (an NSTextView keeps Esc for word completion,
/// so the Cancel button's shortcut wouldn't fire). ⌘V in the mail text asks `onPaste` first: true means it attached what is on the
/// clipboard (an image) or pasted rich text as Markdown; false leaves the key to the text view, so plain text pastes as always (the Edit
/// menu's Paste, ⇧⌘V and ⌘K are not touched). ⌘B, ⌘I, ⌘E, ⇧⌘8, ⇧⌘7, ⇧⌘9, ⌥⌘C and ⌥⌘1 … ⌥⌘4 go to `onMarkdown` before any menu sees them; false (not in my text) passes them
/// on. ⇧⌘7 / ⇧⌘8 / ⇧⌘9 and ⌥⌘1 … ⌥⌘4 by key position: the shifted character differs by layout ("&" / "*" US, "/" / "(" German). Popovers and sheets are other
/// windows and keep their own keys; so does text being composed in an input method.
struct WriterKeyCatcher: NSViewRepresentable {
    var onEscape: () -> Void
    var onPaste: () -> Bool
    var onMarkdown: (MarkdownEdit.Action) -> Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.start()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { context.coordinator.keys = self }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) { coordinator.stop() }

    func makeCoordinator() -> Coordinator { Coordinator(keys: self) }

    final class Coordinator {
        weak var view: NSView?
        var keys: WriterKeyCatcher // the latest closures (updateNSView)
        private var monitor: Any?

        init(keys: WriterKeyCatcher) { self.keys = keys }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.view?.window, event.window === window, window.attachedSheet == nil else { return event }
                let text = window.firstResponder as? NSTextView
                if text?.hasMarkedText() == true { return event }
                let mods = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
                if event.keyCode == 53, mods.isEmpty {
                    self.keys.onEscape()
                    return nil
                }
                // ⌘V in my text or the quote, not in a field (To, Subject: there a copied file's name is wanted).
                if mods == .command, event.charactersIgnoringModifiers == "v", let text, text.isEditable, !text.isFieldEditor,
                   self.keys.onPaste() {
                    return nil
                }
                let key = event.charactersIgnoringModifiers?.lowercased()
                let action: MarkdownEdit.Action? = mods == .command ? (key == "b" ? .bold : key == "i" ? .italic : key == "e" ? .code : nil)
                    : mods == [.command, .shift] ? ([28: .bullets, 26: .numbers, 25: .quote] as [UInt16: MarkdownEdit.Action])[event.keyCode] // 8, 7, 9
                    : mods == [.command, .option] ? (key == "c" ? .codeBlock : [18, 19, 20, 21].firstIndex(of: event.keyCode).map { .heading($0 + 1) }) : nil // 1 … 4
                if let action, self.keys.onMarkdown(action) { return nil }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { stop() }
    }
}
#endif

#if os(iOS)
/// Photos are sent as JPEG, at most 2560 px on the long side (a 12 MP original would make mails of 5 MB and more).
enum PhotoAttachment {
    static let maxSide: CGFloat = 2560

    static func jpeg(_ image: UIImage) -> Data? {
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height, 1))
        let target = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        return resized.jpegData(compressionQuality: 0.82)
    }
}

/// System camera for "Take Photo".
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
#endif
