import SwiftUI
import UniformTypeIdentifiers
import BlackTeamKit

/// Chat and Code share one screen (`view==='chat'` in Companion.jsx): controls, the conversation, the composer.
struct ChatPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChatNotices(model: model)
            PrivacyNotices(model: model)
            ConversationLog(model: model)
            ChatFooter(model: model, drafts: model.drafts)
        }
        .id(model.chatKey)
    }
}

/// Setup and model state, shown in place above the conversation (`.notice`).
struct ChatNotices: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    var body: some View {
        // With no model connected, the prompt box itself becomes the invitation (ConnectModelCard), so nothing is shown up here.
        if model.status?.runtime.ready != true, model.status?.runtime.state == "starting", !model.cloudSelected {
            let server = model.status?.config.model.source == "server"
            HStack(spacing: 10) {
                WarmPulsingDot(size: 6)
                WarmWaveText(text: server ? "Connecting to your local server\u{2026}" : "Starting your local model\u{2026}", font: BTFont.mono(11.5, .medium))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 17).padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.accent.opacity(0.35), lineWidth: 1))
            .padding(.bottom, 16)
        }
    }
}

/// The messages, kept at the newest text unless the person has scrolled up (`.conversation`: 300 points at least, 55 percent of the window at most).
struct ConversationLog: View {
    @ObservedObject var model: AppModel
    @State private var pinned = true
    @Environment(\.btFlatLayout) private var flat
    @Environment(\.btTheme) private var theme
    @Environment(\.btMetrics) private var metrics

    var body: some View {
        let messages = model.messages
        let tick = messages.count * 1_000_000 + (messages.last?.content.count ?? 0) + (messages.last?.events.count ?? 0) * 7 + (model.status?.job?.progress.count ?? 0)
        let maxHeight = max(300, metrics.windowHeight * 0.55)
        if flat {
            ClampedHeight(minimum: 300, maximum: maxHeight) { list(messages) }.clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    list(messages)
                        .background(ScrollPinTracker(pinned: $pinned))
                }
                .onChange(of: tick) { _ in if pinned { proxy.scrollTo("end", anchor: .bottom) } }
                .onChange(of: messages.count) { _ in pinned = true; proxy.scrollTo("end", anchor: .bottom) }
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .fixedSize(horizontal: false, vertical: false)
        }
    }

    private func list(_ messages: [ChatMessage]) -> some View {
        let activity = model.activity
        let busy = model.sending || model.activeJob
        return VStack(alignment: .leading, spacing: 0) {
            if messages.isEmpty && activity == nil {
                ChatEmpty(model: model)
            } else {
                ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                    let live = activity.map { $0.messageId == nil ? index == messages.count - 1 : $0.messageId == message.id } ?? false
                    MessageView(message: message, fallbackModel: model.modelName, glowing: live && activity?.glowing == true,
                                liveActivity: live && activity?.messageId == message.id ? activity : nil, busy: busy,
                                canRemember: model.status?.memory == true && !(model.thread?["privacy"]?.string == "cloud"), canRetry: index == messages.count - 1 && !busy,
                                cloud: model.thread?["privacy"]?.string == "cloud", model: model, threadId: model.threadId)
                        .equatable()
                        .padding(.vertical, 6)
                }
            }
            if let activity, activity.messageId == nil {
                ShadowThinkingStatus(activity: activity, seed: model.threadId ?? "live")
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Color.clear.frame(height: 1).id("end")
        }
        .padding(.horizontal, 2).padding(.top, 11).padding(.bottom, 22)
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// `.chat-empty`: the emblem, a heading and two lines.
struct ChatEmpty: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    var body: some View {
        let code = model.currentKind == .agent
        VStack(spacing: 0) {
            BlackTeamMascot(size: 68, animated: false).padding(.bottom, 14)
            Text(code ? "Ready to work." : "How can I help?").font(BTFont.body(22, .medium)).tracking(-0.4).foregroundStyle(theme.accent)
                .btLines(22, 1.4)
            if model.currentKind == .personal && model.threadId == nil {
                HStack(spacing: 8) {
                    ForEach(["Check my unread emails", "What’s on my calendar this week?", "Show my open reminders"], id: \.self) { prompt in
                        Button(prompt) { model.drafts.set(model.draftKey, message: prompt) }
                            .buttonStyle(.plain).font(BTFont.body(11)).foregroundStyle(theme.muted)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(theme.surface2))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.line, lineWidth: 1))
                    }
                }.padding(.top, 16)
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 64)
        .frame(maxWidth: .infinity)
        // Until a model is connected the mascot lives in the prompt box (ConnectModelCard), so it is not shown twice.
        .opacity(!model.setupComplete && model.activeAgent == nil ? 0 : 1)
        .accessibilityHidden(!model.setupComplete && model.activeAgent == nil)
    }
}

/// The approval card moved to the top of the page; what remains is the retry note and the composer.
struct ChatFooter: View {
    @ObservedObject var model: AppModel
    @ObservedObject var drafts: DraftStore
    @Environment(\.btTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.pending != nil, !model.sending {
                BTInlineNote {
                    Text("Your last message may already be saved. Retry to reconnect to that same response without sending it twice.").btBody(11, 1.8, theme.muted)
                }
                .padding(.vertical, 8)
            }
            ImageArea(model: model, drafts: drafts)
            if !model.setupComplete, model.activeAgent == nil {
                ConnectModelCard(model: model).padding(.top, 10)
            } else {
                ComposerBar(model: model, drafts: drafts).padding(.top, model.imageAreaShown ? 0 : 10)
            }
            if let activeNote = runningNote {
                Text(activeNote).font(BTFont.mono(9)).tracking(0.4).foregroundStyle(theme.faint)
                    .frame(maxWidth: .infinity, alignment: .center).padding(.top, 10)
            }
        }
    }

    private var runningNote: String? {
        let job = model.status?.job
        if model.activeJob, job?.threadId != model.threadId {
            return job?.kind == "memory" ? "Tidying memory with your model." : "A response is running in another conversation."
        }
        return nil
    }
}

/// Stands in for the composer until a model is connected: the mascot, one line, and the button, in the prompt box's own frame.
struct ConnectModelCard: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            BlackTeamMascot(size: 44, animated: false)
            VStack(alignment: .leading, spacing: 3) {
                Text("Connect a model to start.").font(BTFont.body(14, .semibold)).foregroundStyle(theme.ink)
                Text("Choose the model Black Team runs on, then ask away.").font(BTFont.body(11.5)).foregroundStyle(theme.muted)
            }
            Spacer(minLength: 12)
            Button("Connect a model") { model.openCommand() }.buttonStyle(.btPrimary)
        }
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).inset(by: 0.5).stroke(theme.accent.opacity(0.35), lineWidth: 1))
        .btShadow(theme.shadow)
        .accessibilityElement(children: .contain)
    }
}

/// The pictures waiting to be sent, and, when the model cannot read them yet, the notice with its one button (Chat only).
struct ImageArea: View {
    @ObservedObject var model: AppModel
    @ObservedObject var drafts: DraftStore

    var body: some View {
        if model.imageAreaShown {
            VStack(alignment: .leading, spacing: 0) {
                ImagePreviews(items: model.previewItems, onRemove: { model.removeImage($0) }, disabled: model.sending || model.pending != nil || model.preparing)
                if model.visionNoticeShown, let vision = model.status?.vision { VisionNotice(model: model, bytes: vision.bytes) }
            }
        }
    }
}

/// The text box with Send / Run / Retry / Stop beside it (`.composer`: 12 points of padding, a 10 point radius).
struct ComposerBar: View {
    @ObservedObject var model: AppModel
    @ObservedObject var drafts: DraftStore
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flatLayout
    @State private var dropping = false
    @StateObject private var dictation = MacVoiceDictation()

    var body: some View {
        let key = model.draftKey
        let kind = model.currentKind
        let text = drafts.draft(key).message
        let activeJob = model.activeJob
        // A subscription agent needs no local model, so the composer works without one.
        let available = (model.setupComplete || model.activeAgent != nil) && !model.sending && (model.pending != nil || !activeJob)
        let hasImages = kind != .agent && !model.draftImages.isEmpty
        let canSend = available && !model.preparing && !model.connectingNativeHermes && !(hasImages && model.visionNoticeShown)
            && (model.pending != nil || hasImages || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        let dynamicHeight = Self.composerHeight(for: model.pending?.message ?? text)
        VStack(alignment: .leading, spacing: 8) {
            if !model.pinnedFiles.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(model.pinnedFiles, id: \.self) { path in
                            HStack(spacing: 5) {
                                Image(systemName: (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? "folder" : "doc")
                                Text(URL(fileURLWithPath: path).lastPathComponent).lineLimit(1)
                                Button { model.removePinnedFile(path) } label: { Image(systemName: "xmark").font(.system(size: 9)) }.buttonStyle(.plain).disabled(model.pending != nil || model.sending).help("Remove \(path)")
                            }.font(BTFont.body(11)).foregroundStyle(theme.muted).padding(.horizontal, 9).padding(.vertical, 5)
                                .background(RoundedRectangle(cornerRadius: 6).fill(theme.surface2))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.line, lineWidth: 1)).help(path)
                        }
                    }
                }
            }
            composerField(key: key, kind: kind)
                .frame(height: dynamicHeight)
                .animation(.easeOut(duration: 0.12), value: dynamicHeight)
                .accessibilityLabel(kind == .personal ? "Ask your local personal agent (mail, calendar, reminders, web)..." : kind == .agent ? "Describe a task for Code" : model.cloudSelected ? "Message your cloud model" : "Message your local model")
            HStack(alignment: .center, spacing: 10) {
                // Images are available in Chat and Personal.
                if kind != .agent { filesButton }
                Button { model.pickPinnedFiles() } label: {
                    Image(systemName: "paperclip").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.muted)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.sending || model.pending != nil).help("Pin files or folders").accessibilityLabel("Pin files or folders")
                if let project = model.activeProject { projectChip(project) }
                if let usage = model.usage { UsageLine(usage: usage) } else if let meter = model.meter { SpeedMeterView(meter: meter) }
                Spacer(minLength: 8)
                modelMenu
                thinkingMenu
                if kind == .agent {
                    if model.threadId == nil && model.activeAgent == nil && model.nativeHermesAvailable { codeEngineMenu }
                    permissionMenu
                }
                approvalsMenu
                VoiceDictationButton(dictation: dictation, currentText: text, enabled: available && model.pending == nil) { updated in
                    drafts.set(key, message: updated)
                }
                sendButton(kind: kind, activeJob: activeJob, canSend: canSend)
            }
            if let micError = dictation.errorMessage {
                Text(micError).font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
                    .padding(.leading, 6)
            }
        }
        .onDisappear { dictation.stop() }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).inset(by: 0.5).stroke(theme.line, lineWidth: 1))
        .btShadow(theme.shadow)
        .modifier(DropTarget(enabled: !flatLayout, dropping: $dropping, perform: drop))
        .overlay { if dropping { RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(theme.accent, lineWidth: 2) } }
    }

    private var filesButton: some View {
        Button { model.chooseImages() } label: {
            Image(systemName: "photo").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.muted)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.setupComplete || model.preparing || model.sending || model.pending != nil || model.activeJob || model.draftImages.count >= ImageRules.maxImages)
        .help(model.preparing ? "Preparing\u{2026}" : "Attach images (up to 4)")
        .accessibilityLabel("Attach images (up to 4)")
    }

    private func projectChip(_ project: ProjectSummary) -> some View {
        HStack(spacing: 7) {
            IconView(.folder, size: 13).foregroundStyle(theme.accent)
            Text(project.name).font(BTFont.body(12)).foregroundStyle(theme.ink)
            if model.threadId == nil {
                Button { model.leaveProject() } label: {
                    Text("\u{00D7}").font(BTFont.body(14)).foregroundStyle(theme.muted).frame(width: 18, height: 18)
                }
                .buttonStyle(.plain).help("Leave project").accessibilityLabel("Leave project")
            }
        }
        .padding(.leading, 10).padding(.trailing, 8).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.surface2))
    }

    /// "Ornith 1.5 9B ▾": switches between any non-cloud model in `model.status?.models`.
    @ViewBuilder private var modelMenu: some View {
        let models = (model.status?.models ?? []).filter { !$0.isCloud }
        let active = models.first(where: \.active)
        if model.currentKind == .agent, let pinned = model.pinnedCodeServer,
           let selected = models.first(where: { $0.key == pinned }) {
            pill(label(selected)).accessibilityLabel("Hermes model: \(label(selected))")
        } else {
            Menu {
                ForEach(models, id: \.key) { item in
                    Button(label(item)) { model.chooseAgent(nil); Task { await model.switchModel(item.key) } }
                }
            } label: {
                pill(active.map(label) ?? model.modelName)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .disabled(model.locked || model.busy || models.count <= 1)
            .accessibilityLabel("Model")
        }
    }

    private var codeEngineMenu: some View {
        let localModels = (model.status?.models ?? []).filter { !$0.isCloud && $0.context >= Backend.minimumHermesContext }
        return Menu {
            Button("Black Team") { model.chooseCodeEngine("black-team") }
            if let active = localModels.first(where: { $0.active && $0.source != "server" }) {
                Button("Hermes · \(label(active))") { model.chooseCodeEngine("hermes") }
            }
            ForEach(localModels.filter { $0.source == "server" }, id: \.key) { item in
                Button("Hermes · \(label(item))") { model.chooseCodeEngine("hermes", serverModelKey: item.key) }
            }
            if !localModels.contains(where: { $0.active || $0.source == "server" }) {
                Text("Hermes requires a local model with at least 64,000 tokens.")
            }
        } label: {
            pill(model.connectingNativeHermes ? "Opening Hermes…" : model.codeEngine == "hermes" ? "Hermes" : "Black Team")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(model.locked || model.busy || model.pending != nil || model.connectingNativeHermes)
        .accessibilityLabel("Code engine")
    }

    /// "Fast ▾" / "Balanced ▾" / "Deep ▾": the current depth from `AppModel.paceWords`.
    private var thinkingMenu: some View {
        let current = drafts.draft(model.draftKey).mode
        return Menu {
            ForEach(AppModel.paceWords, id: \.id) { item in
                Button(item.title) { drafts.set(model.draftKey, mode: item.id) }
            }
        } label: {
            pill(AppModel.paceWords.first(where: { $0.id == current })?.title ?? current.capitalized)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .disabled(model.locked)
        .accessibilityLabel("Response depth")
    }

    /// "Ask ▾" / "Edit ▾" / "Auto ▾", bound to `model.agentPermission` via `model.setAgentPermission(...)`.
    private var permissionMenu: some View {
        Menu {
            Button("Ask") { model.setAgentPermission(.ask) }
            Button("Edit") { model.setAgentPermission(.edit) }
            Button("Auto") { model.setAgentPermission(.auto) }
        } label: {
            pill(permissionLabel(model.agentPermission))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Permissions")
    }

    /// The owner's switch for approval cards on routine terminal commands. Shown in the bar so its state is never a surprise.
    private var approvalsMenu: some View {
        Menu {
            Button("Ask before risky commands") { model.setSkipRoutineApprovals(false) }
            Button("Skip routine approvals") { model.setSkipRoutineApprovals(true) }
            Divider()
            Text("Deleting, admin, other computers, git push, sending mail or texts and desktop control always ask.")
        } label: {
            pill(model.skipRoutineApprovals ? "Approvals: routine skipped" : "Approvals: ask")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .onAppear { model.loadSkipRoutineApprovals() }
        .accessibilityLabel("Approval cards")
        .help(model.skipRoutineApprovals ? "Routine terminal commands run without a card. Risky ones still ask." : "Risky terminal commands wait for your approval.")
    }

    private static func composerHeight(for text: String) -> CGFloat {
        if text.isEmpty { return 32 }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).reduce(0) { total, line in
            total + max(1, Int(ceil(Double(max(1, line.count)) / 78.0)))
        }
        return min(168, max(32, CGFloat(lines) * 22 + 10))
    }

    private func permissionLabel(_ permission: AgentPermission) -> String {
        switch permission {
        case .ask: return "Ask"
        case .edit: return "Edit"
        case .auto: return "Auto"
        }
    }

    private func pill(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(title).font(BTFont.body(12, .medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
        }
        .foregroundStyle(theme.ink2)
        .padding(.horizontal, 11).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
    }

    private func label(_ item: SavedModelSummary) -> String {
        if item.isCloud { return "\(item.name) \u{00B7} Cloud" }
        return Fmt.modelSize(item).map { "\(item.name) \u{00B7} \($0)" } ?? item.name
    }

    @ViewBuilder private func sendButton(kind: ChatKind, activeJob: Bool, canSend: Bool) -> some View {
        if activeJob && model.pending == nil {
            Button { model.cancel() } label: {
                Image(systemName: "stop.fill").font(.system(size: 12)).foregroundStyle(theme.onAccent)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(theme.accent))
            }
            .buttonStyle(.plain).disabled(model.sending)
            .accessibilityLabel(model.status?.job?.kind == "memory" ? "Stop upkeep" : "Stop")
        } else {
            Button(action: submit) {
                Image(systemName: model.sending ? "ellipsis" : "arrow.up").font(.system(size: 13, weight: .semibold)).foregroundStyle(theme.btnPrimaryInk)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(canSend ? theme.btnPrimaryBg : theme.btnPrimaryBg.opacity(0.45)))
            }
            .buttonStyle(.plain).disabled(!canSend)
            .accessibilityLabel(model.sending ? "Sending" : model.pending != nil ? "Retry message" : kind == .agent ? "Run" : "Send")
        }
    }

    /// Image files dropped on the composer are prepared like chosen ones.
    private func drop(_ providers: [NSItemProvider]) -> Bool {
        guard model.setupComplete, !model.sending, model.pending == nil, !model.activeJob else { return false }
        let found = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !found.isEmpty else { return false }
        let collected = DroppedURLs()
        let group = DispatchGroup()
        for provider in found {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) { collected.add(url) }
                else if let url = item as? URL { collected.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) { [model] in model.addImages(collected.urls.map { .url($0) }) }
        return true
    }

    /// An image render cannot draw the AppKit text view, so it gets the same text drawn by SwiftUI.
    @ViewBuilder private func composerField(key: String, kind: ChatKind) -> some View {
        let placeholder = kind == .personal ? "Ask your local personal agent (mail, calendar, reminders, web)..." : kind == .agent ? "Describe what you want built, checked or delivered..." : model.cloudSelected ? "Message your cloud model..." : "Message your local model..."
        let binding = Binding(get: { model.pending?.message ?? drafts.draft(key).message }, set: { drafts.set(key, message: $0) })
        if flatLayout {
            let text = binding.wrappedValue
            Text(text.isEmpty ? placeholder : text).font(BTFont.body(13)).foregroundStyle(text.isEmpty ? theme.faint : theme.ink)
                .padding(.horizontal, 6).padding(.top, 4 + (13 * 1.7 - BTFont.natural(13)) / 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            ComposerField(text: binding, placeholder: placeholder, enabled: (model.setupComplete || model.activeAgent != nil) && !model.sending && model.pending == nil,
                          theme: theme, onSubmit: submit, onPasteImages: { model.addImages($0) })
        }
    }

    private func submit() {
        dictation.stop()
        let key = model.draftKey
        let draft = drafts.draft(key)
        let text = model.pending?.message ?? draft.message.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasImages = model.currentKind != .agent && !draft.images.isEmpty
        guard model.setupComplete, !model.sending, !model.preparing, model.pending != nil || !model.activeJob, !text.isEmpty || hasImages,
              !(hasImages && model.visionNoticeShown) else { return }
        model.send(text, mode: draft.mode)
    }
}


/// A view as tall as its content, but at least `minimum` and at most `maximum`; content that is taller shows its bottom.
/// Image renders use this where the window uses a scroll view.
struct ClampedHeight<Content: View>: View {
    var minimum: CGFloat
    var maximum: CGFloat
    @ViewBuilder var content: Content

    var body: some View { ClampLayout(minimum: minimum, maximum: maximum) { content } }
}

private struct ClampLayout: Layout {
    var minimum: CGFloat
    var maximum: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)).height
        return CGSize(width: proposal.width ?? 0, height: min(max(height, minimum), maximum))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let height = subviews[0].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
        let y = height > bounds.height ? bounds.maxY - height : bounds.minY
        subviews[0].place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: height))
    }
}


/// File addresses collected from a drop, which arrives on several threads.
final class DroppedURLs: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    func add(_ url: URL) { lock.lock(); list.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return list.sorted { $0.path < $1.path } }
}


/// The drop target is an AppKit view, which an image render draws as a yellow placeholder; renders go without it.
struct DropTarget: ViewModifier {
    let enabled: Bool
    @Binding var dropping: Bool
    let perform: ([NSItemProvider]) -> Bool

    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.onDrop(of: [.fileURL], isTargeted: $dropping, perform: perform) } else { content }
    }
}


/// The refusal with its choices, or, before the first send of a new cloud conversation, what will leave this Mac.
struct PrivacyNotices: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if let refusal = model.refusal {
            PrivacyRefusalView(model: model, check: refusal)
        } else if model.threadId == nil, model.privacyNow.outcome == .startsCloud, model.pending == nil {
            CloudSendNotice(check: model.privacyNow)
        }
    }
}
