import SwiftUI
import SlyyMailKit

struct CalendarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPhone: the list (agenda) or the day grid.
    @AppStorage("phoneCalendarMode") private var phoneMode: CalendarMode = .agenda

    var phone: Bool { sizeClass == .compact }

    var body: some View {
        VStack(spacing: 0) {
            if phone { phoneHeader } else { header }
            switch effectiveMode {
            case .agenda:
                AgendaListView(start: model.calendarDate) { model.moveCalendar(by: $0, in: .agenda) }
            case .month:
                MonthGridView()
            case .year:
                YearView()
            case .week, .day:
                TimeGridView(days: days, hourHeight: phone ? 64 : 48)
            }
            if !phone {
                Text("Double-click an empty slot to create an event. Repeating events keep their local time across daylight-saving changes.")
                    .font(Slyy.font(12)).foregroundStyle(Slyy.muted).padding(.horizontal, 16).padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }.ownHeaderScreen()
        .task(id: model.account?.id) { await model.loadEvents(force: false) }.refreshable { await model.loadEvents(force: true) }
    }

    var effectiveMode: CalendarMode {
        phone ? (phoneMode == .agenda ? .agenda : .day) : model.calendarMode
    }

    var days: [Date] {
        let r = model.range(for: model.calendarDate, mode: effectiveMode)
        return Calendar.current.days(from: r.0, count: Calendar.current.dateComponents([.day], from: r.0, to: r.1).day!)
    }

    /// The full header when it fits, else the compact one; the mode keys stay with the header, not with a variant.
    var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(compact: false)
            headerRow(compact: true)
        }.background {
            // d / w / m / a / y switch the view (no modifier). Year has no button.
            ForEach(CalendarMode.allCases) { mode in
                hiddenShortcut(mode.title, key(mode)) {
                    #if os(macOS)
                    let letter = String(mode.rawValue.prefix(1))
                    if textFieldTakes({ $0.insertText(letter, replacementRange: $0.selectedRange()) }) { return }
                    #endif
                    model.showCalendar(mode)
                }
            }
        }.headerBar(iOSTop: 12, bottom: 12)
    }

    /// Today, ‹ ›, the title, the view switch, the right column's toggle (Day, Week, Month), Meet now. `compact` (a
    /// narrow calendar): no week number, Meet now as its icon, and the title may shorten rather than push past the edge.
    func headerRow(compact: Bool) -> some View {
        HStack(spacing: 8) {
            Button("Today") { model.calendarDate = Date(); Task { await model.loadEvents(force: false) } }
                .buttonStyle(SlyyOutlineButtonStyle(strong: true))
            Button { model.moveCalendar(by: -1) } label: { Image(systemName: "chevron.left").frame(width: 12) }
                .buttonStyle(.slyyOutline).keyboardShortcut(.leftArrow, modifiers: [.command]).accessibilityLabel("Previous")
            Button { model.moveCalendar(by: 1) } label: { Image(systemName: "chevron.right").frame(width: 12) }
                .buttonStyle(.slyyOutline).keyboardShortcut(.rightArrow, modifiers: [.command]).accessibilityLabel("Next")
            (Text(model.calendarMode == .year ? model.calendarDate.formatted(.dateTime.year()) : model.calendarDate.formatted(.dateTime.month(.wide).year())).font(Slyy.font(20, .semibold))
             + Text(compact || [CalendarMode.month, .year, .agenda].contains(model.calendarMode) ? ""
                    : "  · " + String(localized: "week \(CalendarMode.week(of: model.calendarDate))")).font(Slyy.font(20)).foregroundStyle(Slyy.muted))
                .lineLimit(1).fixedSize(horizontal: !compact, vertical: false).layoutPriority(1).padding(.leading, 8)
            Spacer(minLength: 8)
            modeSegments(CalendarMode.switcher, selection: model.calendarMode, height: 32, pick: model.showCalendar)
                .help("Keys: D day · W week · M month · A agenda · Y year")
            if model.calendarMode.hasAgendaPanel {
                Button { model.toggleSidePanel() } label: { Image(systemName: "sidebar.right").frame(width: 16) }
                    .buttonStyle(SlyyOutlineButtonStyle(strong: true, selected: model.sidePanel != .hidden))
                    .help("Agenda column").accessibilityLabel("Agenda column")
            }
            Button { model.meetNow() } label: {
                if compact { Image(systemName: SlyyIcon.video) } else { Label("Meet now", systemImage: SlyyIcon.video) }
            }.buttonStyle(SlyyOutlineButtonStyle(strong: true)).help("Meet now").accessibilityLabel("Meet now")
        }
    }

    /// A mode's key: on the Mac always (a focused text field, e.g. an event's title, still gets its letter), on the iPad
    /// not while typing.
    func key(_ mode: CalendarMode) -> KeyboardShortcut? {
        #if os(macOS)
        mode.shortcut
        #else
        model.typingInField ? nil : mode.shortcut
        #endif
    }

    /// The view switch: one segment per mode, the selected one black (phone: also announced as selected).
    func modeSegments(_ modes: [CalendarMode], selection: CalendarMode, height: CGFloat, marksSelected: Bool = false,
                      pick: @escaping (CalendarMode) -> Void) -> some View {
        HStack(spacing: 0) {
            ForEach(modes) { m in
                Button { pick(m) } label: {
                    Text(m.title).lineLimit(1).fixedSize().font(Slyy.font(14, selection == m ? .semibold : .regular))
                        .foregroundStyle(selection == m ? Color.white : Slyy.ink).padding(.horizontal, 12)
                        .frame(minHeight: height).background(selection == m ? Slyy.ink : Color.white)
                }.buttonStyle(.plain).accessibilityAddTraits(marksSelected && selection == m ? .isSelected : [])
            }
        }.hairlineBorder(Slyy.lineStrong)
    }

    /// iPhone (M3): month title, new-event button, a strip of this week's days.
    var phoneHeader: some View {
        let week = model.range(for: model.calendarDate, mode: .week).0
        let weekDays = Calendar.current.days(from: week, count: 7)
        return VStack(spacing: 0) {
            HStack {
                Text(model.calendarDate.formatted(.dateTime.month(.wide))).font(Slyy.font(20, .bold))
                Spacer()
                modeSegments([.agenda, .day], selection: phoneMode, height: 44, marksSelected: true) { phoneMode = $0 }
                Button { model.newEvent(at: nil) } label: {
                    Image(systemName: "plus").foregroundStyle(.white).frame(width: 44, height: 44).background(Slyy.ink)
                }.buttonStyle(.plain).accessibilityLabel("New event")
            }.padding(.horizontal, 18).padding(.top, 8).padding(.bottom, 8)
            HStack(spacing: 0) {
                ForEach(weekDays, id: \.self) { d in
                    let selected = Calendar.current.isDate(d, inSameDayAs: model.calendarDate)
                    Button { model.calendarDate = d } label: {
                        VStack(spacing: 4) {
                            Text(d.formatted(.dateTime.weekday(.abbreviated))).font(Slyy.font(12)).foregroundStyle(selected ? Slyy.accent : Slyy.muted)
                            Text(d.formatted(.dateTime.day())).font(Slyy.font(16, selected ? .semibold : .regular))
                                .foregroundStyle(selected ? Color.white : Slyy.ink).frame(width: 32, height: 32)
                                .background(selected ? Slyy.accent : Color.clear, in: Circle())
                        }.frame(maxWidth: .infinity).padding(.vertical, 6)
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 10).padding(.bottom, 6).gesture(DragGesture(minimumDistance: 30).onEnded { v in
                model.moveCalendar(by: v.translation.width < 0 ? 1 : -1, in: .week)
            }).bottomHairline()
        }
    }
}

/// Day/week grid: day headers, all-day strip, hours; overlapping events side by side.
struct TimeGridView: View {
    @Environment(AppModel.self) private var model
    let days: [Date]
    var hourHeight: CGFloat = 48
    let gutter: CGFloat = 56

    var body: some View {
        GeometryReader { geo in
            let colWidth = max(40, (geo.size.width - gutter) / CGFloat(max(days.count, 1)))
            let byDay = CalendarEvent.byDay(model.visibleEvents, days: days)
            let tasksByDay = CalendarTask.byDay(model.visibleTasks, days: days)
            VStack(spacing: 0) {
                if days.count > 1 { dayHeaders(colWidth) }
                allDayStrip(colWidth, byDay: byDay, tasks: tasksByDay)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        HStack(alignment: .top, spacing: 0) {
                            hourLabels
                            ForEach(days, id: \.self) { day in
                                dayColumn(day, width: colWidth, events: byDay[day] ?? [], tasks: (tasksByDay[day] ?? []).filter { !$0.showsAllDay(on: day) })
                            }
                        }.frame(height: hourHeight * 24)
                    }.onAppear { proxy.scrollTo(8, anchor: .top) }
                }
            }
        }
    }

    func dayHeaders(_ w: CGFloat) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(days, id: \.self) { d in
                let today = Calendar.current.isDateInToday(d)
                VStack(alignment: .leading, spacing: 0) {
                    Text(d.formatted(.dateTime.weekday(.abbreviated))).font(Slyy.font(13)).foregroundStyle(today ? Slyy.accent : Slyy.muted)
                    Text(d.formatted(.dateTime.day()))
                        .font(Slyy.font(18, today ? .bold : .medium)).foregroundStyle(today ? Slyy.accent : Slyy.ink)
                }.padding(8).frame(width: w, alignment: .leading)
                .overlay(alignment: .leading) { Rectangle().fill(Slyy.line).frame(width: 1) }
            }
        }
    }

    func allDayStrip(_ w: CGFloat, byDay: [Date: [CalendarEvent]], tasks: [Date: [CalendarTask]]) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("all-day").font(Slyy.font(12)).foregroundStyle(Slyy.muted)
                .frame(width: gutter - 6, alignment: .trailing).padding(.trailing, 6).padding(.top, 4)
            ForEach(days, id: \.self) { d in
                VStack(spacing: 2) {
                    ForEach((byDay[d] ?? []).filter(\.isAllDay)) { e in
                        Button { model.selectedEvent = e } label: { EventChip(event: e) }.buttonStyle(.plain)
                    }
                    // Tasks due that day (and overdue ones on today), after the events.
                    ForEach((tasks[d] ?? []).filter { $0.showsAllDay(on: d) }) { t in
                        Button { model.selectedTask = t } label: {
                            TaskChip(task: t, day: d, selected: model.selectedTask?.id == t.id)
                        }.buttonStyle(.plain)
                    }
                }.padding(3).frame(width: w, alignment: .top).overlay(alignment: .leading) { Rectangle().fill(Slyy.line).frame(width: 1) }
            }
        }.frame(minHeight: 26).overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }.bottomHairline()
    }

    var hourLabels: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { h in
                // Label sits just below its hour line; padding stays inside the fixed row height so rows never drift.
                Text(String(format: "%02d:00", h)).font(Slyy.font(12)).foregroundStyle(Slyy.muted).padding(.top, 2).padding(.trailing, 6)
                    .frame(width: gutter, height: hourHeight, alignment: .topTrailing).id(h)
            }
        }
    }

    /// `events`: the day's slice from CalendarEvent.byDay; `tasks`: the day's tasks shown at their time.
    func dayColumn(_ day: Date, width: CGFloat, events: [CalendarEvent], tasks: [CalendarTask]) -> some View {
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: day)!
        let today = Calendar.current.isDateInToday(day)
        let fill = today ? Slyy.todayTint : (Calendar.current.isDateInWeekend(day) ? Slyy.sidebar : Color.white)
        let timed = events.filter { !$0.isAllDay }
        let layout = Self.layout(timed)
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { _ in
                    Rectangle().fill(fill)
                        .frame(height: hourHeight).overlay(alignment: .top) { Rectangle().fill(Slyy.line).frame(height: 1) }
                }
            }.contentShape(Rectangle()).onTapGesture(count: 2, coordinateSpace: .local) { p in
                let minutes = Int(p.y / hourHeight * 60) / 30 * 30
                model.newEvent(at: Calendar.current.date(byAdding: .minute, value: minutes, to: day))
            }
            ForEach(timed) { e in
                let slot = layout[e.id] ?? (0, 1)
                let start = max(e.start, day)
                let end = min(e.end, dayEnd)
                let y = CGFloat(start.timeIntervalSince(day) / 3600) * hourHeight
                let h = max(22, CGFloat(end.timeIntervalSince(start) / 3600) * hourHeight - 2)
                let w = (width - 6) / CGFloat(slot.1)
                Button { model.selectedEvent = e } label: {
                    EventBlock(event: e, selected: model.selectedEvent?.id == e.id, compact: h < 40)
                }.buttonStyle(.plain).frame(width: max(10, w - 2), height: h).offset(x: 3 + CGFloat(slot.0) * w, y: y + 1)
            }
            // Timed tasks: a one-line marker at their time, over the events.
            ForEach(tasks) { t in
                Button { model.selectedTask = t } label: {
                    TaskChip(task: t, day: day, showTime: true, selected: model.selectedTask?.id == t.id)
                }.buttonStyle(.plain).frame(width: max(10, width - 10), height: 20)
                .offset(x: 5, y: CGFloat(t.due.timeIntervalSince(day) / 3600) * hourHeight + 1)
            }
            if today {
                let y = CGFloat(Date().timeIntervalSince(day) / 3600) * hourHeight
                Rectangle().fill(Slyy.accent).frame(height: 2).offset(y: y).allowsHitTesting(false)
            }
        }.frame(width: width, height: hourHeight * 24).overlay(alignment: .leading) { Rectangle().fill(Slyy.line).frame(width: 1) }
    }

    /// Column index and column count for overlapping events.
    static func layout(_ events: [CalendarEvent]) -> [String: (Int, Int)] {
        let sorted = events.sorted { ($0.start, $1.end) < ($1.start, $0.end) }
        var result: [String: (Int, Int)] = [:]
        var cluster: [CalendarEvent] = []
        var columnsEnd: [Date] = []
        var clusterEnd = Date.distantPast
        func flush() {
            for e in cluster { result[e.id] = (result[e.id]?.0 ?? 0, columnsEnd.count) }
            cluster = []
            columnsEnd = []
        }
        for e in sorted {
            if e.start >= clusterEnd { flush() }
            // The first column free again, else a new one.
            let col = columnsEnd.firstIndex(where: { $0 <= e.start }) ?? columnsEnd.count
            if col == columnsEnd.count { columnsEnd.append(e.end) }
            columnsEnd[col] = e.end
            result[e.id] = (col, 1)
            cluster.append(e)
            clusterEnd = max(clusterEnd, e.end)
        }
        flush()
        return result
    }
}

extension AppModel {
    /// The colour of the event's calendar (calendars are told apart by account and URL).
    func color(of event: CalendarEvent) -> Color { Color(hex: calendars.first { $0.id == event.calendarKey }?.color) ?? Slyy.accent }

    func iDeclined(_ event: CalendarEvent) -> Bool { myStatus(in: event) == .declined }
}

/// Tinted block with a 3 px top border in the calendar colour; solid accent when selected.
struct EventBlock: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent
    var selected = false
    var compact = false

    var body: some View {
        let color = model.color(of: event)
        let declined = model.iDeclined(event)
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                if event.videoURL != nil { Image(systemName: SlyyIcon.video).font(.system(size: 9, weight: .bold)) }
                Text(event.summary.isEmpty ? String(localized: "New event") : event.summary)
                    .font(Slyy.font(12, .semibold)).lineLimit(compact ? 1 : 2)
                if declined { Text("· declined").font(Slyy.font(12)) }
            }
            if !compact {
                Text(event.start.formatted(date: .omitted, time: .shortened)).font(Slyy.font(12))
                if let place = event.shownLocation { Text(place).font(Slyy.font(12)).lineLimit(1) }
            }
        }.foregroundStyle(selected ? Color.white : Slyy.ink).padding(.horizontal, 6).padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(selected ? Slyy.accent : color.opacity(0.14))
        .overlay(alignment: .leading) { AccountStripe(account: event.accountID) }
        .overlay(alignment: .top) { Rectangle().fill(selected ? Slyy.accent : color).frame(height: 3) }
        .overlay(selected ? Rectangle().stroke(Slyy.ink, lineWidth: 2).padding(-1) : nil).opacity(declined ? 0.55 : 1)
        .contentShape(Rectangle())
    }
}

struct EventChip: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent

    var body: some View {
        Text(event.summary).font(Slyy.font(12)).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2)
            .frame(maxWidth: .infinity, alignment: .leading).background(model.color(of: event).opacity(0.18))
            .overlay(alignment: .leading) { AccountStripe(account: event.accountID) }
    }
}

/// With several accounts: a thin bar in the event account's colour along the chip's left edge (fill keeps the calendar colour).
struct AccountStripe: View {
    @Environment(AppModel.self) private var model
    let account: UUID?

    var body: some View {
        if let tag = model.accountTag(account) {
            Rectangle().fill(tag.color).frame(width: 3).accessibilityHidden(true)
        }
    }
}

struct MonthGridView: View {
    @Environment(AppModel.self) private var model
    /// The narrow column of ISO week numbers at the start of each row.
    let weekColumn: CGFloat = 30

    var body: some View {
        let start = model.range(for: model.calendarDate, mode: .month).0
        let month = Calendar.current.component(.month, from: model.calendarDate)
        let days = Calendar.current.days(from: start, count: 42)
        let byDay = CalendarEvent.byDay(model.visibleEvents, days: days)
        let tasksByDay = CalendarTask.byDay(model.visibleTasks, days: days)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: weekColumn, height: 1)
                ForEach(0..<7, id: \.self) { i in
                    Text(days[i].formatted(.dateTime.weekday(.abbreviated)))
                        .font(Slyy.font(13)).foregroundStyle(Slyy.muted).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                }
            }.padding(.vertical, 6).bottomHairline()
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<6, id: \.self) { row in
                    GridRow {
                        let week = CalendarMode.week(of: days[row * 7])
                        Text("\(week)").font(Slyy.font(12)).foregroundStyle(Slyy.muted).frame(width: weekColumn)
                            .padding(.top, 12).gridCellAnchor(.top).accessibilityLabel("week \(week)")
                        ForEach(0..<7, id: \.self) { col in
                            let day = days[row * 7 + col]
                            cell(day, inMonth: Calendar.current.component(.month, from: day) == month, events: byDay[day] ?? [], tasks: tasksByDay[day] ?? [])
                        }
                    }
                }
            }
        }
    }

    /// `list`: the day's slice from CalendarEvent.byDay; `tasks`: from CalendarTask.byDay. Three lines at most, events first.
    func cell(_ day: Date, inMonth: Bool, events list: [CalendarEvent], tasks: [CalendarTask]) -> some View {
        let today = Calendar.current.isDateInToday(day)
        let shownTasks = tasks.prefix(max(0, 3 - list.count))
        return VStack(alignment: .leading, spacing: 3) {
            Text(day.formatted(.dateTime.day())).font(Slyy.font(15, today ? .bold : .regular))
                .foregroundStyle(today ? Color.white : (inMonth ? Slyy.ink : Slyy.lineStrong))
                .frame(minWidth: 26, minHeight: 26).background(today ? Slyy.accent : Color.clear, in: Circle())
            ForEach(list.prefix(3)) { e in
                Button { model.selectedEvent = e } label: {
                    HStack(spacing: 4) {
                        HStack(spacing: 1) {
                            if let tag = model.accountTag(e.accountID) { Rectangle().fill(tag.color).frame(width: 2, height: 15) }
                            Rectangle().fill(model.color(of: e)).frame(width: 3, height: 15)
                        }
                        Text(e.isAllDay ? e.summary : "\(e.start.formatted(date: .omitted, time: .shortened)) \(e.summary)").lineLimit(1)
                    }.font(Slyy.font(13)).foregroundStyle(Slyy.ink)
                }.buttonStyle(.plain)
            }
            ForEach(shownTasks) { t in
                Button { model.selectedTask = t } label: { TaskMonthLine(task: t, day: day) }.buttonStyle(.plain)
            }
            let hidden = max(0, list.count - 3) + tasks.count - shownTasks.count
            if hidden > 0 { Text("+\(hidden) more").font(Slyy.font(12)).foregroundStyle(Slyy.muted) }
            Spacer(minLength: 0)
        }.padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).frame(minHeight: 84)
        .background(Calendar.current.isDateInWeekend(day) ? Slyy.sidebar : Color.white).contentShape(Rectangle())
        .overlay(alignment: .topLeading) { Rectangle().stroke(Slyy.line, lineWidth: 0.5) }
        .onTapGesture(count: 2) { model.newEvent(at: Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: day)) }
        .onTapGesture {
            model.calendarDate = day
            model.calendarMode = .day
        }
    }
}

/// The agenda (key A; the iPhone's list; the desktop's side panel): the `CalendarMode.agendaDays` from `start`, only days
/// with events or tasks, grouped by day (`CalendarEvent.agenda`); buttons above and below page to earlier and later days.
struct AgendaListView: View {
    @Environment(AppModel.self) private var model
    let start: Date
    /// -1: the earlier window, 1: the later one.
    let page: (Int) -> Void

    var body: some View {
        let days = CalendarEvent.agenda(from: start, count: CalendarMode.agendaDays,
                                        events: model.visibleEvents, tasks: model.visibleTasks)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Button("Previous \(CalendarMode.agendaDays) days") { page(-1) }.buttonStyle(.slyyOutline).padding(18)
                if days.isEmpty {
                    Text("No events").font(Slyy.font(14)).foregroundStyle(Slyy.muted)
                        .padding(.horizontal, 18).padding(.vertical, 12)
                }
                ForEach(days) { day in
                    Section {
                        ForEach(day.events) { e in
                            AgendaRow(event: e).contentShape(Rectangle()).onTapGesture { model.selectedEvent = e }
                        }
                        ForEach(day.tasks) { t in
                            AgendaTaskRow(task: t, day: day.date)
                                .contentShape(Rectangle()).onTapGesture { model.selectedTask = t }
                        }
                    } header: { dayHeader(day.date) }
                }
                Button("Next \(CalendarMode.agendaDays) days") { page(1) }.buttonStyle(.slyyOutline).padding(18)
            }
        }.id(start) // a new page starts at its top
    }

    func dayHeader(_ d: Date) -> some View {
        let today = Calendar.current.isDateInToday(d)
        return HStack(spacing: 8) {
            Text((today ? String(localized: "Today") + " · " : "") + d.formatted(.dateTime.weekday(.wide)))
                .font(Slyy.font(13, .semibold)).foregroundStyle(today ? Slyy.accent : Slyy.ink)
            Text(d.formatted(.dateTime.day().month(.wide))).font(Slyy.font(13)).foregroundStyle(Slyy.muted)
            Spacer()
        }.textCase(nil).padding(.horizontal, 18).padding(.vertical, 8).background(Slyy.panel).bottomHairline()
    }
}

/// The calendar's right column beside Day, Week and Month (no event open): the agenda from today, paged on its own.
struct AgendaSidePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Agenda").font(Slyy.font(17, .semibold))
                Spacer(minLength: 8)
                Button("Today") { model.pageAgendaPanel(by: 0) }.buttonStyle(SlyyOutlineButtonStyle(strong: true))
            }.frame(minHeight: 32).headerBar(iOSTop: 12, bottom: 12)
            AgendaListView(start: model.agendaPanelStart) { model.pageAgendaPanel(by: $0) }
        }
    }
}

struct AgendaRow: View {
    @Environment(AppModel.self) private var model
    let event: CalendarEvent

    var body: some View {
        let declined = model.iDeclined(event)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .trailing, spacing: 2) {
                if event.isAllDay {
                    Text("all day").font(Slyy.mono(11))
                } else {
                    Text(event.start.formatted(date: .omitted, time: .shortened)).font(Slyy.mono(11))
                    Text(event.end.formatted(date: .omitted, time: .shortened)).font(Slyy.mono(11)).foregroundStyle(Slyy.muted)
                }
            }.frame(width: 58, alignment: .trailing)
            Rectangle().fill(model.color(of: event)).frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(event.summary.isEmpty ? String(localized: "New event") : event.summary)
                    .font(Slyy.font(15, .semibold)).strikethrough(declined).lineLimit(2)
                if let place = event.shownLocation {
                    Text(place).font(Slyy.font(13)).foregroundStyle(Slyy.muted).lineLimit(1)
                }
                if let tag = model.accountTag(event.accountID) { AccountTagLabel(tag: tag).font(Slyy.font(12)).foregroundStyle(Slyy.muted) }
            }
            Spacer(minLength: 8)
            if let v = event.videoURL, !event.isAllDay, event.end > Date() {
                Button("Join") { model.join(v) }.buttonStyle(.slyyAccent(height: 32))
            }
        }.padding(.horizontal, 18).padding(.vertical, 12).opacity(declined ? 0.55 : 1).bottomHairline()
        .accessibilityElement(children: .combine)
    }
}

/// Year view (key Y): twelve small months; days with events carry a dot, today is marked. A click on a day opens it.
struct YearView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let cal = Calendar.current
        let year = cal.dateInterval(of: .year, for: model.calendarDate)!.start
        let days = cal.days(from: year, count: cal.range(of: .day, in: .year, for: year)!.count)
        let busy = Set(CalendarEvent.byDay(model.visibleEvents, days: days).filter { !$0.value.isEmpty }.keys)
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 24)], spacing: 24) {
                ForEach(0..<12, id: \.self) { i in month(cal.date(byAdding: .month, value: i, to: year)!, busy: busy) }
            }.padding(24)
        }
    }

    func month(_ first: Date, busy: Set<Date>) -> some View {
        let cal = Calendar.current
        let lead = cal.dateComponents([.day], from: model.range(for: first, mode: .month).0, to: first).day!
        let count = cal.range(of: .day, in: .month, for: first)!.count
        let cells: [Date?] = Array(repeating: nil, count: lead) + (0..<count).map { cal.date(byAdding: .day, value: $0, to: first) }
        return VStack(alignment: .leading, spacing: 6) {
            Button { model.calendarDate = first; model.showCalendar(.month) } label: {
                Text(first.formatted(.dateTime.month(.wide))).font(Slyy.font(15, .semibold))
            }.buttonStyle(.plain)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 7), spacing: 2) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, day in
                    if let day {
                        let today = cal.isDateInToday(day)
                        Button { model.calendarDate = day; model.showCalendar(.day) } label: {
                            VStack(spacing: 1) {
                                Text("\(cal.component(.day, from: day))").font(Slyy.font(12, today ? .semibold : .regular))
                                    .foregroundStyle(today ? Color.white : Slyy.ink).frame(width: 22, height: 22)
                                    .background(today ? Slyy.accent : Color.clear)
                                Circle().fill(busy.contains(day) ? Slyy.accent : Color.clear).frame(width: 4, height: 4)
                            }.frame(maxWidth: .infinity).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    } else { Color.clear.frame(height: 27) }
                }
            }
        }
    }
}
