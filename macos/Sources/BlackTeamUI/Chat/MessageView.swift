import SwiftUI
import BlackTeamKit

/// One message in the conversation (the `<article class="message">` of App.jsx): a bordered card, the person's own
/// message pushed 10 percent in from the left on a slightly lighter ground.
struct MessageView: View, Equatable {
    let message: ChatMessage
    let fallbackModel: String
    let glowing: Bool
    let liveActivity: ResponseActivity?
    let busy: Bool
    let canRemember: Bool
    let canRetry: Bool
    /// The conversation has been sent to a cloud service, so memory plays no part in it.
    var cloud = false
    unowned let model: AppModel
    var threadId: String?

    static func == (a: MessageView, b: MessageView) -> Bool {
        a.message == b.message && a.fallbackModel == b.fallbackModel && a.glowing == b.glowing && a.liveActivity == b.liveActivity
            && a.busy == b.busy && a.canRemember == b.canRemember && a.canRetry == b.canRetry && a.threadId == b.threadId && a.cloud == b.cloud
    }

    @Environment(\.btTheme) private var theme
    @State private var hover = false

    var body: some View {
        if message.isUser {
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 80)
                userBubble
            }
        } else {
            modelBlock
        }
    }

    /// Right-aligned, tightly shrink-wrapped to its text, capped at 480pt for long messages — no "YOU" header, no border.
    private var userBubble: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(message.content.isEmpty ? (message.state == "writing" ? "\u{2026}" : "No response text.") : message.content)
                .btBody(13, 1.8, theme.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !message.images.isEmpty {
                ImagePreviews(items: message.images.map { PreviewItem(id: $0.id, name: $0.name, image: model.sentImage(threadId: threadId, $0)) })
                    .padding(.top, 10)
            }
            if cloud {
                Text("Memory is not used in cloud conversations.")
                    .font(BTFont.mono(10)).tracking(0.4).foregroundStyle(theme.faint).padding(.top, 10)
            }
        }
        .padding(.horizontal, 15).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(theme.surface2))
        .frame(maxWidth: 480, alignment: .trailing)
        .accessibilityElement(children: .contain)
    }

    /// Open text directly on the canvas — no bubble, no border, no shadow, with the little `/blackteam` mascot perched beside replies.
    private var modelBlock: some View {
        let showingLiveMascot = message.state == "writing" && liveActivity != nil
        return HStack(alignment: .top, spacing: 11) {
            if !showingLiveMascot {
                BlackTeamMascot(size: 26, animated: false, wearingShades: false)
                    .padding(.top, 1)
            }
            VStack(alignment: .leading, spacing: 0) {
                if !message.thinking.isEmpty {
                    BTPlainDetails(title: "Reasoning") {
                        Text(message.thinking).btBody(12, 1.8, theme.muted).padding(.top, 10)
                    }
                    .padding(.bottom, 14)
                }
                if message.state == "writing", let liveActivity {
                    ShadowThinkingStatus(activity: liveActivity, seed: message.id)
                        .padding(.bottom, message.content.isEmpty ? 0 : 10)
                }
                if !message.content.isEmpty {
                    MarkdownView(message.content)
                } else if !showingLiveMascot {
                    Text(message.state == "writing" ? "\u{2026}" : "No response text.")
                        .btBody(13, 1.8, theme.ink).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !message.recalled.isEmpty {
                    Text("Memory used: \(unique(message.recalled.map(\.title)).joined(separator: ", "))")
                        .font(BTFont.mono(10)).tracking(0.4).foregroundStyle(theme.faint).padding(.top, 10)
                        .help(message.recalled.map { "\($0.title): \($0.text)" }.joined(separator: "\n"))
                }
                if !message.changes.isEmpty { ChangesView(changes: message.changes, busy: busy) { model.undo($0) }.padding(.top, 14) }
                if !message.events.isEmpty { WorkLogView(events: message.events).padding(.top, 14) }
                if let draft = ScheduleDraft.extract(from: message.content) ?? message.events.lazy.compactMap({ ScheduleDraft.extract(from: $0.output) }).first {
                    ScheduleConfirmationCard(model: model, draft: draft).padding(.top, 14)
                }
                ForEach(message.artifacts) { file in FileCard(file: file, model: model).padding(.top, 14) }
                if message.state == "done" { WorkSummaryBadge(message: message, model: model) }
                footer
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hover = $0 }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var footer: some View {
        if !message.isUser, canRemember, message.state == "done", !message.content.isEmpty {
            // Shown on hover in the Linux app; here it stays out of the way until the pointer is over the card.
            if hover { RememberLink(model: model, message: message) }
        }
        if !message.note.isEmpty { note(message.note) }
        if message.state == "interrupted" { note("Response stopped. Any text already received is saved here.") }
        if !message.isUser, message.finishReason == "length" {
            note("This reply reached its length limit. Ask the model to continue, or choose a longer reply length for your next message.")
        }
        if message.state == "error" { note(message.error ?? "The response was interrupted. Try again when your model is ready.") }
        if !message.isUser, let engine = message.needsSignIn, let agent = AgentService.forEngine(engine) {
            SignInControl(model: model, agent: agent).padding(.top, 10)
        }
        if !message.isUser, let engine = message.needsUpdate, let agent = AgentService.forEngine(engine) {
            UpdateControl(model: model, agent: agent).padding(.top, 10)
        }
        if canRetry, ["error", "interrupted"].contains(message.state) {
            HStack(spacing: 14) {
                Button("Retry") { model.retryLast() }.buttonStyle(.btSecondary).disabled(busy)
                Button("Save to Rematch") { model.saveToRematch(message) }
                    .buttonStyle(.plain).font(BTFont.mono(10.5)).foregroundStyle(theme.muted).disabled(busy)
            }
            .padding(.top, 10)
        }
        if message.run != nil, !message.isUser, !busy, !message.rollbackNote.isEmpty, !message.rollbackReady, !message.rolledBack {
            note(message.rollbackNote)
        }
        if message.run != nil, !message.isUser, !busy, message.rollbackReady || message.rolledBack, message.state != "writing" {
            RollBackControl(model: model, message: message).padding(.top, 10)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).btBody(11, 1.5, theme.warn).textSelection(.enabled).padding(.top, 10)
    }

    private func unique(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}

/// "Sign in to Claude Code" under a reply that failed because the tool is signed out. It opens the tool's own sign-in in Terminal.
private struct SignInControl: View {
    let model: AppModel
    let agent: AgentService
    @State private var opened = false
    @Environment(\.btTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Sign in to \(agent.displayName)") { signIn() }
                .buttonStyle(.btSecondary)
                .accessibilityLabel("Sign in to \(agent.displayName)")
            if opened {
                Text("Finish signing in in Terminal, then send your message again.").btBody(11, 1.5, theme.muted)
            }
        }
    }

    private func signIn() {
        Task {
            do {
                try await model.openAgentSignIn(agent)
                opened = true
            } catch {
                model.error = plainMessage(error)
            }
        }
    }
}

/// "Update Codex" under a reply that failed because the tool must be updated first. It opens the tool's own update in Terminal.
private struct UpdateControl: View {
    let model: AppModel
    let agent: AgentService
    @State private var opened = false
    @Environment(\.btTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("Update \(agent.displayName)") { update() }
                .buttonStyle(.btSecondary)
                .accessibilityLabel("Update \(agent.displayName)")
            if opened {
                Text("Finish updating in Terminal, then send your message again.").btBody(11, 1.5, theme.muted)
            }
        }
    }

    private func update() {
        Task {
            do {
                try await model.openAgentUpdate(agent)
                opened = true
            } catch {
                model.error = plainMessage(error)
            }
        }
    }
}

/// "Roll back this task" under a subscription agent's finished reply. Asks first; then the reply reads "Rolled back".
private struct RollBackControl: View {
    let model: AppModel
    let message: ChatMessage
    @State private var confirming = false
    @Environment(\.btTheme) private var theme
    var body: some View {
        if message.rolledBack {
            Text("Rolled back").btBody(11, 1.5, theme.muted).accessibilityLabel("Rolled back")
        } else {
            Button("Roll back this task") { confirming = true }
                .buttonStyle(.btSecondary)
                .accessibilityLabel("Roll back this task")
                .confirmationDialog("Roll back this task?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Roll back", role: .destructive) { model.rollBack(message) }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("The files this task changed go back to how they were before it ran. Files it created are removed.")
                }
        }
    }
}

/// Antigravity-style "Worked 4s · N files changed · N tools" line under a finished assistant reply. Clicking it opens
/// the Right Inspector Sidebar straight to Live Code.
private struct WorkSummaryBadge: View {
    let message: ChatMessage
    unowned let model: AppModel
    @Environment(\.btTheme) private var theme

    /// The real measured duration, or an estimate from the reply's own speed meter when it wasn't captured live.
    private var duration: TimeInterval? {
        if let measured = model.turnDurations[message.id] { return measured }
        guard let meter = message.meter, meter.write > 0, let used = meter.used else { return nil }
        return Double(used) / Double(meter.write)
    }

    private var durationLabel: String? {
        guard let duration, duration > 0 else { return nil }
        let total = Int(duration.rounded())
        if total < 60 { return "Worked \(total)s" }
        return "Worked \(total / 60)m \(total % 60)s"
    }

    private var changedCount: Int { Set(message.changes.map(\.path)).count }

    var body: some View {
        if durationLabel != nil || changedCount > 0 || message.toolActions > 0 {
            Button {
                model.inspectorTab = .code
                model.rightSidebarVisible = true
            } label: {
                HStack(spacing: 6) {
                    if let durationLabel {
                        Image(systemName: "clock").font(.system(size: 9))
                        Text(durationLabel)
                    }
                    if changedCount > 0 {
                        if durationLabel != nil { Text("\u{00B7}") }
                        Image(systemName: "doc.text").font(.system(size: 9))
                        Text("\(changedCount) file\(changedCount == 1 ? "" : "s") changed")
                    }
                    if message.toolActions > 0 {
                        if durationLabel != nil || changedCount > 0 { Text("\u{00B7}") }
                        Text("\(message.toolActions) tool\(message.toolActions == 1 ? "" : "s")")
                    }
                }
                .font(BTFont.mono(10.5)).foregroundStyle(theme.faint)
                .padding(.top, 10)
            }
            .buttonStyle(.plain)
            .accessibilityLabel((durationLabel ?? "") + (changedCount > 0 ? " \(changedCount) files changed" : "") + (message.toolActions > 0 ? " \(message.toolActions) tools" : ""))
        }
    }
}

/// "Remember this": underlined, 10.5 points, revealed when the pointer is over the message (`.message .remember`).
private struct RememberLink: View {
    let model: AppModel
    let message: ChatMessage
    @Environment(\.btTheme) private var theme
    @State private var hover = false
    var body: some View {
        Button { model.remember(message) } label: {
            Text("Remember this").font(BTFont.body(10.5)).underline().foregroundStyle(hover ? theme.ink : theme.muted)
        }
        .buttonStyle(.plain).padding(.top, 10)
        .help("Save this reply to the Black Team vault")
        .onHover { hover = $0 }
    }
}

private struct ScheduleConfirmationCard: View {
    let model: AppModel
    let draft: ScheduleDraft
    @State private var scheduled = false
    @State private var dismissed = false
    @Environment(\.btTheme) private var theme
    var body: some View {
        if !dismissed {
            VStack(alignment: .leading, spacing: 8) {
                Text(scheduled ? "Scheduled" : "SCHEDULE PROPOSAL").font(BTFont.mono(10, .semibold)).foregroundStyle(theme.accent)
                Text(draft.name).font(BTFont.body(15, .semibold)).foregroundStyle(theme.ink)
                Text("\(draft.when.describe()) · \(scheduleKindTitle(draft.kind)) · \(draft.permission.title)").btBody(11, 1.5, theme.muted)
                if !draft.message.isEmpty { Text(draft.message).btBody(12, 1.5, theme.ink2).lineLimit(4) }
                if !scheduled {
                    HStack {
                        Button("Create Schedule") { scheduled = model.saveSchedule(name: draft.name, message: draft.message, kind: draft.kind, when: draft.when, permission: draft.permission, model: draft.model, project: draft.project) }.buttonStyle(.btPrimary)
                        Button("Dismiss") { dismissed = true }.buttonStyle(.btSecondary)
                    }.padding(.top, 4)
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(theme.surface2))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(theme.line, lineWidth: 1))
        }
    }
}
