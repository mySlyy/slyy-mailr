import SwiftUI
import CoreText
import SlyyMailKit

/// Slyy look from the wireframes: Hanken Grotesk + Martian Mono, white ground, near-black ink, one blue accent, square corners, 1 px lines.
enum Slyy {
    /// Default colour of my reply text: the Slyy dot blue. Users pick their own in Settings → Mail.
    static let replyDefaultHex = "#2B3BFF"
    #if os(macOS)
    static let onMac = true
    #else
    static let onMac = false
    #endif
    // MARK: Colors
    static let ink = Color(rgb: 0x0A0A0A)
    static let ink2 = Color(rgb: 0x3D3D3D)
    static let muted = Color(rgb: 0x5C5C5C)
    static let line = Color(rgb: 0xE2E2E2)
    static let lineStrong = Color(rgb: 0xA3A3A3)
    static let accent = Color(rgb: 0x2B3BFF)
    static let accentPressed = Color(rgb: 0x1F2ED0)
    static let tint = Color(rgb: 0xE6E8FF)
    static let todayTint = Color(rgb: 0xF7F8FF)
    static let sidebar = Color(rgb: 0xF9F9F7)
    static let panel = Color(rgb: 0xF4F4F2)
    static let danger = Color(rgb: 0xB42318)
    static let leave = Color(rgb: 0xD92D20)
    static let orange = Color(rgb: 0xD9730D)
    static let orangeTint = Color(rgb: 0xFBE4D0)
    static let callBackground = Color(rgb: 0x0A0A0A)

    // MARK: Fonts

    /// The raw value ends the bundled font's name (HankenGrotesk-Regular …).
    enum Weight: String { case regular = "Regular", medium = "Medium", semibold = "SemiBold", bold = "Bold" }

    static func font(_ size: CGFloat, _ weight: Weight = .regular) -> Font {
        .custom("HankenGrotesk-" + weight.rawValue, size: size)
    }

    static func mono(_ size: CGFloat, medium: Bool = false) -> Font {
        .custom(medium ? "MartianMono-Medium" : "MartianMono-Regular", size: size)
    }

    static let body = font(14)
    /// Text size of a mail in the writer, the reader and the preview, at 100 %; ⌘+ / ⌘− scale all of them alike.
    static let mailTextSize: CGFloat = 15

    // MARK: The mail column (reader, conversation window, writer, preview: one rule)

    /// Line length of mail text at 100 % (~85 characters of 15 pt text): wide enough that a 600 px newsletter fits in
    /// a conversation's message box at every zoom step. Scales with the zoom, so bigger text widens the column.
    static let mailMeasure: CGFloat = 690
    /// Space between the column's edges and its headers, action bars and message boxes (iPhone: its own, smaller).
    static let mailColumnPadding: CGFloat = 24
    /// Space between the column's edges and a mail's web view or text editor (the mail's own margin follows inside).
    static let mailViewInset: CGFloat = 8
    /// Side margin of the mail document (MailHTMLView.document), in px at 100 %.
    static let mailDocumentMargin: CGFloat = 16

    /// Mail text size at a zoom (⌘+ / ⌘−): the reader's web views get it as pageZoom, the writer's editors as font size.
    static func mailFontSize(zoom: CGFloat) -> CGFloat { mailTextSize * zoom }
    /// Where a mail's text starts inside the column: the view's inset plus the document's margin, which zooms along.
    static func mailTextInset(zoom: CGFloat) -> CGFloat { mailViewInset + mailDocumentMargin * zoom }
    /// Widest mail column at a zoom: measure and insets. Narrower windows get a narrower column; wider ones centre it (even margins).
    static func mailColumnWidth(zoom: CGFloat) -> CGFloat { (mailMeasure * zoom + 2 * mailTextInset(zoom: zoom)).rounded() }

    static let bodyPhone = font(15)

    /// Registers the bundled fonts for this process (macOS and iOS).
    static func registerFonts() {
        let names = ["HankenGrotesk-Regular", "HankenGrotesk-Medium", "HankenGrotesk-SemiBold", "HankenGrotesk-Bold", "MartianMono-Regular", "MartianMono-Medium"]
        for n in names {
            guard let url = Bundle.main.url(forResource: n, withExtension: "ttf") else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }

    /// "#2B3BFF" → colour; nil for anything that is not #RRGGBB.
    init?(sixDigitHex hex: String) {
        guard AccountList.isHex(hex), let v = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(rgb: v)
    }

    /// "#RRGGBB" or "#RRGGBBAA" (as CalDAV servers store calendar colours).
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespaces), s.hasPrefix("#") else { return nil }
        s.removeFirst()
        guard s.count == 6 || s.count == 8, let v = UInt32(s, radix: 16) else { return nil }
        self.init(rgb: s.count == 8 ? v >> 8 : v)
    }

    /// The colour as "#RRGGBB" (sRGB).
    var hexString: String {
        #if os(macOS)
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .black
        let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        #endif
        func byte(_ x: CGFloat) -> Int { Int((min(max(x, 0), 1) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}

// MARK: Buttons

/// Filled, white text: black (`.slyyPrimary`: New message, Sign in, selected RSVP) or blue (`.slyyAccent`: Send, Join).
struct SlyyFilledButtonStyle: ButtonStyle {
    var fill: Color
    var pressed: Color
    var fullWidth = false
    var height: CGFloat = 40
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.lineLimit(1).fixedSize(horizontal: true, vertical: false).font(Slyy.font(14, .semibold)).foregroundStyle(.white)
            .padding(.horizontal, 14).frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(configuration.isPressed ? pressed : fill).opacity(isEnabled ? 1 : 0.4).contentShape(Rectangle())
    }
}

/// White with a hairline (Reply, Archive, Cancel). `strong` uses the darker border (Meet now, Today).
struct SlyyOutlineButtonStyle: ButtonStyle {
    var strong = false
    var fullWidth = false
    var height: CGFloat = 34
    var selected = false
    /// Red text and border: Delete, Discard.
    var danger = false
    /// Side padding (9–10 for the narrow time chips of the date picker).
    var padding: CGFloat = 12

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.lineLimit(1).fixedSize(horizontal: true, vertical: false).font(Slyy.font(14, selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.white : (danger ? Slyy.danger : Slyy.ink)).padding(.horizontal, padding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: height)
            .background(selected ? Slyy.ink : (configuration.isPressed ? Slyy.panel : Color.white))
            .overlay(Rectangle().stroke(selected ? Slyy.ink : danger ? Slyy.danger : (strong ? Slyy.lineStrong : Slyy.line), lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// Plain row button with a hover/press fill (sidebar items).
struct SlyyRowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.padding(.horizontal, 8).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Slyy.line : (configuration.isPressed ? Slyy.panel : Color.clear)).contentShape(Rectangle())
    }
}

extension ButtonStyle where Self == SlyyFilledButtonStyle {
    static func slyyPrimary(fullWidth: Bool = false, height: CGFloat = 40) -> SlyyFilledButtonStyle {
        SlyyFilledButtonStyle(fill: Slyy.ink, pressed: Slyy.ink2, fullWidth: fullWidth, height: height)
    }

    static func slyyAccent(fullWidth: Bool = false, height: CGFloat = 40) -> SlyyFilledButtonStyle {
        SlyyFilledButtonStyle(fill: Slyy.accent, pressed: Slyy.accentPressed, fullWidth: fullWidth, height: height)
    }
}

extension ButtonStyle where Self == SlyyOutlineButtonStyle {
    static var slyyOutline: SlyyOutlineButtonStyle { SlyyOutlineButtonStyle() }
}

// MARK: Fields and toggles

/// Square text field with a grey hairline.
struct SlyyFieldStyle: TextFieldStyle {
    var padding: CGFloat = 10

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration.textFieldStyle(.plain).font(Slyy.body).padding(padding).background(Color.white)
            .overlay(Rectangle().stroke(Slyy.lineStrong, lineWidth: 1))
    }
}

/// Square switch: blue track when on, grey when off.
struct SlyySwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack {
                configuration.label
                Spacer(minLength: 8)
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Rectangle().fill(configuration.isOn ? Slyy.accent : Slyy.lineStrong).frame(width: 48, height: 28)
                    Rectangle().fill(Color.white).frame(width: 22, height: 22).padding(3)
                }
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityValue(configuration.isOn ? "on" : "off").accessibilityAddTraits(.isToggle)
    }
}

/// Square checkbox with the accent colour.
struct SlyyCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                ZStack {
                    Rectangle().fill(configuration.isOn ? Slyy.accent : Color.white).frame(width: 16, height: 16)
                        .overlay(Rectangle().stroke(configuration.isOn ? Slyy.accent : Slyy.lineStrong, lineWidth: 1))
                    if configuration.isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.white) }
                }
                configuration.label
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(.isToggle)
    }
}

// MARK: Small pieces

/// "MAIL", "CALENDARS": 11 pt uppercase, tracked, muted.
struct SectionLabel: View {
    let text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(Slyy.font(11, .medium)).tracking(0.66).textCase(.uppercase).foregroundStyle(Slyy.muted)
    }
}

/// Blue dot + "slyy" + muted "mailr".
struct SlyyLogo: View {
    var size: CGFloat = 20

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Slyy.accent).frame(width: size * 0.7, height: size * 0.7)
            Text("slyy").font(Slyy.font(size, .bold)).tracking(-0.5).foregroundStyle(Slyy.ink)
                + Text(" mailr").font(Slyy.font(size, .medium)).foregroundStyle(Slyy.muted)
        }.accessibilityElement(children: .ignore).accessibilityLabel("Slyy Mailr")
    }
}

/// "INVITE" tag in mono on blue.
struct MonoTag: View {
    let text: String
    var background: Color = Slyy.accent

    var body: some View {
        Text(text).font(Slyy.mono(10)).foregroundStyle(.white).padding(.horizontal, 5).padding(.vertical, 1).background(background)
    }
}

/// Round initials avatar.
struct InitialsAvatar: View {
    let name: String
    var size: CGFloat = 32

    var initials: String {
        let parts = name.split(whereSeparator: { $0 == " " || $0 == "." || $0 == "@" }).prefix(2)
        return parts.compactMap(\.first).map { String($0).uppercased() }.joined()
    }

    var body: some View {
        Text(initials.isEmpty ? "?" : initials)
            .font(Slyy.font(size * 0.38, .semibold)).foregroundStyle(.white).frame(width: size, height: size)
            .background(Slyy.ink, in: Circle()).accessibilityHidden(true)
    }
}

/// Wireframe icons (stroke SVG paths from the design) drawn as SwiftUI shapes where SF Symbols differ too much.
enum SlyyIcon {
    static let video = "video"
    static let mail = "envelope"
    static let calendar = "calendar"
    static let compose = "square.and.pencil"
    static let attach = "paperclip"
    static let doc = "doc"
    static let send = "paperplane.fill"
}

extension View {
    /// Hairline bottom border.
    func bottomHairline() -> some View { overlay(alignment: .bottom) { Rectangle().fill(Slyy.line).frame(height: 1) } }

    /// The bar at the top of a pane: room for the macOS title bar above, a hairline below.
    func headerBar(iOSTop: CGFloat, bottom: CGFloat, horizontal: CGFloat = 16) -> some View {
        padding(.horizontal, horizontal).padding(.top, Slyy.onMac ? 30 : iOSTop).padding(.bottom, bottom).bottomHairline()
    }

    /// The mail column (reader, conversation window, writer): at most Slyy.mailColumnWidth(zoom:) wide, centred.
    func mailColumn(zoom: CGFloat) -> some View {
        frame(maxWidth: Slyy.mailColumnWidth(zoom: zoom), alignment: .leading).frame(maxWidth: .infinity)
    }

    /// Hairline trailing border.
    func trailingHairline() -> some View { overlay(alignment: .trailing) { Rectangle().fill(Slyy.line).frame(width: 1) } }

    func hairlineBorder(_ color: Color = Slyy.line) -> some View { overlay(Rectangle().stroke(color, lineWidth: 1)) }

    /// A screen that draws its own header: white, and no navigation bar on iOS.
    func ownHeaderScreen() -> some View {
        #if os(iOS)
        return background(Color.white).toolbar(.hidden, for: .navigationBar)
        #else
        return background(Color.white)
        #endif
    }
}

/// Square icon button with a hairline: the writer toolbar (34 pt) and Meet now on the phone (44 pt).
struct IconOutlineButton: View {
    let icon: String
    let label: LocalizedStringKey
    var tooltip: LocalizedStringKey? = nil
    var size: CGFloat = 34
    let action: () -> Void

    /// The outlined icon alone (a Menu's label). The whole square takes the click (a plain button reacts only on the icon's thin lines).
    static func outline(_ name: String, size: CGFloat = 34) -> some View {
        Image(systemName: name).frame(width: size, height: size).contentShape(Rectangle()).hairlineBorder()
    }

    var body: some View {
        Button(action: action) { Self.outline(icon, size: size) }.buttonStyle(.plain).help(tooltip ?? label).accessibilityLabel(label)
    }
}

/// A small plain icon button (send, stop, close), muted unless coloured, with its spoken label; `size` nil: the font around.
@MainActor
func iconButton(_ icon: String, size: CGFloat? = 10, weight: Font.Weight = .regular, color: Color = Slyy.muted,
                _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    Button(action: action) { Image(systemName: icon).font(size.map { Font.system(size: $0, weight: weight) }) }
        .buttonStyle(.plain).foregroundStyle(color).accessibilityLabel(label)
}

/// An invisible button only there for its keyboard shortcut (nil: none right now, e.g. while typing in a field).
@MainActor
func hiddenShortcut(_ title: LocalizedStringKey, _ shortcut: KeyboardShortcut?, action: @escaping () -> Void) -> some View {
    Button(title, action: action).keyboardShortcut(shortcut).frame(width: 0, height: 0).opacity(0).accessibilityHidden(true)
}

/// A bare-letter key (no modifier): on the Mac always (a focused text field, e.g. an event's title or a search, still
/// gets its letter), on the iPad not while `typing`.
@MainActor
func letterKey(_ title: LocalizedStringKey, _ letter: Character, typing: Bool, action: @escaping () -> Void) -> some View {
    #if os(macOS)
    hiddenShortcut(title, KeyboardShortcut(KeyEquivalent(letter), modifiers: [])) {
        if !textFieldTakes({ $0.insertText(String(letter), replacementRange: $0.selectedRange()) }) { action() }
    }
    #else
    hiddenShortcut(title, typing ? nil : KeyboardShortcut(KeyEquivalent(letter), modifiers: []), action: action)
    #endif
}

#if os(macOS)
/// A plain-key shortcut in a focused text field (even one not reporting typing) goes to the field (`apply`); true if it did.
@MainActor
func textFieldTakes(_ apply: (NSTextView) -> Void) -> Bool {
    guard AppModel.textHasKeyboard, let tv = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
    apply(tv)
    return true
}
#endif

// MARK: Shared view pieces (CRIE check 3)

extension Text {
    /// A small muted hint under a field or a form: 12 pt, muted.
    func hint() -> some View { font(Slyy.font(12)).foregroundStyle(Slyy.muted) }
}

extension View {
    /// A control (picker, date) in a square box with a strong hairline, its own label hidden.
    func boxedControl() -> some View {
        labelsHidden().frame(maxWidth: .infinity, alignment: .leading).padding(4).hairlineBorder(Slyy.lineStrong)
    }
}

/// Notes of an event, a task or a contact: 13 pt, a little line spacing, selectable.
struct NotesText: View {
    let text: String

    var body: some View { Text(text).font(Slyy.font(13)).foregroundStyle(Slyy.ink2).lineSpacing(3).textSelection(.enabled) }
}

/// Small outlined button with a symbol, a spinner while busy (Fetch mail, Reload contacts).
@MainActor
func pillButton(_ title: LocalizedStringKey, icon: String, busy: Bool, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        HStack(spacing: 5) {
            if busy { ProgressView().controlSize(.mini) } else { Image(systemName: icon).imageScale(.small) }
            Text(title)
        }.font(Slyy.font(12)).padding(.horizontal, 8).frame(height: 24).hairlineBorder(Slyy.lineStrong)
    }.buttonStyle(.plain).disabled(busy).help(help)
}

/// A pane with nothing to show: a grey symbol over a muted line ("No message selected", "Select a contact").
@MainActor
func emptyPane(_ icon: String, _ font: Font, _ text: Text) -> some View {
    VStack(spacing: 8) {
        Image(systemName: icon).font(font).foregroundStyle(Slyy.lineStrong)
        text.foregroundStyle(Slyy.muted)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
}

/// The scrolling detail page of an event, a task or a contact: a leading text column on white.
struct DetailPage<Content: View>: View {
    var spacing: CGFloat
    /// The text column's width (contacts); the events and tasks use the whole pane.
    var maxWidth: CGFloat = .infinity
    var padding: CGFloat = 20
    /// Extra room at the top on the Mac (below the window's toolbar).
    var macTop: CGFloat = 10
    var font: Font = Slyy.body
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }.frame(maxWidth: maxWidth, alignment: .leading).padding(padding)
                .padding(.top, Slyy.onMac ? macTop : 0)
                .frame(maxWidth: .infinity, alignment: .leading)
        }.font(font).foregroundStyle(Slyy.ink).background(Color.white)
    }
}
