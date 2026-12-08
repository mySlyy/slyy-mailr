import SwiftUI
import SlyyMailKit

/// Value of the "Attached Mail" window (Mac): the mail stays with the model (`keepAttachedMail`), not in the saved state.
struct AttachedMailRef: Codable, Hashable {
    let id: UUID
    let filename: String
}

/// A mail attached to a mail (message/rfc822, .eml), read in Mailr: its sender, recipients, date, body and its own attachments (an attached
/// mail in it opens the same way). Read only; its chip's Save… keeps the .eml. Parsed off the main thread, once.
struct AttachedMailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// nil: no longer kept (the app was restarted since the window was opened).
    let attachment: Attachment?
    let title: String
    @State private var parsed: ParsedMessage?
    @State private var rendered: RenderedMessage?
    @State private var allowImages = false

    var body: some View {
        Group {
            if let p = parsed, let r = rendered {
                mail(p, r)
            } else if attachment == nil {
                emptyPane("envelope", .system(size: 28), Text("This attached mail is no longer open. Open it again from its message."))
                    .padding(24)
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
        }.background(Color.white).foregroundStyle(Slyy.ink).navigationTitle(parsed.map { MessageBody.subjectLine($0.subject) } ?? title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        #endif
        .task {
            guard parsed == nil, let data = attachment?.data else { return }
            let shown = await Task.detached(priority: .userInitiated) { () -> (ParsedMessage, RenderedMessage) in
                let p = ParsedMessage(data: data)
                return (p, RenderedMessage(p))
            }.value
            parsed = shown.0
            rendered = shown.1
        }
    }

    func mail(_ p: ParsedMessage, _ r: RenderedMessage) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                MailHeader(parsed: p)
                if !r.files.isEmpty { AttachmentChips(attachments: r.files) }
                if r.hasRemoteContent && !allowImages { RemoteImagesBanner { allowImages = true } }
            }.padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 8).mailColumn(zoom: model.bodyZoom)
            MailHTMLView(html: r.html, allowRemoteContent: allowImages, zoom: model.bodyZoom, measure: Slyy.mailMeasure)
                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.horizontal, Slyy.mailViewInset)
        }
    }
}

/// A mail whose body didn't load (error, timeout): says so and offers Try again, not an endless spinner. `large`: whole pane.
struct BodyLoadFailed: View {
    var detail: String = ""
    var large = false
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            if large { Image(systemName: "exclamationmark.triangle").font(.system(size: 28)).foregroundStyle(Slyy.lineStrong) }
            HStack(spacing: 6) {
                Text("Couldn't load this mail").foregroundStyle(Slyy.muted)
                Text(verbatim: "·").foregroundStyle(Slyy.muted)
                Button("Try again", action: retry).buttonStyle(.plain).foregroundStyle(Slyy.accent)
            }
            if !detail.isEmpty {
                Text(detail).font(Slyy.font(12)).foregroundStyle(Slyy.muted).multilineTextAlignment(.center).textSelection(.enabled)
            }
        }.font(Slyy.font(13)).padding(8)
    }
}
