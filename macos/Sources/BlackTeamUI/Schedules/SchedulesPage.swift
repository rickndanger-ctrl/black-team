import SwiftUI
import BlackTeamKit

func scheduleKindTitle(_ kind: String) -> String {
    switch kind { case "chat": return "Chat"; case "agent": return "Code"; case "rematch": return "Rematch"; default: return kind.capitalized }
}

struct SchedulesPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @State private var inbox = false
    @State private var editing: Schedule?
    @State private var deleting: Schedule?

    private var templates: [Schedule] {
        [Schedule(name: "Morning Mail & Calendar Triage", kind: "personal", message: "Review my unread mail and calendar for today and summarize what needs attention.", when: .daily(hour: 7, minute: 15), permission: .readOnly),
         Schedule(name: "Morning Price & Release Briefing", kind: "chat", message: "Prepare a morning briefing on prices and releases.", when: .daily(hour: 7, minute: 0), permission: .readOnly),
         Schedule(name: "Overnight Rematch (Agent Gym)", kind: "rematch", message: "", when: .daily(hour: 2, minute: 0), permission: .allowInProject),
         Schedule(name: "Weekday Repo Health Sweep", kind: "agent", message: "Review the repository's health and report findings.", when: .weekdays(hour: 7, minute: 30), permission: .readOnly),
         Schedule(name: "Nightly Vault Digest", kind: "chat", message: "Summarize the latest activity in the vault.", when: .daily(hour: 23, minute: 30), permission: .readOnly)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            statusStrip
            HStack(spacing: 8) {
                sectionButton("Schedules", selected: !inbox) { inbox = false }
                sectionButton(model.waitingCount > 0 ? "Inbox  \(model.waitingCount)" : "Inbox", selected: inbox) { inbox = true }
                Spacer()
                if !inbox { Button("New schedule") { editing = Schedule(name: "", message: "", when: .daily(hour: 9, minute: 0)) }.buttonStyle(.btPrimary) }
            }
            if inbox { inboxContent } else { schedulesContent }
        }
        .onAppear { model.refreshSchedules() }
        .sheet(item: $editing) { schedule in ScheduleEditor(model: model, schedule: schedule) }
        .confirmationDialog("Delete this schedule?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let deleting { model.deleteSchedule(id: deleting.id) }; deleting = nil }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text(deleting?.name ?? "") }
    }

    private var statusStrip: some View {
        let snapshot = model.schedulesSnapshot
        let status = snapshot?.serviceRunning == true ? "Background service active" : snapshot?.schedulerRunning == true ? "In-app scheduler active while Black Team is open" : "Scheduler not active"
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock").foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 3) {
                Text(status).font(BTFont.body(12, .medium)).foregroundStyle(theme.ink)
                Text("Keep this Mac on and awake for scheduled runs.").btBody(11, 1.4, theme.muted)
            }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
    }

    private func sectionButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(BTFont.body(12, .medium)).foregroundStyle(selected || (title.hasPrefix("Inbox") && model.waitingCount > 0) ? theme.accent : theme.muted).padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? theme.surface2 : .clear))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? theme.line : .clear, lineWidth: 1)) }.buttonStyle(.plain)
    }

    private var schedulesContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("STARTER TEMPLATES").font(BTFont.mono(10, .medium)).tracking(1).foregroundStyle(theme.faint)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(templates, id: \.name) { template in
                        Button { editing = template } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(template.name).font(BTFont.body(12, .medium)).foregroundStyle(theme.ink).lineLimit(2)
                                Text(template.when.describe()).font(BTFont.mono(10)).foregroundStyle(theme.muted)
                            }.frame(width: 180, height: 52, alignment: .leading).padding(12)
                                .background(RoundedRectangle(cornerRadius: 8).fill(theme.surface2))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
                        }.buttonStyle(.plain)
                    }
                }
            }
            if (model.schedulesSnapshot?.schedules ?? []).isEmpty {
                Text("No schedules yet. Choose a template or create one.").btBody(12, 1.5, theme.muted).padding(.vertical, 12)
            }
            ForEach(model.schedulesSnapshot?.schedules ?? [], id: \.id) { schedule in scheduleRow(schedule) }
        }
    }

    private func scheduleRow(_ schedule: Schedule) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(schedule.name).font(BTFont.body(15, .semibold)).foregroundStyle(theme.ink)
                Spacer()
                if let state = model.schedulesSnapshot?.scheduleStates[schedule.id] {
                    if state == "running" { WarmWaveText(text: "Running", font: BTFont.mono(10, .medium)) }
                    else { Text(state.capitalized).font(BTFont.mono(10)).foregroundStyle(theme.muted) }
                }
                if !schedule.enabled { Text("Paused").font(BTFont.mono(10)).foregroundStyle(theme.muted) }
            }
            Text("\(schedule.when.describe()) · \(scheduleKindTitle(schedule.kind)) · \(schedule.permission.title) · \(model.status?.models.first(where: { $0.key == schedule.model })?.name ?? schedule.model ?? "Active model")")
                .btBody(11, 1.5, theme.muted)
            if let run = schedule.lastRun {
                Text("Last run: \(run.state.capitalized)\(run.note.isEmpty ? "" : " · " + run.note)").btBody(11, 1.5, theme.ink2).textSelection(.enabled)
            }
            HStack(spacing: 8) {
                Button("Run now") { model.runScheduleNow(id: schedule.id) }.buttonStyle(.btSecondary)
                Button(schedule.enabled ? "Pause" : "Resume") { model.toggleSchedule(id: schedule.id, enabled: !schedule.enabled) }.buttonStyle(.btSecondary)
                Button("Edit") { editing = schedule }.buttonStyle(.btSecondary)
                Button("Delete") { deleting = schedule }.buttonStyle(.btSecondary)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.line, lineWidth: 1))
    }

    private var inboxContent: some View {
        let items = model.schedulesSnapshot?.inbox ?? []
        return VStack(alignment: .leading, spacing: 12) {
            if items.isEmpty { Text("Your inbox is clear.").btBody(12, 1.5, theme.muted) }
            if items.contains(where: \.isWaiting) { Text("WAITING").font(BTFont.mono(10, .medium)).tracking(1).foregroundStyle(theme.faint) }
            ForEach(items.filter(\.isWaiting), id: \.id) { item in inboxCard(item) }
            if items.contains(where: { !$0.isWaiting }) { Text("RECENT").font(BTFont.mono(10, .medium)).tracking(1).foregroundStyle(theme.faint).padding(.top, 8) }
            ForEach(items.filter { !$0.isWaiting }, id: \.id) { item in inboxCard(item) }
        }
    }

    private func inboxCard(_ item: InboxItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text(item.scheduleName).font(BTFont.body(14, .semibold)).foregroundStyle(theme.ink); Spacer(); Text(item.state.capitalized).font(BTFont.mono(10)).foregroundStyle(item.isWaiting ? theme.accent : theme.muted) }
            if !item.question.isEmpty { Text(item.question).btBody(12, 1.5, theme.ink2).textSelection(.enabled) }
            if !item.command.isEmpty { Text(item.command).font(BTFont.mono(11)).foregroundStyle(theme.muted).textSelection(.enabled) }
            if item.isWaiting {
                HStack {
                    if item.kind == "note" {
                        if let threadID = item.threadId {
                            Button("Open report") { model.openThread(threadID) }.buttonStyle(.btPrimary)
                        }
                        Button("Dismiss") { model.dismissInboxNote(id: item.id) }.buttonStyle(.btSecondary)
                    } else {
                        Button("Approve") { model.answerInbox(id: item.id, approve: true) }.buttonStyle(.btPrimary)
                        Button("Deny") { model.answerInbox(id: item.id, approve: false) }.buttonStyle(.btSecondary)
                    }
                }
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.line, lineWidth: 1))
    }
}

extension Schedule: Identifiable {}

private struct ScheduleEditor: View {
    @ObservedObject var model: AppModel
    let schedule: Schedule
    @Environment(\.dismiss) private var dismiss
    @Environment(\.btTheme) private var theme
    @State private var name: String
    @State private var kind: String
    @State private var message: String
    @State private var recurrence: String
    @State private var minutes: Int
    @State private var time: Date
    @State private var permission: UnattendedPermission
    @State private var modelKey: String
    @State private var project: String
    @State private var enabled: Bool

    init(model: AppModel, schedule: Schedule) {
        self.model = model; self.schedule = schedule
        _name = State(initialValue: schedule.name); _kind = State(initialValue: schedule.kind); _message = State(initialValue: schedule.message)
        _recurrence = State(initialValue: schedule.when.kind.rawValue); _minutes = State(initialValue: schedule.when.minutes ?? 30)
        let date = schedule.when.at.map(Date.init(timeIntervalSince1970:)) ?? Calendar.current.date(bySettingHour: schedule.when.hour ?? 9, minute: schedule.when.minute ?? 0, second: 0, of: Date()) ?? Date()
        _time = State(initialValue: date); _permission = State(initialValue: schedule.permission)
        _modelKey = State(initialValue: schedule.model ?? ""); _project = State(initialValue: schedule.project ?? ""); _enabled = State(initialValue: schedule.enabled)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.schedulesSnapshot?.schedules.contains(where: { $0.id == schedule.id }) == true ? "Edit schedule" : "New schedule").font(BTFont.body(20, .semibold)).foregroundStyle(theme.ink)
            Form {
                TextField("Name", text: $name)
                Picker("Kind", selection: $kind) { Text("Chat").tag("chat"); Text("Code").tag("agent"); Text("Personal").tag("personal"); Text("Rematch").tag("rematch") }
                VStack(alignment: .leading) { Text(kind == "rematch" ? "Message (optional)" : "Message"); TextEditor(text: $message).frame(height: 85).overlay(RoundedRectangle(cornerRadius: 5).stroke(theme.line, lineWidth: 1)) }
                Picker("Recurrence", selection: $recurrence) { Text("Every").tag("every"); Text("Daily").tag("daily"); Text("Weekdays").tag("weekdays"); Text("Once").tag("once") }
                if recurrence == "every" { Stepper("Every \(minutes) minutes", value: $minutes, in: ScheduleWhen.shortestGap...ScheduleWhen.longestGap, step: 5) }
                else { DatePicker(recurrence == "once" ? "Date and time" : "Time", selection: $time, displayedComponents: recurrence == "once" ? [.date, .hourAndMinute] : [.hourAndMinute]) }
                Picker("Permission", selection: $permission) { ForEach(UnattendedPermission.allCases, id: \.rawValue) { Text($0.title).tag($0) } }
                Picker("Model", selection: $modelKey) { Text("Active model").tag(""); ForEach(model.status?.models ?? [], id: \.key) { Text($0.name).tag($0.key) } }
                Picker("Project", selection: $project) { Text("None").tag(""); ForEach(model.projects, id: \.id) { Text($0.name).tag($0.id) } }
                Toggle("Enabled", isOn: $enabled)
            }
            if let error = model.error { Text(error).btBody(11, 1.5, theme.muted) }
            HStack { Spacer(); Button("Cancel") { dismiss() }.buttonStyle(.btSecondary); Button("Save") { save() }.buttonStyle(.btPrimary) }
        }.padding(24).frame(width: 520).background(theme.surface)
    }
    private func save() {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: time)
        let when: ScheduleWhen
        switch recurrence {
        case "every": when = .every(minutes: minutes)
        case "weekdays": when = .weekdays(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        case "once": when = .once(at: time)
        default: when = .daily(hour: parts.hour ?? 0, minute: parts.minute ?? 0)
        }
        if recurrence == "once" && time <= Date() { model.error = "Choose a future date and time."; return }
        let existing = model.schedulesSnapshot?.schedules.contains(where: { $0.id == schedule.id }) == true
        if model.saveSchedule(id: existing ? schedule.id : nil, name: name, message: message, kind: kind, when: when, permission: permission, model: modelKey.isEmpty ? nil : modelKey, project: project.isEmpty ? nil : project, enabled: enabled) { dismiss() }
    }
}
