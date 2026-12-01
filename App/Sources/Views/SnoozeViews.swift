import SwiftUI
import SlyyMailKit

/// "Snooze…" chosen from a menu: the messages and, if known, the date the mail mentions.
struct SnoozeRequest: Identifiable {
    let id = UUID()
    var messages: [MessageSummary]
    var suggestion: DateMention?
}

enum SnoozeFormat {
    /// "Mon 7 Dec"
    static func day(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    /// "Mon 7 Dec, 09:00"
    static func dayTime(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())
    }

    static func label(_ m: DateMention) -> String {
        switch m.kind {
        case .returning: return String(localized: "Back on \(day(m.date))")
        case .deadline: return String(localized: "Due \(day(m.date))")
        case .other: return String(localized: "Mentions \(day(m.date))")
        }
    }

    /// Tomorrow at 09:00.
    static func tomorrowMorning(now: Date = Date()) -> Date {
        let cal = Calendar.current
        let t = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: now)) ?? now
        return cal.date(bySettingHour: DateMentions.reminderHour, minute: 0, second: 0, of: t) ?? t
    }

    /// Next Monday at 09:00 (a week from today when today is Monday).
    static func nextMondayMorning(now: Date = Date()) -> Date {
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        var delta = (2 - cal.component(.weekday, from: start) + 7) % 7
        if delta == 0 { delta = 7 }
        let d = cal.date(byAdding: .day, value: delta, to: start) ?? start
        return cal.date(bySettingHour: DateMentions.reminderHour, minute: 0, second: 0, of: d) ?? d
    }

    /// A reminder time that is still ahead: the suggestion, else the next working day at 09:00; never in the past.
    static func defaultTime(_ suggestion: DateMention?, now: Date = Date()) -> Date {
        let wanted = suggestion?.suggestedReminder ?? nextWorkingMorning(now: now)
        return wanted > now.addingTimeInterval(60) ? wanted : nextHalfHour(after: now)
    }

    /// The next :00 or :30 at least 5 minutes ahead.
    static func nextHalfHour(after now: Date) -> Date {
        let cal = Calendar.current
        let soon = now.addingTimeInterval(300)
        let minute = cal.component(.minute, from: soon)
        let add = minute < 30 ? 30 - minute : 60 - minute
        let d = cal.date(byAdding: .minute, value: add, to: soon) ?? soon
        return cal.date(bySetting: .second, value: 0, of: d) ?? d
    }

    /// "9:00 AM" / "09:00"
    static func time(_ d: Date) -> String {
        d.formatted(date: .omitted, time: .shortened)
    }

    /// The second line of a quick choice: "Today, 17:00" or "Wed 2 Dec, 09:00".
    static func line(_ d: Date, now: Date = Date()) -> String {
        Calendar.current.isDate(d, inSameDayAs: now) ? String(localized: "Today, \(time(d))") : day(d) + ", " + time(d)
    }

    /// "Tue 1 – Mon 14 Dec", or "Tue 29 Dec – Mon 11 Jan" across a month.
    static func range(_ first: Date, _ last: Date) -> String {
        let cal = Calendar.current
        let sameMonth = cal.component(.month, from: first) == cal.component(.month, from: last)
        return (sameMonth ? first.formatted(.dateTime.weekday(.abbreviated).day()) : day(first)) + " – " + day(last)
    }

    /// How far away: "in 35 min", "in 18 h", "tomorrow", "in 6 days" (all day: "today", "tomorrow", "in 3 days").
    static func relative(_ d: Date, now: Date = Date(), allDay: Bool = false) -> String {
        let cal = Calendar.current
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: d)).day ?? 0
        let minutes = Int((d.timeIntervalSince(now) / 60).rounded())
        if !allDay && minutes < 60 { return String(localized: "in \(max(0, minutes)) min") }
        if !allDay && minutes < 24 * 60 { return String(localized: "in \(Int((Double(minutes) / 60).rounded())) h") }
        if days <= 0 { return String(localized: "today") }
        return days == 1 ? String(localized: "tomorrow") : String(localized: "in \(days) days")
    }

    /// `day` at the time of day of `time` (a picked day keeps the chosen time).
    static func day(of day: Date, keepingTimeOf time: Date) -> Date {
        let cal = Calendar.current
        let t = cal.dateComponents([.hour, .minute], from: time)
        return cal.date(bySettingHour: t.hour ?? 9, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }

    /// `days` after today at `hour`:00.
    static func at(hour: Int, days: Int, from now: Date) -> Date {
        let cal = Calendar.current
        let d = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: now)) ?? now
        return cal.date(bySettingHour: hour, minute: 0, second: 0, of: d) ?? d
    }

    /// Days from today to the next working day (3 on a Friday).
    static func workingDayOffset(now: Date) -> Int {
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        var w = 1
        while w < 7, let d = cal.date(byAdding: .day, value: w, to: today), cal.isDateInWeekend(d) { w += 1 }
        return w
    }

    /// The next working day at 09:00 (Monday after a Friday).
    static func nextWorkingMorning(now: Date = Date()) -> Date {
        at(hour: DateMentions.reminderHour, days: workingDayOffset(now: now), from: now)
    }

    /// A quick choice of the date picker; `weekend` ones are shown dimmer.
    struct QuickChoice: Hashable {
        var title: String
        var date: Date
        var weekend = false
    }

    /// Later today (only before 16:00), the next working day's morning and afternoon, then Monday morning;
    /// when the next working day is not tomorrow (Friday, Saturday), tomorrow morning instead, dimmer.
    static func quickChoices(now: Date = Date()) -> [QuickChoice] {
        let cal = Calendar.current
        let w = workingDayOffset(now: now)
        let morning = at(hour: 9, days: w, from: now)
        let name = w == 1 ? String(localized: "Tomorrow") : morning.formatted(.dateTime.weekday(.wide))
        var list: [QuickChoice] = []
        if cal.component(.hour, from: now) < 16 {
            list.append(QuickChoice(title: String(localized: "Later today"), date: at(hour: 17, days: 0, from: now)))
        }
        list.append(QuickChoice(title: String(localized: "\(name) morning"), date: morning))
        list.append(QuickChoice(title: String(localized: "\(name) afternoon"), date: at(hour: 14, days: w, from: now)))
        if w == 1 {
            let monday = nextMondayMorning(now: now)
            if monday != morning { // on a Sunday, tomorrow is Monday
                list.append(QuickChoice(title: String(localized: "\(monday.formatted(.dateTime.weekday(.wide))) morning"), date: monday))
            }
        } else {
            let tomorrow = String(localized: "Tomorrow")
            list.append(QuickChoice(title: String(localized: "\(tomorrow) morning"), date: tomorrowMorning(now: now), weekend: true))
        }
        return list
    }

    /// A typed day ("Friday", "7.12.", "7 Dec", "morgen"), read by DateMentions like a mail's "on …";
    /// days only, never before today; nil when not understood.
    static func typedDay(_ text: String, now: Date = Date()) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let found = DateMentions.find(in: "on " + t, sentAt: now, now: now).first
            ?? DateMentions.find(in: "on " + t.lowercased(), sentAt: now, now: now).first
        guard let d = found?.date, d >= Calendar.current.startOfDay(for: now) else { return nil }
        return d
    }
}

/// One quiet line under the reader's header: the date the mail mentions and "Snooze & remind…",
/// or, for a snoozed message (e.g. found by search), when it comes back and "Unsnooze".
/// The check is local (DateMentions); a Slyy Haven based check could later enrich it, once Haven is available.
struct DateMentionLine: View {
    @Environment(AppModel.self) private var model
    let summary: MessageSummary
    let parsed: ParsedMessage
    @State private var picking = false

    var body: some View {
        if let entry = model.snoozeEntry(for: summary) {
            line(icon: "clock", text: String(localized: "Snoozed until \(SnoozeFormat.dayTime(entry.until))")) {
                Button("Unsnooze") { Task { await model.unsnooze(summary) } }
            }
        } else if let m = model.dateMentions(for: summary, parsed: parsed).first {
            line(icon: m.kind == .returning ? "calendar.badge.clock" : "calendar", text: SnoozeFormat.label(m)) {
                Button("Snooze & remind…") { picking = true }
                    .popover(isPresented: $picking, arrowEdge: .bottom) {
                        // iPhone shows the popover as a sheet.
                        SnoozePicker(messages: model.snoozeTargets(for: summary), suggestion: m) { picking = false }
                            .environment(model)
                    }
            }
            .help(m.phrase)
        }
    }

    func line<Action: View>(icon: String, text: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).imageScale(.small)
            Text(text).lineLimit(1)
            Spacer(minLength: 8)
            action()
                .buttonStyle(.plain)
                .foregroundStyle(Slyy.accent)
        }
        .font(Slyy.font(13))
        .foregroundStyle(Slyy.muted)
        .padding(.vertical, 7)
        .overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Slyy.line).frame(height: 1) }
    }
}

/// Picks when a snoozed message comes back (WhenPicker), Snooze / Cancel.
struct SnoozePicker: View {
    @Environment(AppModel.self) private var model
    let messages: [MessageSummary]
    var suggestion: DateMention?
    var onDone: () -> Void
    @State private var when: Date
    /// The suggestion found after opening (menus on a message whose text was not loaded yet).
    @State private var found: DateMention?
    @State private var touched = false

    init(messages: [MessageSummary], suggestion: DateMention?, onDone: @escaping () -> Void) {
        self.messages = messages
        self.suggestion = suggestion
        self.onDone = onDone
        _when = State(initialValue: SnoozeFormat.defaultTime(suggestion))
    }

    var best: DateMention? { suggestion ?? found }

    var body: some View {
        ReminderSheet(title: "Snooze & remind", hint: "Hidden until then; comes back unread with a reminder.",
                      primary: "Snooze", onCancel: onDone, onPrimary: snooze) {
            WhenPicker(when: $when, touched: $touched, allDay: nil, verb: "Comes back", suggestion: best)
        }
        .task {
            guard suggestion == nil, let first = messages.max(by: { $0.date < $1.date }) else { return }
            if let m = await model.dateSuggestion(for: first) {
                found = m
                if !touched { when = SnoozeFormat.defaultTime(m) }
            }
        }
    }

    func snooze() {
        let list = messages
        let until = max(when, Date().addingTimeInterval(60))
        onDone()
        Task { await model.snooze(list, until: until) }
    }
}

/// A quick choice of the date picker: the title over the computed day ("Tomorrow morning" / "Wed 2 Dec, 09:00"),
/// black while chosen, dimmer for a weekend day.
@MainActor
func reminderChoice(_ title: String, _ detail: String, selected: Bool, dimmed: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Slyy.font(13, .semibold))
            Text(detail).font(Slyy.mono(11)).opacity(0.75)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .foregroundStyle(selected ? Color.white : (dimmed ? Slyy.muted : Slyy.ink))
        .background(selected ? Slyy.ink : (dimmed ? Slyy.sidebar : Color.white))
        .overlay(Rectangle().stroke(selected ? Slyy.ink : Slyy.line, lineWidth: 1))
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
}

/// Send Later: when the mail goes out (right-click or long-press on Send).
struct SendLaterPicker: View {
    let onPick: (Date) -> Void
    let onCancel: () -> Void
    @State private var when = SnoozeFormat.nextWorkingMorning()
    @State private var touched = false

    var body: some View {
        ReminderSheet(title: "Send later", hint: "Waits in the sidebar; Stop send keeps it in Drafts.",
                      primary: "Schedule", onCancel: onCancel, onPrimary: { onPick(max(when, Date().addingTimeInterval(60))) }) {
            WhenPicker(when: $when, touched: $touched, allDay: nil, verb: "Sends", suggestion: nil)
        }
    }
}

/// The shell of a reminder picker (Send later, Snooze, Follow up): the title, the form, a one-line hint,
/// Cancel and the primary button. A fixed width on the Mac (popovers and sheets size to their content), scrolling on iPhone.
struct ReminderSheet<Content: View>: View {
    let title: LocalizedStringKey
    let hint: LocalizedStringKey
    var width: CGFloat = 392
    let primary: LocalizedStringKey
    var disabled = false
    let onCancel: () -> Void
    let onPrimary: () -> Void
    @ViewBuilder var content: () -> Content

    var body: some View {
        Group {
            #if os(macOS)
            form.frame(width: width)
            #else
            ScrollView { form }
                .frame(maxWidth: 420)
            #endif
        }
        .background(Color.white)
    }

    var form: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(Slyy.font(17, .semibold))
            content()
            Text(hint)
                .hint()
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.slyyOutline)
                    .keyboardShortcut(.cancelAction)
                Button(primary, action: onPrimary)
                    .buttonStyle(.slyyPrimary(height: 34))
                    .keyboardShortcut(.defaultAction)
                    .disabled(disabled)
            }
        }
        .padding(18)
    }
}

/// When something happens (Send later, Snooze, Follow up), the same on Mac and iPhone: a result line ("Sends
/// Wed 2 Dec, 09:00 · in 18 h"), the suggestion and quick choices, two weeks of days from today (‹ › page), time presets
/// with Other… in 15-minute steps, and a typed day read by DateMentions. A day keeps the chosen time; today never
/// takes a time already past. Every pick sets `touched` (a suggestion found later then leaves it alone).
struct WhenPicker: View {
    @Binding var when: Date
    @Binding var touched: Bool
    /// Follow up: an "All day" button in the time row; nil: no all-day choice.
    var allDay: Binding<Bool>?
    /// "Sends", "Comes back", "Due".
    let verb: LocalizedStringKey
    var suggestion: DateMention?
    @State private var page = 0
    @State private var other = false
    @State private var typed = ""

    static let presets = [8, 9, 12, 14, 17]
    static let lastPage = 25

    var cal: Calendar { Calendar.current }
    var isAllDay: Bool { allDay?.wrappedValue ?? false }
    var isPreset: Bool { cal.component(.minute, from: when) == 0 && Self.presets.contains(cal.component(.hour, from: when)) }

    var body: some View {
        let now = Date()
        VStack(alignment: .leading, spacing: 14) {
            result(now)
            choices(now)
            days(now)
            times(now)
        }
        .onAppear { page = pageOf(when) }
        .onChange(of: when) { _, new in page = pageOf(new) }
    }

    func pageOf(_ d: Date) -> Int {
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day ?? 0
        return min(Self.lastPage, max(0, days / 14))
    }

    func dayAt(_ offset: Int, _ today: Date) -> Date {
        cal.date(byAdding: .day, value: offset, to: today) ?? today
    }

    // MARK: Result

    func result(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verb)
                .font(Slyy.font(10, .medium))
                .tracking(0.6)
                .textCase(.uppercase)
                .foregroundStyle(Slyy.muted)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(isAllDay ? String(localized: "\(SnoozeFormat.day(when)) · all day") : SnoozeFormat.dayTime(when))
                    .font(Slyy.font(20, .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Text(SnoozeFormat.relative(when, now: now, allDay: isAllDay))
                    .font(Slyy.mono(12))
                    .foregroundStyle(Slyy.accent)
                    .fixedSize()
            }
        }
        .foregroundStyle(Slyy.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Slyy.todayTint)
        .overlay(alignment: .leading) { Rectangle().fill(Slyy.accent).frame(width: 3) }
        .accessibilityElement(children: .combine)
    }

    // MARK: Quick choices

    func choices(_ now: Date) -> some View {
        VStack(spacing: 6) {
            if let s = suggestion {
                suggestionButton(s, SnoozeFormat.defaultTime(s, now: now), now)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
                ForEach(SnoozeFormat.quickChoices(now: now), id: \.self) { c in
                    reminderChoice(c.title, SnoozeFormat.line(c.date, now: now), selected: isPicked(c.date), dimmed: c.weekend) { pick(c.date) }
                }
            }
        }
    }

    func isPicked(_ date: Date) -> Bool { !isAllDay && abs(when.timeIntervalSince(date)) < 30 }

    /// "Suggested · Back on Thu 10 Dec, 09:00"; a date already past moves to the next half hour today.
    func suggestionButton(_ s: DateMention, _ date: Date, _ now: Date) -> some View {
        let on = isPicked(date)
        let line = cal.isDate(date, inSameDayAs: s.date)
            ? SnoozeFormat.label(s) + ", " + SnoozeFormat.time(date)
            : SnoozeFormat.label(s) + " → " + SnoozeFormat.line(date, now: now)
        return Button { pick(date) } label: {
            HStack(spacing: 8) {
                Image(systemName: "calendar").imageScale(.small)
                Text("Suggested").font(Slyy.font(13, .semibold))
                Spacer(minLength: 8)
                Text(line)
                    .font(Slyy.mono(11))
                    .opacity(0.75)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .foregroundStyle(on ? Color.white : Slyy.ink)
            .background(on ? Slyy.ink : Slyy.todayTint)
            .overlay(Rectangle().stroke(on ? Slyy.ink : Slyy.accent, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "The mail says “\(s.phrase)”"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    func pick(_ date: Date) {
        when = date
        if let allDay { allDay.wrappedValue = false }
        touched = true
        other = false
        typed = ""
    }

    // MARK: Days

    func days(_ now: Date) -> some View {
        let today = cal.startOfDay(for: now)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                SectionLabel("Day")
                Text(verbatim: "· " + SnoozeFormat.range(dayAt(page * 14, today), dayAt(page * 14 + 13, today)))
                    .font(Slyy.font(11))
                    .foregroundStyle(Slyy.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                pageButton("‹", "Previous two weeks") { page = max(0, page - 1) }
                    .disabled(page == 0)
                    .opacity(page == 0 ? 0.35 : 1)
                pageButton("›", "Next two weeks") { page = min(Self.lastPage, page + 1) }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
                ForEach(0..<14, id: \.self) { i in
                    dayCell(page * 14 + i, today)
                }
            }
            typedField(now)
        }
    }

    func pageButton(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: symbol)
                .font(Slyy.font(14))
                .foregroundStyle(Slyy.ink)
                .frame(width: 28, height: 26)
                .overlay(Rectangle().stroke(Slyy.line, lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    /// Weekday over the date ("Today" in blue, "1 Jan" on a month's first day); weekends dimmer.
    func dayCell(_ offset: Int, _ today: Date) -> some View {
        let d = dayAt(offset, today)
        let on = cal.isDate(d, inSameDayAs: when)
        let isToday = offset == 0
        let weekend = cal.isDateInWeekend(d)
        let number = cal.component(.day, from: d) == 1 && !isToday
            ? d.formatted(.dateTime.day().month(.abbreviated))
            : String(cal.component(.day, from: d))
        return Button { pickDay(d) } label: {
            VStack(spacing: 1) {
                Text(isToday ? String(localized: "Today") : d.formatted(.dateTime.weekday(.abbreviated)))
                    .font(Slyy.font(11))
                    .opacity(0.8)
                Text(number)
                    .font(Slyy.font(15, on || isToday ? .semibold : .regular))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 46)
            .foregroundStyle(on ? Color.white : (isToday ? Slyy.accent : (weekend ? Slyy.muted : Slyy.ink)))
            .background(on ? Slyy.ink : (weekend ? Slyy.sidebar : Color.white))
            .overlay(Rectangle().stroke(on ? Slyy.ink : (isToday ? Slyy.accent : Slyy.line), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SnoozeFormat.day(d))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    func pickDay(_ d: Date) {
        setDay(d)
        typed = ""
    }

    /// The day changes, the time stays; today with a time already past takes the next half hour.
    func setDay(_ d: Date) {
        let now = Date()
        var t = SnoozeFormat.day(of: d, keepingTimeOf: when)
        if !isAllDay && t < now.addingTimeInterval(300) { t = SnoozeFormat.nextHalfHour(after: now) }
        when = t
        touched = true
    }

    /// "Friday", "7.12.", "7 Dec", "morgen": sets the day only; anything else gets a small red note.
    func typedField(_ now: Date) -> some View {
        let typedDay = SnoozeFormat.typedDay(typed, now: now)
        let bad = !typed.isEmpty && typedDay == nil
        return HStack(spacing: 8) {
            Image(systemName: "pencil")
                .imageScale(.small)
                .foregroundStyle(Slyy.muted)
            TextField("Type a day: Friday, 7.12., 7 Dec, morgen…", text: $typed)
                .textFieldStyle(.plain)
                .font(Slyy.font(13))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            if bad {
                Text("days only: Friday, 7.12.")
                    .font(Slyy.mono(11))
                    .foregroundStyle(Slyy.danger)
                    .fixedSize()
            } else if let typedDay {
                Text(verbatim: "→ " + SnoozeFormat.day(typedDay))
                    .font(Slyy.mono(11))
                    .foregroundStyle(Slyy.accent)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 32)
        .overlay(Rectangle().stroke(bad ? Slyy.danger : Slyy.lineStrong, lineWidth: 1))
        .onChange(of: typed) { _, text in
            if let d = SnoozeFormat.typedDay(text) { setDay(d) }
        }
    }

    // MARK: Time

    func times(_ now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionLabel("Time")
            AddressFlow(spacing: 4, lastFills: false) {
                if let allDay {
                    Button("All day") { toggleAllDay(allDay) }
                        .buttonStyle(SlyyOutlineButtonStyle(height: 32, selected: allDay.wrappedValue, padding: 10))
                }
                ForEach(Self.presets, id: \.self) { hour in
                    presetButton(hour, now)
                }
                if other || (!isAllDay && !isPreset) {
                    stepper()
                } else {
                    Button("Other…") { other = true }
                        .buttonStyle(SlyyOutlineButtonStyle(height: 32, padding: 10))
                }
            }
        }
    }

    /// 8:00 … 17:00 on the chosen day; times already past today are disabled.
    func presetButton(_ hour: Int, _ now: Date) -> some View {
        let t = cal.date(bySettingHour: hour, minute: 0, second: 0, of: when) ?? when
        let past = t < now.addingTimeInterval(300)
        let on = !isAllDay && isPreset && cal.component(.hour, from: when) == hour
        return Button(String(hour) + ":00") { setTime(t, other: false) }
            .buttonStyle(SlyyOutlineButtonStyle(height: 32, selected: on, padding: 9))
            .disabled(past)
            .opacity(past ? 0.35 : 1)
            .help(past ? String(localized: "Already past today") : "")
    }

    func setTime(_ t: Date, other open: Bool) {
        when = t
        if let allDay { allDay.wrappedValue = false }
        touched = true
        other = open
    }

    /// − 14:45 +: 15-minute steps on the chosen day (odd minutes go to the next quarter), never into the past.
    func stepper() -> some View {
        let minutes = cal.component(.hour, from: when) * 60 + cal.component(.minute, from: when)
        let odd = !isAllDay && !isPreset
        return HStack(spacing: 0) {
            stepButton("−", "15 minutes earlier") { step(minutes, by: -1) }
            Rectangle().fill(Slyy.line).frame(width: 1)
            Text(verbatim: isAllDay ? "--:--" : String(format: "%02d:%02d", minutes / 60, minutes % 60))
                .font(Slyy.mono(12))
                .padding(.horizontal, 8)
                .frame(maxHeight: .infinity)
                .foregroundStyle(odd ? Color.white : Slyy.ink)
                .background(odd ? Slyy.ink : Color.white)
            Rectangle().fill(Slyy.line).frame(width: 1)
            stepButton("+", "15 minutes later") { step(minutes, by: 1) }
        }
        .frame(height: 32)
        .overlay(Rectangle().stroke(odd ? Slyy.ink : Slyy.lineStrong, lineWidth: 1))
    }

    func stepButton(_ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: symbol)
                .font(Slyy.font(14))
                .foregroundStyle(Slyy.ink)
                .frame(width: 26)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(label))
    }

    func step(_ minutes: Int, by direction: Int) {
        let m = direction > 0 ? (minutes / 15 + 1) * 15 : ((minutes + 14) / 15 - 1) * 15
        guard m >= 0, m < 24 * 60,
              let t = cal.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: when),
              t >= Date().addingTimeInterval(300) else { return }
        setTime(t, other: true)
    }

    func toggleAllDay(_ binding: Binding<Bool>) {
        binding.wrappedValue.toggle()
        if !binding.wrappedValue, when < Date().addingTimeInterval(300) { when = SnoozeFormat.nextHalfHour(after: Date()) }
        touched = true
    }
}
