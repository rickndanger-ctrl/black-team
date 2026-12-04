import SwiftUI
import BlackTeamKit

/// The Camp window's main column: the page title (or the Chat / Code mark), the "On this computer" pill, notices,
/// then the page (`.companion-main`).
struct CampMain: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @ObservedObject private var phone: PhoneModel

    init(model: AppModel) { self.model = model; phone = model.phone }

    /// The daily app's pill on Servers & access once a phone can reach this computer.
    private var connectedPrivately: Bool { model.campPage == .servers && phone.state?.connected == true }

    var body: some View {
        if model.status == nil {
            BootView(model: model)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                CampTopBar(model: model)
                if model.campPage == .chat {
                    HStack(alignment: .top, spacing: 0) {
                        VStack(alignment: .leading, spacing: 0) {
                            Banners(model: model, camp: true)
                            JobNotice(model: model)
                            if let approval = model.status?.job?.approval { DecisionCard(model: model, approval: approval) }
                            ChatPage(model: model)
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, 12)
                        .padding(.bottom, 18)
                        .frame(maxWidth: 880, maxHeight: .infinity, alignment: .top)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if model.rightSidebarVisible {
                            RightInspectorSidebar(model: model)
                                .frame(width: model.rightSidebarWidth)
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .animation(.easeOut(duration: 0.18), value: model.rightSidebarVisible)
                } else {
                    PageScroll {
                        VStack(alignment: .leading, spacing: 0) {
                            HStack(alignment: .top, spacing: 12) {
                                header
                                Spacer(minLength: 12)
                                BlackTeamHelpButton(model: model).padding(.top, 4)
                            }
                            ClusterLockBanner(model: model)
                            Banners(model: model, camp: true)
                            JobNotice(model: model)
                            if let approval = model.status?.job?.approval { DecisionCard(model: model, approval: approval) }
                            page
                        }
                    }
                }
            }
            .sheet(isPresented: $model.showConfig) { ConfigSheet(model: model) }
            .sheet(isPresented: $model.showHelp) { BlackTeamHelpSheet() }
        }
    }

    @ViewBuilder private var header: some View {
        switch model.campPage {
        case .chat: EmptyView()
        case .models: title("Models", "Connect, find, and download local models.")
        case .harnesses: title("Harnesses", "Work with your local model.")
        case .schedules: title("Schedules", "Plan recurring work and review your inbox.")
        case .settings: title("Settings", "Configure your local workspace.")
        case .room: title("Room", "Give your team a goal. Agents plan it, do it, check it and report back.")
        case .memory: title("Memory", "The Black Team vault: what your local models remember. It never leaves this computer.")
        case .plugins: title("Tools & workspace", "Choose what Camp can use on your next agent turn.")
        case .dsh: title("Harness sessions", "Review recent work and reopen the full DeepSeek workspace.")
        case .servers: title("Servers & access", "Control your model servers and connect privately.")
        }
    }

    private func title(_ name: String, _ line: String) -> some View {
        DailyTitle(eyebrow: "BLACK TEAM / CAMP", title: name, line: line).padding(.bottom, 20)
    }

    @ViewBuilder private var page: some View {
        switch model.campPage {
        case .chat: ChatPage(model: model)
        case .models:
            ModelSection(model: model)
            InstantClusterPanel(model: model)
            EvolutionPanel(model: model)
            ModelListPanel(model: model)
            FoundModelsPanel(model: model, finder: model.finder)
            StarterPanel(model: model, starter: model.starter).onAppear { model.starter.load(model.backend) }
            ModelSetupForm(model: model, settings: true)
        case .harnesses:
            HarnessSection(model: model)
            ForEach([("claude", "Claude Code (Local)"), ("codex", "Codex (Local)"), ("dsh", "DeepSeek (Local)")], id: \.0) { id, name in
                if !(model.installed?.apps ?? []).contains(where: { $0.id == id && $0.preset }) {
                    CardText("\(name) — not found on this Mac.")
                }
            }
            LaunchBar(model: model)
        case .schedules: SchedulesPage(model: model)
        case .settings: PluginsPage(model: model)
        case .room: RoomPage(model: model, room: model.room)
        case .memory: MemoryPage(model: model)
        case .plugins: PluginsPage(model: model)
        case .dsh: SessionsPage(model: model)
        case .servers: ServersPage(model: model)
        }
    }
}

/// The clean top bar over `CampMain`: a sidebar toggle (with the app's name when the sidebar is hidden), the
/// Chat / Code switcher centered, and a quiet help button plus the "Local" pill on the right.
struct CampTopBar: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 10) {
                Button { model.sidebarVisible.toggle() } label: {
                    Image(systemName: "sidebar.left").font(.system(size: 14, weight: .medium)).foregroundStyle(theme.muted)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Toggle sidebar")
                .accessibilityLabel("Toggle sidebar")
                if !model.sidebarVisible {
                    HStack(spacing: 1) {
                        Text("/").font(BTFont.mono(14, .semibold)).foregroundStyle(theme.accent)
                        Text("blackteam").font(BTFont.mono(13.5, .semibold)).tracking(-0.3).foregroundStyle(theme.ink)
                    }
                }
            }
            Spacer(minLength: 0)
            modeSwitch
            Spacer(minLength: 0)
            HStack(spacing: 10) {
                Button { model.showCamp(.servers) } label: {
                    Image(systemName: "qrcode").font(.system(size: 14, weight: .medium)).foregroundStyle(theme.muted)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Phone QR")
                .accessibilityLabel("Phone QR")
                Button { model.rightSidebarVisible.toggle() } label: {
                    Image(systemName: "sidebar.right").font(.system(size: 14, weight: .medium))
                        .foregroundStyle(model.rightSidebarVisible ? theme.accent : theme.muted)
                        .frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Toggle inspector")
                .accessibilityLabel("Toggle inspector")
                Button { model.showHelp = true } label: {
                    Text("? Help").font(BTFont.body(12, .medium)).foregroundStyle(theme.muted)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Help")
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .background(theme.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(theme.line).frame(height: 1) }
    }

    private var modeSwitch: some View {
        HStack(spacing: 2) {
            modeButton("Chat", selected: model.currentKind == .chat, tinted: false) { model.showMode(.chat) }
            modeButton("Code", selected: model.currentKind == .agent, tinted: true) { model.showMode(.agent) }
            modeButton("Personal", selected: model.currentKind == .personal, tinted: true) { model.showMode(.personal) }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.field))
    }

    private func modeButton(_ title: String, selected: Bool, tinted: Bool, action: @escaping () -> Void) -> some View {
        let isCodeActive = selected && tinted
        let fill: Color = isCodeActive ? theme.accent.opacity(theme.isDark ? 0.28 : 0.20) : (selected ? theme.surface : .clear)
        let stroke: Color = isCodeActive ? theme.accent.opacity(0.55) : .clear
        let textInk: Color = isCodeActive ? theme.accent : (selected ? theme.ink : theme.muted)
        return Button(action: action) {
            Text(title).font(BTFont.body(12.5, isCodeActive ? .semibold : .medium)).foregroundStyle(textInk)
                .padding(.horizontal, 18).frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 7).fill(fill))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(stroke, lineWidth: 1))
                .btShadow(selected && !tinted ? theme.shadow : .none)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// `.notice` with the live task: what it is doing and a way to stop it.
struct JobNotice: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    var body: some View {
        if let job = model.status?.job, job.state == "running" {
            HStack(spacing: 14) {
                (Text(job.progress.isEmpty ? "Preparing\u{2026}" : job.progress).font(BTFont.body(12)).foregroundStyle(theme.ink)
                 + Text(" Requests continue only while Black Team is open.").font(BTFont.body(10)).foregroundStyle(theme.muted))
                Spacer(minLength: 0)
                if ["chat", "agent", "personal"].contains(job.kind) {
                    Button { model.cancel() } label: {
                        Text("Stop task").font(BTFont.body(11, .medium)).foregroundStyle(theme.ink)
                            .padding(.horizontal, 12).frame(height: 30)
                            .overlay(RoundedRectangle(cornerRadius: 5).inset(by: 0.5).stroke(theme.line2, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 17).padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.line2, lineWidth: 1))
            .padding(.bottom, 16)
        }
    }
}

/// `.approval-card`: a command the agent wants to run, waiting for the person's answer.
struct DecisionCard: View {
    @ObservedObject var model: AppModel
    let approval: ApprovalSummary
    @Environment(\.btTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("YOUR DECISION").font(BTFont.mono(10)).tracking(1.6).foregroundStyle(theme.faint).frame(height: 15, alignment: .leading)
            Text(approval.description.isEmpty ? "Approve this action?" : approval.description)
                .font(BTFont.body(16, .semibold)).tracking(-0.24).foregroundStyle(theme.ink).btLines(16, 1.5).padding(.top, 8)
            Text(approval.command).font(BTFont.mono(11)).foregroundStyle(theme.ink2)
                .lineSpacing(max(0, 11 * 1.6 - BTFont.natural(11, mono: true))).textSelection(.enabled)
                .padding(.horizontal, 16).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.field))
                .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.line, lineWidth: 1))
                .padding(.vertical, 14)
            Text("Approve this action once, or decline and let the agent continue. Unanswered requests expire.").btBody(12, 1.5, theme.ink2)
            HStack(spacing: 10) {
                Button("Approve once") { model.approve("once") }.buttonStyle(.btPrimary).disabled(model.sending)
                Button("Decline") { model.approve("deny") }.buttonStyle(.btSecondary).disabled(model.sending)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.radiusLg, style: .continuous).fill(theme.warnBg))
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg, style: .continuous).inset(by: 0.5).stroke(theme.warnLine, lineWidth: 1))
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
    }
}

/// `.work-card`: a graphite card with a small caps label, a title and the body under them.
struct WorkCard<Content: View>: View {
    var label: String?
    var title: String?
    var verticalMargin: CGFloat = 16
    @ViewBuilder var content: Content
    @Environment(\.btTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let label { Text(label).font(BTFont.mono(9)).tracking(1.26).foregroundStyle(theme.accent).frame(height: 13.5, alignment: .leading).padding(.bottom, 10) }
            if let title { Text(title).font(BTFont.body(17, .semibold)).tracking(-0.25).foregroundStyle(theme.ink).btLines(17, 1.4) }
            content
        }
        .padding(.horizontal, 25).padding(.vertical, 23)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.surface))
        .overlay(alignment: .top) {
            LinearGradient(colors: [.clear, theme.edge, .clear], startPoint: .leading, endPoint: .trailing).frame(height: 1).padding(.horizontal, 12)
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.line, lineWidth: 1))
        .btShadow(theme.shadow)
        .padding(.bottom, verticalMargin)
    }
}

/// `.work-card p`: 12.5 points on a 1.7 line, muted, at most 560 wide, 10 above and below.
struct CardText: View {
    let text: String
    var small = false
    @Environment(\.btTheme) private var theme
    init(_ text: String, small: Bool = false) { self.text = text; self.small = small }
    var body: some View {
        Text(text).btBody(small ? 11 : 12.5, 1.7, theme.muted).frame(maxWidth: 560, alignment: .leading).padding(.top, 10)
    }
}

/// The unmistakable "? Help me" button: always one click away, in the sidebar footer, every Camp header, and the Instant Cluster card.
struct BlackTeamHelpButton: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button { model.showHelp = true } label: {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.circle").font(.system(size: 12, weight: .medium))
                Text("Help me").font(BTFont.body(12, .medium))
            }
        }
        .buttonStyle(.btSecondary)
        .accessibilityLabel("Help me: how Black Team works")
    }
}

/// The zero-jargon guide opened by `BlackTeamHelpButton`: running local models, Instant Cluster in 3 steps, the stay-connected
/// rule, and the Local Network quick fix, each in its own recessed well.
struct BlackTeamHelpSheet: View {
    @Environment(\.btTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("HOW BLACK TEAM WORKS").font(BTFont.mono(11)).tracking(1.6).foregroundStyle(theme.accent)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).foregroundStyle(theme.muted)
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
            }
            Text("Everything here stays on your own Mac.").font(BTFont.body(20, .semibold)).tracking(-0.3).foregroundStyle(theme.ink).padding(.top, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    well("1", "Running Local Models") {
                        Text("Pick any model on the Models tab, flip the server toggle ON \u{2014} or just send a message in Chat or Code and it starts automatically. Everything stays 100% on your hardware.")
                            .btBody(12.5, 1.7, theme.muted)
                    }
                    well("2", "Instant Cluster in 3 Easy Steps") {
                        VStack(alignment: .leading, spacing: 12) {
                            stepLine("Step 1 (one-time)", "On your Host Mac, click Introduce Device to get a 6-digit code. On your Guest Mac, switch to Lend RAM (Guest), type the code, and click Introduce to Cluster.")
                            stepLine("Step 2 (Guest)", "Pick a Safe or Optimal amount on the Lend slider and click Lock In & Lend. Zero model files are copied to your Guest Mac.")
                            stepLine("Step 3 (Host)", "Switch to Pool Devices (Host), check your Guest Mac, and click Lock In & Cluster. Wait about 10 seconds for the model to reload across both Macs.")
                        }
                    }
                    well("3", "Important Rules (Stay Connected)") {
                        Text("Once locked in, keep the Guest Mac awake and on Wi-Fi or Ethernet until you click Uncluster & Reload. If a lid closes mid-run, your chat stays saved and Black Team gives you a 1-click reload button.")
                            .btBody(12.5, 1.7, theme.muted)
                    }
                    well("4", "Quick Fixes") {
                        Text("Not seeing the other Mac? Open System Settings \u{2192} Privacy & Security \u{2192} Local Network and turn on Black Team Agent on both Macs.")
                            .btBody(12.5, 1.7, theme.muted)
                    }
                }
                .padding(.top, 20).padding(.bottom, 4)
            }
        }
        .padding(28)
        .frame(width: 520, height: 560)
        .background(theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).stroke(theme.line, lineWidth: 1))
    }

    private func stepLine(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(BTFont.body(12.5, .semibold)).foregroundStyle(theme.ink2)
            Text(body).btBody(12, 1.6, theme.muted)
        }
    }

    private func well<Content: View>(_ number: String, _ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(BTFont.mono(11, .semibold)).foregroundStyle(theme.onAccent)
                .frame(width: 22, height: 22)
                .background(Circle().fill(theme.accent))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(BTFont.body(14, .semibold)).foregroundStyle(theme.ink)
                content()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
    }
}

