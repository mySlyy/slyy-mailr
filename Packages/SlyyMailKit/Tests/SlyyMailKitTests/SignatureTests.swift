import XCTest
@testable import SlyyMailKit

final class SignatureTests: XCTestCase {
    let short = Signature(id: "short", name: "Simplify-ERP™ · short", brand: "Simplify-ERP™", text: "Semantic BPA")
    let fullEN = Signature(id: "en", name: "full EN", language: "en", text: "Managing Director")
    let support = Signature(id: "support", name: "Mailr support", brand: "Slyy", text: "Ashant · bugs@slyy.ai")

    func context(_ to: [String], from: String = "ashant@simplify-erp.com", kind: SignatureRule.Kind = .new,
                 language: String? = nil) -> SignatureContext {
        SignatureContext(from: from, recipients: to, kind: kind, language: language, signatures: [short, fullEN, support])
    }

    func testRulesFirstMatchWins() {
        let rules = RulesSignatureChooser(rules: [
            SignatureRule(recipient: "@brunner-it.ch", signatureID: "short"),
            SignatureRule(from: "bugs@slyy.ai", signatureID: "support"),
            SignatureRule(recipient: "buchhaltung@musterbau.example", signatureID: "gone"), // not in the library: skipped
            SignatureRule(from: "@simplify-erp.com", language: "en", kind: .new, signatureID: "en"),
        ])
        XCTAssertEqual(rules.pick(context(["lena@Brunner-IT.ch"]))?.id, "short", "recipient domain, any case")
        XCTAssertEqual(rules.pick(context(["x@mail.brunner-it.ch"]))?.reason, "rule 1", "a subdomain matches")
        XCTAssertNil(rules.pick(context(["x@notbrunner-it.ch"])), "only the domain itself or its subdomains")
        XCTAssertEqual(rules.pick(context(["a@b.de"], from: "BUGS@slyy.ai"))?.id, "support", "From address")
        XCTAssertNil(rules.pick(context(["buchhaltung@musterbau.example"])), "a rule naming a deleted signature is skipped")
        XCTAssertEqual(rules.pick(context(["a@b.de"], language: "en"))?.id, "en", "From domain, language and new all match")
        XCTAssertNil(rules.pick(context(["a@b.de"], kind: .reply, language: "en")), "a reply: rule 4 wants new mail")
        XCTAssertNil(rules.pick(context(["a@b.de"], language: "de")), "German text")
        XCTAssertTrue(SignatureRule.address("Anna@X.de", matches: "anna@x.de"), "an address matches itself")
        XCTAssertFalse(SignatureRule.address("bob@x.de", matches: "anna@x.de"))
    }

    func testChainAsksTheNextAfterNoAnswerOrTimeout() async {
        struct Slow: SignatureChooser {
            func choose(_ c: SignatureContext) async -> (id: String, reason: String)? {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return ("slow", "too late")
            }
        }
        let rules = RulesSignatureChooser(rules: [SignatureRule(recipient: "@x.de", signatureID: "short")])
        let none = await SignatureChain([RulesSignatureChooser(rules: []), rules]).choose(context(["a@x.de"]))
        XCTAssertEqual(none?.id, "short", "no rule in the first: the second answers")
        let late = await SignatureChain([Slow(), rules], timeout: 0.1).choose(context(["a@x.de"]))
        XCTAssertEqual(late?.id, "short", "Haven-like chooser too slow: the rules decide")
    }

    func testDefaultsAddressThenAccount() {
        var a = AccountSettings(email: "ashant@simplify-erp.com", imap: ServerEndpoint(host: "h", port: 993, security: .tls),
                                smtp: ServerEndpoint(host: "h", port: 587, security: .startTLS))
        a.signatureID = "short"
        a.aliases = [SenderIdentity(email: "info@simplify-erp.com", signatureID: "en"), SenderIdentity(email: "sales@simplify-erp.com"),
                     SenderIdentity(email: "privat@simplify-erp.com", signatureID: Signature.noneID)]
        XCTAssertEqual(SignatureLibrary.defaultID(for: a.identities[1], in: a), "en", "the address's own default")
        XCTAssertEqual(SignatureLibrary.defaultID(for: SenderIdentity(email: "INFO@simplify-erp.com"), in: a), "en", "as stored")
        XCTAssertEqual(SignatureLibrary.defaultID(for: a.identities[2], in: a), "short", "none of its own: the account's")
        XCTAssertNil(SignatureLibrary.defaultID(for: a.identities[3], in: a), "None for this address")
        XCTAssertEqual(SignatureLibrary.defaultID(for: a.identities[0], in: a), "short")
        a.signatureID = nil
        XCTAssertNil(SignatureLibrary.defaultID(for: a.identities[2], in: a), "the account has none either")
    }

    func testMigrationMovesOldTextsOnce() throws {
        func account(_ email: String, _ sig: String, aliases: [SenderIdentity]) -> AccountSettings {
            var a = AccountSettings(email: email, imap: ServerEndpoint(host: "h", port: 993, security: .tls),
                                    smtp: ServerEndpoint(host: "h", port: 587, security: .startTLS), signature: sig)
            a.aliases = aliases
            return a
        }
        let work = account("ashant@simplify-erp.com", "Ashant · Simplify-ERP™", aliases: [
            SenderIdentity(email: "info@simplify-erp.com", signature: "Simplify-ERP™ · info"), SenderIdentity(email: "x@simplify-erp.com"),
        ])
        let slyy = account("ashant@slyy.ai", "", aliases: [SenderIdentity(email: "bugs@slyy.ai", signature: "Ashant · Simplify-ERP™")])
        let kept = Signature(name: "Privat", text: "Ashant")
        let m = try XCTUnwrap(SignatureLibrary.migrate([work, slyy], library: [kept], label: { $0.domain }))
        XCTAssertEqual(m.library.map(\.name), ["Privat", "simplify-erp.com", "info@simplify-erp.com"], "an identical text once")
        XCTAssertEqual(m.library[1].brand, "simplify-erp.com")
        XCTAssertEqual(m.library[2].text, "Simplify-ERP™ · info")
        XCTAssertEqual(m.accounts[0].signatureID, m.library[1].id)
        XCTAssertEqual(m.accounts[0].aliases?[0].signatureID, m.library[2].id)
        XCTAssertNil(m.accounts[0].aliases?[1].signatureID, "no text of its own: still the account's")
        XCTAssertNil(m.accounts[1].signatureID, "no text: none")
        XCTAssertEqual(m.accounts[1].aliases?[0].signatureID, m.library[1].id, "the same text: the same entry")
        XCTAssertEqual(m.accounts.flatMap(\.identities).map(\.signature).filter { !$0.isEmpty }, [], "moved texts are emptied")
        XCTAssertNil(SignatureLibrary.migrate(m.accounts, library: m.library, label: { $0.domain }), "run again: nothing to do")
    }

    func testSignatureBlockColourInHTML() {
        let parts = HTMLText.splitSignature("Hallo Lena,\n\nbis bald\n\n-- \nAshant\nwapsol GmbH")
        XCTAssertEqual(parts.text, "Hallo Lena,\n\nbis bald\n\n")
        XCTAssertEqual(parts.signature, "-- \nAshant\nwapsol GmbH")
        XCTAssertNil(HTMLText.splitSignature("no signature here").signature)
        let html = HTMLText.colored(HTMLText.fromPlain(parts.signature!), "#1F5F6B", fallback: Signature.defaultColorHex)
        XCTAssertTrue(html.hasPrefix("<div style=\"color:#1F5F6B\">"), html)
        XCTAssertTrue(html.contains("Ashant<br>wapsol GmbH"))
        XCTAssertEqual(HTMLText.colored("x", "red;background:url(y)", fallback: "#1F5F6B"), "<div style=\"color:#1F5F6B\">x</div>",
                       "never raw text in the CSS")
    }
}
