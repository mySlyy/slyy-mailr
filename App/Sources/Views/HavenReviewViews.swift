import SwiftUI
import SlyyMailKit

/// The last choice about a draft of Haven's: what the writer says about it, and what Undo needs.
struct HavenChoice {
    let notice: LocalizedStringKey
    let proposal: DraftProposal
    let before: ComposeDraft
    let after: ComposeDraft
}

/// Haven's draft in the writer (wireframe 7b): it lies over my text at full length until I choose; my text stays as it is.
extension ComposeView {
    var reviewing: Bool { haven.draft != nil }

    /// Above the text: Haven's draft or mine; after the choice what was done, with Undo until I write on.
    @ViewBuilder var havenSwitch: some View {
        if reviewing {
            havenStrip {
                HStack(spacing: 0) {
                    switchButton("Haven's draft", mine: false)
                    switchButton("My text", mine: true)
                }
                Text(showsMine ? "Your text, still in the mail" : "Not in your mail yet").hint()
            }
        } else if let c = havenChoice, draft.ownText == c.after.ownText {
            havenStrip {
                Text(c.notice).font(Slyy.font(13))
                Button("Undo") { undo(c) }.buttonStyle(.plain).font(Slyy.font(13, .semibold)).foregroundStyle(Slyy.accent)
            }
        }
    }

    func havenStrip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 12, content: content).padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading).background(Slyy.panel).bottomHairline()
    }

    func switchButton(_ title: LocalizedStringKey, mine: Bool) -> some View {
        Button(title) { showsMine = mine }.buttonStyle(SlyyOutlineButtonStyle(height: 30, selected: showsMine == mine))
            .accessibilityAddTraits(showsMine == mine ? .isSelected : [])
    }

    /// The draft as it would stand in the mail: above my signature and the quote, in my colour, on a light tint.
    func havenPane(_ p: DraftProposal) -> some View {
        let zoom = CGFloat(model.bodyZoom)
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Replace also changes the recipients: said here, before it is chosen.
                if !p.to.isEmpty { Text("New To: \(p.to.map(\.headerValue).joined(separator: ", "))").foregroundStyle(Slyy.danger) }
                if !p.cc.isEmpty { Text("New Cc: \(p.cc.map(\.headerValue).joined(separator: ", "))").foregroundStyle(Slyy.danger) }
                if let subject = p.subject, !subject.isEmpty { Text(subject).fontWeight(.semibold) }
                Text(p.body).foregroundStyle(myColor)
                if let signature = HTMLText.splitSignature(draft.body).signature {
                    Text(signature).foregroundStyle(Color(sixDigitHex: draft.signatureColor ?? "") ?? Slyy.muted)
                }
                if !draft.quoted.isEmpty { Text(draft.quoted).foregroundStyle(Slyy.ink2) }
            }.font(Slyy.font(Slyy.mailFontSize(zoom: zoom))).lineSpacing(4 * zoom).textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, editorInset(zoom) + 5).padding(.vertical, 8)
        }.background(Slyy.accent.opacity(0.05)).accessibilityLabel("Haven's draft")
    }

    /// Below the text, never scrolled away.
    @ViewBuilder var havenActions: some View {
        if let p = haven.draft {
            HStack(spacing: 8) {
                Button("Replace my text") { choose(p, "Your text was replaced with Haven's draft.") { $0.apply(p) } }
                    .buttonStyle(.slyyAccent(height: 34))
                Button("Insert below") { choose(p, "Haven's draft was added below your text.") { $0.insert(p) } }
                Button("Discard") { choose(p, "Haven's draft was discarded. Your text is unchanged.") { _ in } }
                Spacer()
            }.buttonStyle(.slyyOutline).padding(.horizontal, 16).padding(.vertical, 10)
            .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
        }
    }

    func choose(_ p: DraftProposal, _ notice: LocalizedStringKey, change: (inout ComposeDraft) -> Void) {
        let before = draft
        change(&draft)
        havenChoice = HavenChoice(notice: notice, proposal: p, before: before, after: draft)
        haven.dismiss(.draft(p))
        haven.settled = haven.proposals.isEmpty && !haven.running
        focus = .body
    }

    /// Back to the review, with my text as it was.
    func undo(_ c: HavenChoice) {
        draft.takeBack(c.after, to: c.before)
        haven.proposals.insert(.draft(c.proposal), at: 0)
        haven.settled = false
    }
}

extension ComposeDraft {
    /// What I wrote, without the signature block.
    var ownText: String { HTMLText.splitSignature(body).text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Undoes the step from `before` to `after`. What changed since stays: a field edited by hand, a swapped signature.
    mutating func takeBack(_ after: ComposeDraft, to before: ComposeDraft) {
        let old = HTMLText.splitSignature(before.body), now = HTMLText.splitSignature(body)
        if old.signature != nil, let signature = now.signature { body = old.text + signature } else { body = before.body }
        if subject == after.subject { subject = before.subject }
        // The address fields tidy their text when left: the addresses count, not the separators.
        for field in [\ComposeDraft.to, \.cc] where AddressEntry.entries(self[keyPath: field]) == AddressEntry.entries(after[keyPath: field]) {
            self[keyPath: field] = before[keyPath: field]
        }
    }
}
