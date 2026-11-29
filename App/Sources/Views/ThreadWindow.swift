import SwiftUI
import SlyyMailKit

/// Value of the "Message" window: one message on its own (double-click a message's header, or "Open in New Window").
struct SingleMessage: Codable, Hashable {
    let summary: MessageSummary
}

/// A conversation in its own window (double-click a message in the list): every message open, oldest first,
/// each with Reply / Reply all / Forward. ⌘R, ⇧⌘R (Reply all), ⌘F answer the newest message; ⌘+ / ⌘− change the text size.
/// With `single`, just that one message.
struct ThreadWindow: View {
    @Environment(AppModel.self) private var model
    let summary: MessageSummary
    var single = false
    @State private var messages: [MessageSummary] = []
    @State private var bodies: [String: ParsedMessage] = [:]
    @State private var loading = true
    /// The reply is written in a sheet on this window, not on the main window behind it.
    @State private var draft: ComposeDraft?

    func compose(_ kind: ComposeKind) {
        model.compose(kind)
        draft = model.composeDraft
        model.composeDraft = nil
    }

    var latest: ParsedMessage? { messages.last.flatMap { bodies[$0.id] } }
    /// The newest message, or just the text selected in it.
    var latestQuoted: ParsedMessage? { latest.map { model.quoted($0, id: messages.last?.id) } }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Subject left, Reply · Reply all · Forward (newest message) right of it.
                    HStack(alignment: .center, spacing: 6) {
                        Text(MessageBody.displaySubject(summary.subject))
                            .font(Slyy.font(22, .semibold))
                            .textSelection(.enabled)
                        if !single, messages.count > 1 {
                            Text("\(messages.count) messages").font(Slyy.font(12)).foregroundStyle(Slyy.muted).padding(.leading, 6)
                        }
                        Spacer(minLength: 16)
                        Group {
                            Button("Reply") { if let m = latestQuoted { compose(.reply(m)) } }
                                .keyboardShortcut("r", modifiers: .command)
                            Button("Reply all") { if let m = latestQuoted { compose(.replyAll(m)) } }
                                .keyboardShortcut("r", modifiers: [.command, .shift])
                            Button("Forward") { if let m = latestQuoted { compose(.forward(m)) } }
                                .keyboardShortcut("f", modifiers: .command)
                        }
                        .buttonStyle(.slyyOutline)
                        .disabled(latest == nil)
                    }
                    if loading {
                        ProgressView().controlSize(.small)
                    }
                    ForEach(messages) { m in
                        ThreadMessage(summary: m, parsed: bodies[m.id], onCompose: compose, single: single)
                    }
                }
                .padding(24)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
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
            loading = true
            if single {
                messages = [summary]
                if let p = await model.body(of: summary) { bodies = [summary.id: p] }
            } else {
                let r = await model.conversationForWindow(summary)
                messages = r.messages
                bodies = r.bodies
            }
            loading = false
        }
    }
}

/// One message in the thread window: header (a click on the sender line shows the mail's headers), then the body.
struct ThreadMessage: View {
    let summary: MessageSummary
    let parsed: ParsedMessage?
    var onCompose: (ComposeKind) -> Void = { _ in }
    /// Shown in a window of its own already (no "Open in New Window", no double-click).
    var single = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            MessageHeaderRow(summary: summary, parsed: parsed, single: single, onCompose: onCompose)
            if let p = parsed {
                MessageBodyBlock(summary: summary, parsed: p, spacing: 10, onCompose: onCompose)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding(14)
        .hairlineBorder()
    }
}
