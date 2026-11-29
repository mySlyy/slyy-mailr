import SwiftUI
import SlyyMailKit

/// "Follow up…" chosen from a message menu: the mail, its text if shown, and the date it mentions if known.
struct FollowUpRequest: Identifiable {
    let id = UUID()
    var summary: MessageSummary
    var parsed: ParsedMessage?
    var suggestion: DateMention?
}

enum TaskFormat {
    /// "Mon 7 Dec" for a day, "Mon 7 Dec, 09:00" for a time.
    static func due(_ t: CalendarTask) -> String {
        t.isAllDay ? SnoozeFormat.day(t.due) : SnoozeFormat.dayTime(t.due)
    }

    static func title(_ t: CalendarTask) -> String {
        t.summary.isEmpty ? String(localized: "Task") : t.summary
    }
}

/// Picks when to follow up on a mail: the title, quick choices, a day (all-day) or a day and time, an optional note.
/// The task goes into the account's calendar (SOGo: as a task of the personal calendar).
struct FollowUpPicker: View {
    @Environment(AppModel.self) private var model
    let request: FollowUpRequest
    var onDone: () -> Void
    @State private var title: String
    @State private var when: Date
    @State private var allDay = false
    @State private var note = ""
    @State private var found: DateMention?
    @State private var touched = false
    @State private var saving = false

    init(request: FollowUpRequest, onDone: @escaping () -> Void) {
        self.request = request
        self.onDone = onDone
        _title = State(initialValue: AppModel.followUpTitle(request.summary))
        _when = State(initialValue: SnoozeFormat.defaultTime(request.suggestion))
    }

    var best: DateMention? { request.suggestion ?? found }

    var body: some View {
        Group {
            #if os(macOS)
            content.frame(width: 360)
            #else
            ScrollView { content }
                .frame(maxWidth: 420)
            #endif
        }
        .background(Color.white)
        .task {
            guard request.suggestion == nil, let m = await model.dateSuggestion(for: request.summary) else { return }
            found = m
            if !touched { when = SnoozeFormat.defaultTime(m) }
        }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Follow up").font(Slyy.font(17, .semibold))
                Text("A task in your calendar on that day, linked to this mail.")
                    .font(Slyy.font(13))
                    .foregroundStyle(Slyy.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Title", text: $title)
                .textFieldStyle(SlyyFieldStyle(padding: 8))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { choices }
                VStack(alignment: .leading, spacing: 6) { choices }
            }
            Toggle("All day", isOn: $allDay)
                .toggleStyle(SlyyCheckboxStyle())
                .font(Slyy.font(13))
            picker
            TextField("Note (optional)", text: $note, axis: .vertical)
                .lineLimit(2...5)
                .textFieldStyle(SlyyFieldStyle(padding: 8))
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { onDone() }
                    .buttonStyle(.slyyOutline)
                    .keyboardShortcut(.cancelAction)
                Button("Add follow-up") { Task { await save() } }
                    .buttonStyle(.slyyPrimary(height: 34))
                    .keyboardShortcut(.defaultAction)
                    .disabled(saving)
            }
        }
        .padding(18)
    }

    func save() async {
        saving = true
        let ok = await model.addFollowUp(for: request.summary, parsed: request.parsed, title: title, due: when, allDay: allDay, note: note)
        saving = false
        if ok { onDone() }
    }

    @ViewBuilder
    var picker: some View {
        let binding = Binding(get: { when }, set: { when = $0; touched = true })
        #if os(macOS)
        VStack(alignment: .leading, spacing: 8) {
            DatePicker("Date", selection: binding, displayedComponents: [.date])
                .datePickerStyle(.graphical)
                .labelsHidden()
            if !allDay {
                DatePicker("Time", selection: binding, displayedComponents: [.hourAndMinute])
                    .datePickerStyle(.stepperField)
                    .font(Slyy.font(13))
            }
        }
        #else
        let components: DatePickerComponents = allDay ? .date : [.date, .hourAndMinute]
        DatePicker("Due", selection: binding, displayedComponents: components)
            .datePickerStyle(.graphical)
            .font(Slyy.font(14))
        #endif
    }

    @ViewBuilder
    var choices: some View {
        if let b = best {
            choice(String(localized: "Suggested"), allDay ? b.date : SnoozeFormat.defaultTime(b))
                .help(SnoozeFormat.label(b))
        }
        choice(allDay ? String(localized: "Tomorrow") : String(localized: "Tomorrow 9:00"), SnoozeFormat.tomorrowMorning())
        choice(allDay ? String(localized: "Next Monday") : String(localized: "Next Monday 9:00"), SnoozeFormat.nextMondayMorning())
    }

    func choice(_ title: String, _ date: Date) -> some View {
        let selected = allDay ? Calendar.current.isDate(when, inSameDayAs: date) : abs(when.timeIntervalSince(date)) < 30
        return Button(title) {
            // A day keeps the time already chosen (it only matters when "All day" is turned off again).
            when = allDay ? Self.day(of: date, keepingTimeOf: when) : date
            touched = true
        }
        .buttonStyle(SlyyOutlineButtonStyle(height: 28, selected: selected))
    }

    static func day(of day: Date, keepingTimeOf time: Date) -> Date {
        let cal = Calendar.current
        let t = cal.dateComponents([.hour, .minute], from: time)
        return cal.date(bySettingHour: t.hour ?? 9, minute: t.minute ?? 0, second: 0, of: day) ?? day
    }
}

// MARK: - Tasks in the calendar

/// A task in the calendar: deliberately quieter than an event (no fill, dashed hairline, a check circle, grey text);
/// done ones struck through and faded; an overdue one (shown on today) says so in a muted red.
struct TaskChip: View {
    let task: CalendarTask
    /// The day it is shown on (overdue tasks show on today).
    let day: Date
    var showTime = false
    var selected = false

    var overdue: Bool { task.isOverdue() && Calendar.current.isDateInToday(day) }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: task.isDone ? "checkmark.circle" : "circle")
                .font(.system(size: 10))
            if showTime && !task.isAllDay && !overdue {
                Text(task.due.formatted(date: .omitted, time: .shortened)).font(Slyy.font(11))
            }
            Text(TaskFormat.title(task))
                .strikethrough(task.isDone)
                .lineLimit(1)
            if overdue {
                Text("overdue").font(Slyy.font(11)).foregroundStyle(Slyy.danger.opacity(0.8)).fixedSize()
            }
        }
        .font(Slyy.font(12))
        .foregroundStyle(Slyy.ink2)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
        .overlay(Rectangle().strokeBorder(selected ? Slyy.ink2 : Slyy.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .opacity(task.isDone ? 0.5 : 1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Task: \(TaskFormat.title(task))") + Text(overdue ? ", " + String(localized: "overdue") : (task.isDone ? ", " + String(localized: "done") : "")))
    }
}

/// One task line in a month cell (like an event line there, with a circle instead of the colour bar).
struct TaskMonthLine: View {
    let task: CalendarTask
    let day: Date

    var body: some View {
        let overdue = task.isOverdue() && Calendar.current.isDateInToday(day)
        HStack(spacing: 4) {
            Image(systemName: task.isDone ? "checkmark.circle" : "circle").font(.system(size: 9))
            Text(task.isAllDay || overdue ? TaskFormat.title(task) : "\(task.due.formatted(date: .omitted, time: .shortened)) \(TaskFormat.title(task))")
                .strikethrough(task.isDone)
                .lineLimit(1)
        }
        .font(Slyy.font(11))
        .foregroundStyle(overdue ? Slyy.danger.opacity(0.8) : Slyy.ink2)
        .opacity(task.isDone ? 0.5 : 1)
        .accessibilityLabel(Text("Task: \(TaskFormat.title(task))"))
    }
}

/// A task in the iPhone agenda list.
struct AgendaTaskRow: View {
    @Environment(AppModel.self) private var model
    let task: CalendarTask
    let day: Date

    var body: some View {
        let overdue = task.isOverdue() && Calendar.current.isDateInToday(day)
        HStack(alignment: .top, spacing: 12) {
            Group {
                if overdue {
                    Text("overdue").foregroundStyle(Slyy.danger.opacity(0.8))
                } else if task.isAllDay {
                    Text("all day")
                } else {
                    Text(task.due.formatted(date: .omitted, time: .shortened))
                }
            }
            .font(Slyy.mono(11))
            .frame(width: 58, alignment: .trailing)
            Button { Task { await model.toggleDone(task) } } label: {
                Image(systemName: task.isDone ? "checkmark.circle" : "circle").foregroundStyle(Slyy.ink2)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(task.isDone ? "Mark not done" : "Mark done"))
            VStack(alignment: .leading, spacing: 3) {
                Text(TaskFormat.title(task))
                    .font(Slyy.font(15))
                    .foregroundStyle(Slyy.ink2)
                    .strikethrough(task.isDone)
                    .lineLimit(2)
                if let line = task.mailLine {
                    Text(line).font(Slyy.font(13)).foregroundStyle(Slyy.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .opacity(task.isDone ? 0.5 : 1)
        .bottomHairline()
    }
}

/// Task details (calendar aside on desktop, sheet on iPhone): title, due, note, the mail, done / delete.
struct TaskDetailView: View {
    @Environment(AppModel.self) private var model
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let task: CalendarTask
    @State private var confirmDelete = false
    @State private var opening = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Label { Text("Task") } icon: { Image(systemName: "circle") }
                        .font(Slyy.font(12))
                        .foregroundStyle(Slyy.muted)
                    Spacer()
                    Button { model.selectedTask = nil } label: { Image(systemName: "xmark").foregroundStyle(Slyy.muted) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close")
                }
                Text(TaskFormat.title(task))
                    .font(Slyy.font(20, .semibold))
                    .strikethrough(task.isDone)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Text(String(localized: "Due \(TaskFormat.due(task))"))
                        .foregroundStyle(Slyy.ink2)
                    if task.isOverdue() {
                        Text("· overdue").foregroundStyle(Slyy.danger.opacity(0.8))
                    } else if task.isDone, let done = task.completedAt {
                        Text("· done \(SnoozeFormat.day(done))").foregroundStyle(Slyy.muted)
                    }
                }
                if let tag = model.accountTag(task.accountID) {
                    AccountTagLabel(tag: tag, titled: true).font(Slyy.font(13)).foregroundStyle(Slyy.ink2)
                }
                if !task.notes.isEmpty {
                    Text(task.notes)
                        .font(Slyy.font(13))
                        .foregroundStyle(Slyy.ink2)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                }
                if let line = task.mailLine {
                    VStack(alignment: .leading, spacing: 6) {
                        SectionLabel("Mail")
                        Text(line).font(Slyy.font(13)).foregroundStyle(Slyy.ink2).textSelection(.enabled)
                        if task.messageID != nil {
                            Button { Task { await openMail() } } label: {
                                Label("Open mail", systemImage: SlyyIcon.mail)
                            }
                            .buttonStyle(SlyyOutlineButtonStyle(strong: true))
                            .disabled(opening)
                        }
                    }
                }
                Button(task.isDone ? "Mark not done" : "Mark done") { Task { await model.toggleDone(task) } }
                    .buttonStyle(SlyyOutlineButtonStyle(strong: true, fullWidth: true))
                Button("Delete…", role: .destructive) { confirmDelete = true }
                    .buttonStyle(.plain)
                    .foregroundStyle(Slyy.danger)
                    .padding(.top, 8)
            }
            .padding(20)
            #if os(macOS)
            .padding(.top, 10)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Slyy.body)
        .foregroundStyle(Slyy.ink)
        .background(Color.white)
        .confirmationDialog(String(localized: "Delete this task?"), isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { Task { await model.deleteTask(task) } }
        }
    }

    func openMail() async {
        opening = true
        defer { opening = false }
        guard let m = await model.openTaskMail(task) else { return }
        #if os(macOS)
        openWindow(value: m)
        #else
        _ = m // iOS: the model already shows it in the mail view
        #endif
    }
}
