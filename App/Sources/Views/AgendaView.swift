import SwiftUI
import SlyyMailKit

/// The Agenda (#195, wireframe Agenda): what needs me now, over the whole main window. ⇧⌘A or the sidebar's Agenda
/// opens and closes it; Esc or a click outside the list closes it. The lines come from `AgendaBuilder` (fixed rules
/// over what Mailr has loaded), built by the model when it opens and when a source changes, not per redraw.
struct AgendaOverlay: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack(alignment: .top) {
            // Dark scrim (78 %) over a slight blur of the window.
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Color(rgb: 0x0A0A0A).opacity(0.78))
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { model.agendaShown = false }
            // Once a minute while it shows: the clock in the header, "IN N MIN" and what became due.
            TimelineView(.everyMinute) { ctx in
                GeometryReader { geo in
                    ScrollView {
                        AgendaPanel(items: model.agenda, now: ctx.date, subtitle: model.agendaSubtitle(now: ctx.date))
                            .frame(maxWidth: 700)
                            .background(Color.black.opacity(0.001)) // a click between the lines keeps the Agenda open
                            .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .top)
                            .background(Color.black.opacity(0.001).onTapGesture { model.agendaShown = false })
                    }
                }
                .onChange(of: ctx.date) { _, date in model.refreshAgenda(now: date) }
            }
        }
        .environment(\.colorScheme, .dark)
        .onChange(of: model.agendaSignature) { model.refreshAgenda() }
        .background(hiddenShortcut("Close Agenda", .cancelAction) { model.agendaShown = false }) // Esc
    }
}

/// Header, the groups Now / Today / Next 7 days (or "Nothing urgent" with the next thing ahead), the note about Haven.
struct AgendaPanel: View {
    let items: [AgendaItem]
    let now: Date
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Agenda")
                    .font(Slyy.font(26, .semibold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .foregroundStyle(Color.white.opacity(0.62))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            if lines(.now).isEmpty && lines(.today).isEmpty {
                empty
            } else {
                ForEach(AgendaItem.Group.allCases, id: \.self) { group in
                    let list = lines(group)
                    if !list.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            AgendaFormat.header(group, list.count)
                                .font(Slyy.font(11, .medium))
                                .tracking(0.9)
                                .textCase(.uppercase)
                                .foregroundStyle(Color.white.opacity(0.62))
                                .padding(.horizontal, 12)
                                .padding(.bottom, 4)
                            ForEach(list) { item in AgendaLine(item: item, now: now) }
                        }
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Slyy.accent).frame(width: 6, height: 6)
                Text("Today these lines come from fixed rules over Mail, Calendar, Contacts and Tasks on this Mac. Once Haven is online it words them from the content itself.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Slyy.font(12))
            .foregroundStyle(Color.white.opacity(0.55))
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.18)).frame(height: 1) }
            .padding(.top, 6)
        }
        .font(Slyy.body)
        .foregroundStyle(Color.white)
        .padding(.horizontal, 24)
        .padding(.top, 44)
        .padding(.bottom, 24)
    }

    func lines(_ group: AgendaItem.Group) -> [AgendaItem] {
        items.filter { item in item.group == group }
    }

    /// Nothing now or today: one calm line, and the next thing ahead.
    var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Color.white.opacity(0.62))
            Text("Nothing urgent")
                .font(Slyy.font(22, .semibold))
                .foregroundStyle(.white)
            Text("No mail waiting for your reply, no meeting in the next hour, no task due.")
                .foregroundStyle(Color.white.opacity(0.62))
            if let next = lines(.week).first {
                Text("Next: \(AgendaFormat.sentence(next)) · \(AgendaFormat.time(next.time, now: now))")
                    .font(Slyy.font(13))
                    .foregroundStyle(Color.white.opacity(0.62))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
        .padding(.horizontal, 12)
    }
}

/// One line: source icon, the sentence (the person in bold), OVERDUE / IN N MIN, the time, and one button.
/// A click on the line opens the item; the button does the action.
struct AgendaLine: View {
    @Environment(AppModel.self) private var model
    let item: AgendaItem
    let now: Date
    @State private var hover = false

    var dim: Bool { item.group == .week }

    var body: some View {
        HStack(spacing: 0) {
            Button { Task { await model.openAgendaItem(item) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: AgendaFormat.icon(item.source))
                        .font(.system(size: 13))
                        .foregroundStyle(Color.white.opacity(dim ? 0.5 : 0.62))
                        .frame(width: 16)
                        .accessibilityLabel(AgendaFormat.sourceName(item.source))
                    Text(AgendaFormat.attributed(item))
                        .font(item.group == .now ? Slyy.font(17, .semibold) : Slyy.font(dim ? 15 : 16))
                        .foregroundStyle(Color.white.opacity(dim ? 0.78 : 1))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let tag = AgendaFormat.tag(item.highlight) {
                        Text(tag)
                            .font(Slyy.mono(10, medium: true))
                            .foregroundStyle(item.highlight == .overdue ? Slyy.danger : Color.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(item.highlight == .overdue ? Slyy.orangeTint : Slyy.accent)
                    }
                    Text(AgendaFormat.time(item.time, now: now))
                        .font(Slyy.mono(11))
                        .foregroundStyle(Color.white.opacity(dim ? 0.62 : 0.75))
                        .lineLimit(1)
                        .fixedSize()
                        .frame(minWidth: 112, alignment: .trailing)
                }
                .padding(.leading, 12)
                .padding(.trailing, 12)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(AgendaFormat.opens(item))
            action
                .padding(.trailing, 12)
        }
        .background(hover ? Color.white.opacity(0.14) : (item.group == .now ? Color.white.opacity(0.05) : Color.clear))
        .overlay(alignment: .leading) {
            if let bar = barColor { Rectangle().fill(bar).frame(width: 3) }
        }
        .onHover { hover = $0 }
    }

    /// Orange: overdue. Blue: within the hour or begun.
    var barColor: Color? {
        switch item.highlight {
        case .overdue?: return Slyy.orange
        case .soon?, .running?: return Slyy.accent
        case nil: return nil
        }
    }

    /// The one button: verb + person. A meeting that is now is blue (with the camera when it has a video link).
    var action: some View {
        let prominent = item.action == .meet && item.group == .now
        return Button { Task { await model.agendaAction(item) } } label: {
            HStack(spacing: 6) {
                if item.action == .meet && item.videoURL != nil {
                    Image(systemName: SlyyIcon.video).font(.system(size: 11))
                }
                Text(AgendaFormat.button(item))
            }
            .font(Slyy.font(13, .semibold))
            .foregroundStyle(Color.white)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minWidth: 136, minHeight: 26)
            .background(prominent ? Slyy.accent : Color.clear)
            .overlay(Rectangle().stroke(Color.white.opacity(prominent ? 0 : 0.5), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The Agenda's words: localized format strings, so German can order them its own way.
enum AgendaFormat {
    static func header(_ group: AgendaItem.Group, _ count: Int) -> Text {
        switch group {
        case .now: return Text("Now · \(count)")
        case .today: return Text("Today · \(count)")
        case .week: return Text("Next 7 days · \(count)")
        }
    }

    static func icon(_ source: AgendaItem.Source) -> String {
        switch source {
        case .mail: return SlyyIcon.mail
        case .calendar: return SlyyIcon.calendar
        case .task: return "checkmark.square"
        case .contact: return "person"
        }
    }

    static func sourceName(_ source: AgendaItem.Source) -> String {
        switch source {
        case .mail: return String(localized: "Mail")
        case .calendar: return String(localized: "Calendar")
        case .task: return String(localized: "Task")
        case .contact: return String(localized: "Contact")
        }
    }

    /// "Reply to Jürgen about Angebot Wärmepumpe".
    static func sentence(_ i: AgendaItem) -> String {
        let p = i.person
        let s = i.subject.isEmpty ? String(localized: "(no subject)") : i.subject
        switch i.action {
        case .reply:
            return String(localized: "Reply to \(p) about \(s)")
        case .getBack:
            return String(localized: "Get back to \(p) about \(s)")
        case .meet:
            return p.isEmpty ? s : String(localized: "Meet \(p) about \(s)")
        case .answerInvitation:
            return p.isEmpty ? String(localized: "Answer invitation about \(s)") : String(localized: "Answer invitation from \(p) about \(s)")
        case .call:
            return String(localized: "Call \(p) about \(s)")
        case .finish:
            return p.isEmpty ? String(localized: "Finish \(s)") : String(localized: "Finish \(s) for \(p)")
        case .followUp:
            return p.isEmpty ? String(localized: "Follow up on \(s)") : String(localized: "Follow up with \(p) about \(s)")
        case .checkSend:
            return p.isEmpty ? String(localized: "Check mail about \(s)") : String(localized: "Check mail to \(p) about \(s)")
        }
    }

    /// The sentence with the person in bold.
    static func attributed(_ i: AgendaItem) -> AttributedString {
        var a = AttributedString(sentence(i))
        if !i.person.isEmpty, let r = a.range(of: i.person) {
            a[r].inlinePresentationIntent = .stronglyEmphasized
        }
        return a
    }

    /// The button: verb + person, at most three words ("Reply Jürgen", "Check Team-mail").
    static func button(_ i: AgendaItem) -> String {
        let p = i.shortPerson
        switch i.action {
        case .reply, .getBack:
            return String(localized: "Reply \(p)")
        case .meet:
            if !p.isEmpty { return String(localized: "Meet \(p)") }
            return i.videoURL != nil ? String(localized: "Join") : String(localized: "Open")
        case .answerInvitation:
            return p.isEmpty ? String(localized: "Answer") : String(localized: "Answer \(p)")
        case .call:
            return String(localized: "Call \(p)")
        case .finish:
            return p.isEmpty ? String(localized: "Mark done") : String(localized: "Send \(p)")
        case .followUp:
            return p.isEmpty ? String(localized: "Follow up") : String(localized: "Followup \(p)")
        case .checkSend:
            return p.isEmpty ? String(localized: "Check mail") : String(localized: "Check \(p)-mail")
        }
    }

    static func tag(_ h: AgendaItem.Highlight?) -> String? {
        switch h {
        case .overdue?: return String(localized: "OVERDUE")
        case .soon(let minutes)?: return String(localized: "IN \(minutes) MIN")
        case .running?: return String(localized: "NOW")
        case nil: return nil
        }
    }

    /// "since 09:12", "back 14:00", "Fri 10:00", "sends Mon 09:00", "due Mon", "open 8 days".
    static func time(_ t: AgendaItem.Time, now: Date) -> String {
        switch t {
        case .since(let d): return String(localized: "since \(clock(d, now: now))")
        case .back(let d): return String(localized: "back \(clock(d, now: now))")
        case .at(let d): return clock(d, now: now)
        case .sends(let d): return String(localized: "sends \(clock(d, now: now))")
        case .due(let d, let allDay): return String(localized: "due \(allDay ? day(d, now: now) : clock(d, now: now))")
        case .open(let days): return String(localized: "open \(days) days")
        }
    }

    /// "09:12" today, "Fri 10:00" within a week, else "3 Dec 10:00".
    static func clock(_ d: Date, now: Date) -> String {
        let time = d.formatted(date: .omitted, time: .shortened)
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return time }
        return day(d, now: now) + " " + time
    }

    /// "today", "Fri" within a week (either way), else "3 Dec".
    static func day(_ d: Date, now: Date) -> String {
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return String(localized: "today") }
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 99
        if abs(days) < 7 { return d.formatted(.dateTime.weekday(.abbreviated)) }
        return d.formatted(.dateTime.day().month(.abbreviated))
    }

    /// What a click on the line opens (tooltip).
    static func opens(_ i: AgendaItem) -> String {
        switch i.target {
        case .message, .thread: return String(localized: "Opens the mail")
        case .snoozed: return String(localized: "Opens the mail now (no longer snoozed)")
        case .event: return i.action == .answerInvitation ? String(localized: "Opens the invitation") : String(localized: "Opens the event in Calendar")
        case .task: return String(localized: "Opens the task in Calendar")
        case .pendingSend: return String(localized: "Opens the mail in the writer; it waits in Drafts until you send it again")
        }
    }
}
