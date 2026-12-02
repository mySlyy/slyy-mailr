import SwiftUI
import SlyyMailKit

/// Value of the "Message" window: one message on its own (double-click a message's header, or "Open in New Window").
struct SingleMessage: Codable, Hashable {
    let summary: MessageSummary
}

/// A conversation in its own window (double-click a message in the list), oldest first: the newest message and the
/// newest unread ones open, older ones folded (a click unfolds them), each open one with Reply / Reply all / Forward.
/// ⌘R, ⇧⌘R (Reply all), ⌘F answer the newest message; ⌘+ / ⌘− change the text size.
/// With `single`, just that one message.
struct ThreadWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let summary: MessageSummary
    var single = false
    @State private var messages: [MessageSummary] = []
    @State private var bodies: [String: ParsedMessage] = [:]
    /// Messages whose body could not be loaded: "Couldn't load this mail · Try again" instead of a spinner.
    @State private var failed: Set<String> = []
    /// Messages shown open; the others are one folded line each (every open one is a web view).
    @State private var unfolded: Set<String> = []
    @State private var loading = true
    /// Bodies being fetched (one fetch per message), and the fetches started by a click (unfold, Try again): the
    /// window cancels them when it closes; those it started by itself end with its `.task`.
    @State private var fetching: Set<String> = []
    @State private var clickLoads: [String: Task<Void, Never>] = [:]
    /// Whole messages fetched for their large inline images (`AppModel.bodyWithInlineImages`); cancelled on close.
    @State private var imageLoads: [Task<Void, Never>] = []
    /// The reply is written in a sheet on this window, not on the main window behind it.
    @State private var draft: ComposeDraft?
    /// The account shown when the window opened. After switching accounts its messages are not shown: their UIDs
    /// mean nothing in the other account, and replies would go out from it.
    @State private var accountID: UUID?

    func compose(_ kind: ComposeKind) {
        model.compose(kind, among: messages) // a reply's original is one of this window's messages
        draft = model.composeDraft
        model.composeDraft = nil
    }

    /// What Flag, Archive and Trash act on: the conversation's mail, without my copies in Sent (unless that is all).
    var targets: [MessageSummary] {
        let sent = model.folders.first { $0.specialUse == .sent }?.serverPath
        let own = messages.filter { $0.folder != sent }
        return own.isEmpty ? messages : own
    }

    var latest: ParsedMessage? { messages.last.flatMap { bodies[$0.id] } }

    var body: some View {
        if let accountID, accountID != model.account?.id {
            VStack(spacing: 6) {
                Text("This conversation belongs to another account.").font(Slyy.font(15, .semibold))
                Text("Switch back to that account to read and answer it.").foregroundStyle(Slyy.muted)
            }
            .font(Slyy.body)
            .foregroundStyle(Slyy.ink)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.white)
            .navigationTitle(summary.subject)
        } else {
            conversation
        }
    }

    var conversation: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    // Subject left, Reply · Reply all · Forward (newest message) right of it.
                    HStack(alignment: .center, spacing: 6) {
                        Text(MessageBody.displaySubject(summary.subject))
                            .font(Slyy.font(22, .semibold))
                            .textSelection(.enabled)
                        if !single, messages.count > 1 {
                            Text("\(messages.count) messages").font(Slyy.font(12)).foregroundStyle(Slyy.muted).padding(.leading, 6)
                        }
                        Spacer(minLength: 16)
                    }
                    // The same actions as the reader: Reply · Reply all · Forward (newest message), then read/unread (U),
                    // Flag, Archive, Move to Trash for the whole conversation, as on its row in the list (by click only: # deletes
                    // one mail, never a whole conversation).
                    HStack(spacing: 4) {
                        ReplyButtons(shortcuts: true, forwarding: messages.last.map { model.completing.contains($0.id) } ?? false) { k in
                            // The newest message, or just the text selected in it; a forward loads its attachments first.
                            if let m = latest, let s = messages.last { model.answer(k, m, of: s, present: compose) }
                        }
                            .disabled(latest == nil)
                        Spacer(minLength: 16)
                        MessageListActions(list: targets, trashShortcut: nil,
                                           flagged: { flag, on in
                                               for i in messages.indices where targets.contains(where: { $0.id == messages[i].id }) {
                                                   if on { messages[i].flags.insert(flag) } else { messages[i].flags.remove(flag) }
                                               }
                                           }, gone: { dismiss() })
                            .disabled(messages.isEmpty)
                    }
                    .buttonStyle(.slyyOutline)
                    if loading {
                        ProgressView().controlSize(.small)
                    }
                    ForEach(messages) { m in
                        ThreadMessage(summary: m, parsed: bodies[m.id], onCompose: compose, single: single,
                                      open: single || unfolded.contains(m.id), onUnfold: { unfolded.insert(m.id); loadOnClick(m) },
                                      failed: failed.contains(m.id), onRetry: { loadOnClick(m) })
                    }
                }
                .padding(Slyy.mailColumnPadding)
                .mailColumn(zoom: model.bodyZoom) // the reader's column: centred, widening with ⌘+
            }
        }
        .background(Color.white)
        .foregroundStyle(Slyy.ink)
        .font(Slyy.body)
        .navigationTitle(summary.subject)
        .sheet(item: $draft, onDismiss: { model.openNextRecovered() }) { d in
            ComposeView(draft: d).environment(model)
        }
        .task(id: summary.id) {
            if accountID == nil { accountID = model.account?.id }
            loading = true
            let r = await model.conversationForWindow(summary, single: single)
            messages = r.messages
            unfolded = r.unfolded
            loading = false
            // Shown at once; the open messages' bodies follow one by one, newest first, each as soon as it is there.
            for m in AppModel.windowLoadOrder(messages, unfolded: unfolded) {
                if Task.isCancelled { return }
                await load(m)
            }
        }
        .onDisappear {
            for t in clickLoads.values { t.cancel() }
            clickLoads = [:]
            for t in imageLoads { t.cancel() }
            imageLoads = []
        }
    }

    /// A message unfolded by a click, or Try again: its body loads now, beside what the window loads by itself.
    func loadOnClick(_ m: MessageSummary) {
        clickLoads[m.id] = Task {
            await load(m)
            clickLoads[m.id] = nil
        }
    }

    /// Loads one body unless it is there or on its way; a failure (or `bodyTimeout`) shows Try again.
    func load(_ m: MessageSummary) async {
        guard bodies[m.id] == nil, !fetching.contains(m.id) else { return }
        fetching.insert(m.id)
        failed.remove(m.id)
        let p = await model.windowBody(m)
        fetching.remove(m.id)
        if Task.isCancelled { return } // the window closed
        guard let p else {
            failed.insert(m.id)
            return
        }
        bodies[m.id] = p
        if !p.pendingInlineImages.isEmpty { // the text is shown; its large inline images follow
            imageLoads.append(Task {
                if let full = await model.bodyWithInlineImages(m, p), !Task.isCancelled { bodies[m.id] = full }
            })
        }
    }
}

/// One message in the thread window: header (a click on the sender line shows the mail's headers), then the body.
/// Folded: just the header line with the first words; a click on it unfolds the message.
struct ThreadMessage: View {
    let summary: MessageSummary
    let parsed: ParsedMessage?
    var onCompose: (ComposeKind) -> Void = { _ in }
    /// Shown in a window of its own already (no "Open in New Window", no double-click).
    var single = false
    var open = true
    var onUnfold: () -> Void = {}
    /// Its body could not be loaded.
    var failed = false
    var onRetry: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Folded: a click on the line unfolds it (the same header view either way, so shown details stay).
            MessageHeaderRow(summary: summary, parsed: parsed, open: open, onFold: open ? nil : onUnfold, single: single, onCompose: onCompose)
            if open {
                if let p = parsed {
                    MessageBodyBlock(summary: summary, parsed: p, spacing: 10, onCompose: onCompose)
                } else if failed {
                    BodyLoadFailed(retry: onRetry)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
        }
        .padding(open ? 14 : 0)
        .hairlineBorder()
    }
}
