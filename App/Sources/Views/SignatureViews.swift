import SwiftUI
import SlyyMailKit
import NaturalLanguage

extension AppModel {
    /// Auto's chooser: the rules for now; Slyy Haven joins later, before or after them (UserDefaults "havenSignatureFirst").
    var signatureChooser: SignatureChain {
        SignatureChain([RulesSignatureChooser(rules: signatureRules) { String(localized: "rule \($0): \($1.summary)") }])
    }

    /// The language of my own text (never the quote), from about 8 words on; nil before.
    static func language(of text: String) -> String? {
        guard text.split(whereSeparator: \.isWhitespace).count >= 8 else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(text)
        return r.dominantLanguage?.rawValue
    }
}

/// The default signature menu of an account (nil = none) or an address (nil = the account's; `Signature.noneID` = none).
func defaultSignaturePicker(_ id: Binding<String?>, _ signatures: [Signature], forAddress: Bool) -> some View {
    Picker("Default signature", selection: id) {
        Text(forAddress ? "Same as the account" : "None").tag(String?.none)
        if forAddress { Text("None").tag(String?.some(Signature.noneID)) }
        ForEach(signatures) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
    }.fixedSize()
}

extension SignatureRule {
    /// Its conditions in a few words ("to @brunner-it.ch · reply or forward"), for the writer's menu and Settings.
    var summary: String {
        var parts: [String] = []
        if !recipient.isEmpty { parts.append(String(localized: "to \(recipient)")) }
        if !from.isEmpty { parts.append(String(localized: "From \(from)")) }
        if !language.isEmpty { parts.append(String(localized: "my text in \(language.uppercased())")) }
        if let kind { parts.append(kind == .new ? String(localized: "new mail") : String(localized: "reply or forward")) }
        return parts.isEmpty ? String(localized: "every mail") : parts.joined(separator: " · ")
    }
}

/// Settings → Signatures: one library for all accounts and brands, its colour, Auto's rules, and Slyy Haven (later).
/// Changes apply right away.
struct SignaturesForm: View {
    @Environment(AppModel.self) private var model
    @State private var selected: String?
    @State private var search = ""
    @State private var testTo = ""
    /// Prepared, not active yet: Slyy Haven picks Auto's signature (after the rules or first). Shown disabled.
    @AppStorage("havenChoosesSignature") private var havenChooses = false
    @AppStorage("havenSignatureFirst") private var havenFirst = false

    var shown: [Signature] {
        let q = search.trimmingCharacters(in: .whitespaces)
        let key = { (s: Signature) in (s.brand.lowercased(), s.name.lowercased()) }
        let all = model.signatures.sorted { key($0) < key($1) }
        guard !q.isEmpty else { return all }
        return all.filter { s in [s.name, s.brand, s.language, s.text].contains { $0.localizedCaseInsensitiveContains(q) } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("One list for all accounts and brands. ★ pins a signature to the top of the writer's menu and to ⌃⌥⌘1…9.")
                .hint()
            HStack(spacing: 10) {
                TextField("Search signatures", text: $search).textFieldStyle(SlyyFieldStyle(padding: 8))
                Button {
                    model.signatures.append(Signature(name: String(localized: "New signature"), text: ""))
                    selected = model.signatures.last?.id
                } label: { Label("New signature", systemImage: "plus") }.buttonStyle(SlyyOutlineButtonStyle(strong: true))
            }
            HStack(spacing: 10) {
                let color = Color(sixDigitHex: model.signatureColorHex) ?? Slyy.accent
                let pick = Binding(get: { color }, set: { model.signatureColorHex = $0.hexString })
                ColorPicker("Signature colour", selection: pick, supportsOpacity: false)
                Text(verbatim: "-- Sample signature").font(Slyy.font(14)).foregroundStyle(color)
                if model.signatureColorHex != Signature.defaultColorHex {
                    Button("Petrol") { model.signatureColorHex = Signature.defaultColorHex }.buttonStyle(.slyyOutline)
                }
            }
            VStack(spacing: 0) {
                ForEach(shown) { s in
                    row(s)
                    if s.id == selected {
                        editor(s.id).padding(12).background(Slyy.panel).environment(\.colorScheme, .light)
                    }
                    if s.id != shown.last?.id { Divider() }
                }
            }.hairlineBorder()
            Divider().padding(.vertical, 6)
            rules
            Divider().padding(.vertical, 6)
            Toggle("Let Slyy Haven choose the signature (coming)", isOn: $havenChooses).disabled(true)
            Picker("Order", selection: $havenFirst) {
                Text("Rules first").tag(false)
                Text("Haven first").tag(true)
            }.pickerStyle(.segmented).fixedSize().disabled(true)
            Text("""
            Prepared, not active yet. Haven will get only the recipients' domains, the language and your own text \
            (never the quote), and the names of your signatures, not their text.
            """).hint()
        }.toggleStyle(SlyyCheckboxStyle())
    }

    func row(_ s: Signature) -> some View {
        HStack(spacing: 10) {
            iconButton(s.pinned ? "star.fill" : "star", size: 13, color: s.pinned ? Slyy.accent : Slyy.muted, "Pinned") {
                update(s.id) { $0.pinned.toggle() }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: s.name).font(Slyy.font(14, .semibold)).lineLimit(1)
                Text(verbatim: [s.brand, s.language.uppercased()].filter { !$0.isEmpty }.joined(separator: " · ")).hint()
            }.frame(width: 170, alignment: .leading)
            Text(verbatim: s.text.replacingOccurrences(of: "\n", with: " · "))
                .font(Slyy.font(12)).foregroundStyle(Slyy.ink2).lineLimit(1)
            Spacer(minLength: 0)
            if let c = s.colorHex.flatMap(Color.init(sixDigitHex:)) { Rectangle().fill(c).frame(width: 10, height: 10) }
        }.padding(10).contentShape(Rectangle()).onTapGesture { selected = selected == s.id ? nil : s.id }
    }

    /// Changes the signature `id` in the library.
    func update(_ id: String, _ change: (inout Signature) -> Void) {
        if let i = model.signatures.firstIndex(where: { $0.id == id }) { change(&model.signatures[i]) }
    }

    func field<T>(_ id: String, _ key: WritableKeyPath<Signature, T>, _ empty: T) -> Binding<T> {
        Binding(get: { model.signature(id)?[keyPath: key] ?? empty }, set: { v in update(id) { $0[keyPath: key] = v } })
    }

    func editor(_ id: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                settingsField("Name") { TextField("", text: field(id, \.name, "")) }
                settingsField("Brand") { TextField("", text: field(id, \.brand, "")) }
                settingsField("Language") { TextField("de, en", text: field(id, \.language, "")).frame(width: 70) }
            }.textFieldStyle(SlyyFieldStyle(padding: 8))
            settingsField("Text (the “-- ” line is added in the mail)") {
                TextEditor(text: field(id, \.text, "")).font(Slyy.body).scrollContentBackground(.hidden).frame(minHeight: 70)
                    .padding(6).background(Color.white).hairlineBorder(Slyy.lineStrong)
            }
            HStack(spacing: 12) {
                Toggle("Own colour", isOn: Binding(get: { model.signature(id)?.colorHex != nil }, set: { on in
                    update(id) { $0.colorHex = on ? model.signatureColorHex : nil }
                }))
                if let hex = model.signature(id)?.colorHex {
                    let own = Binding(get: { Color(sixDigitHex: hex) ?? Slyy.accent },
                                      set: { c in update(id) { $0.colorHex = c.hexString } })
                    ColorPicker("Colour", selection: own, supportsOpacity: false).labelsHidden()
                }
                Spacer()
                Button("Delete") {
                    model.signatures.removeAll { $0.id == id }
                    selected = nil
                }.buttonStyle(SlyyOutlineButtonStyle(danger: true))
            }
        }
    }

    /// Auto's table: ordered, first match wins; up and down to reorder. A Test line tries a recipient.
    var rules: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Auto").font(Slyy.font(15, .semibold))
            Text("""
            Checked from the top for every new mail, reply and forward; the first rule that matches picks the signature. \
            If none matches: the From address's default (Account, Sender Addresses). \
            Several conditions in one rule all have to match.
            """).hint()
            ForEach(Array(model.signatureRules.enumerated()), id: \.element.id) { n, r in ruleRow(n, r) }
            Button {
                model.signatureRules.append(SignatureRule(signatureID: model.signatures.first?.id ?? ""))
            } label: { Label("Add rule", systemImage: "plus") }.buttonStyle(SlyyOutlineButtonStyle(strong: true))
                .disabled(model.signatures.isEmpty)
            HStack(spacing: 10) {
                Text("Test")
                TextField("recipient@example.com", text: $testTo)
                    .textFieldStyle(SlyyFieldStyle(padding: 8)).serverField(email: true)
                let c = SignatureContext(from: model.account?.defaultIdentity.email ?? "", recipients: [testTo], kind: .new,
                                         language: nil, signatures: model.signatures)
                let hit = RulesSignatureChooser(rules: model.signatureRules).pick(c)
                let name = hit.map { "\(model.signature($0.id)?.name ?? "") (\($0.reason))" }
                Text(name ?? String(localized: "the From address's default")).hint()
            }
        }
    }

    func ruleRow(_ n: Int, _ r: SignatureRule) -> some View {
        func rule<T>(_ key: WritableKeyPath<SignatureRule, T>) -> Binding<T> {
            Binding(get: { r[keyPath: key] }, set: { v in
                guard let i = model.signatureRules.firstIndex(where: { $0.id == r.id }) else { return }
                model.signatureRules[i][keyPath: key] = v
            })
        }
        let last = model.signatureRules.count - 1
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(verbatim: "\(n + 1)").font(Slyy.font(13, .semibold)).frame(width: 18)
                TextField("To @domain or address", text: rule(\.recipient))
                TextField("From", text: rule(\.from))
                TextField("Language", text: rule(\.language)).frame(width: 70)
            }.textFieldStyle(SlyyFieldStyle(padding: 6))
            HStack(spacing: 8) {
                Picker("Mail", selection: rule(\.kind)) {
                    Text("New, reply or forward").tag(SignatureRule.Kind?.none)
                    Text("New mail").tag(SignatureRule.Kind?.some(.new))
                    Text("Reply or forward").tag(SignatureRule.Kind?.some(.reply))
                }.labelsHidden().fixedSize()
                Picker("Then use", selection: rule(\.signatureID)) {
                    ForEach(model.signatures) { Text(verbatim: $0.name).tag($0.id) }
                }.fixedSize()
                Spacer()
                iconButton("arrow.up", size: 12, "Move up") { model.signatureRules.swapAt(n, n - 1) }.disabled(n == 0)
                iconButton("arrow.down", size: 12, "Move down") { model.signatureRules.swapAt(n, n + 1) }.disabled(n == last)
                iconButton("trash", size: 12, color: Slyy.danger, "Remove rule") { model.signatureRules.remove(at: n) }
            }
        }.padding(10).hairlineBorder()
    }
}
