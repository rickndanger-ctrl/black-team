import SwiftUI
import AppKit
import BlackTeamKit

/// The two windows: the Command center ("Black Team") and Camp ("Black Team Camp").
public enum CommandPage: String { case overview, diagnostics }
public enum CampPage: String { case chat, models, harnesses, schedules, settings, room, memory, plugins, dsh, servers }

/// The two tabs of the Right Inspector Sidebar.
enum InspectorTab: String { case code, browser }

/// One line of "Recent activity": a launch or a model start or stop in this session.
struct ActivityEvent: Equatable, Identifiable {
    let id = UUID()
    var text: String
    var time: String
}

/// A saved model as the Command center's cards show it.
struct ModelCardInfo: Equatable, Identifiable {
    var id: String
    var name: String
    var detail: String
    var active: Bool
    /// ready, starting, error or off
    var state: String
    /// A cloud model: the card says "Cloud" where a local one says Ready or Off.
    var cloud = false
    var provider = ""
}

/// A card in "Choose your harness".
struct HarnessCardInfo: Equatable, Identifiable {
    var id: String
    var name: String
    var detail: String
    var kind: String
    var builtIn: Bool
}

/// The words in the composer, kept per conversation so they survive moving around the app.
struct Draft: Equatable {
    var message = ""
    var mode = "deep"
    /// Prepared pictures, held in memory until the message is sent (they are lost when the app closes).
    var images: [DraftImage] = []
}

final class DraftStore: ObservableObject {
    @Published private var items: [String: Draft] = [:]
    static let defaultModeKey = "black-team-default-mode"

    static var defaultMode: String {
        // Balanced was taken off the menu (2026-12-04); a default saved as Balanced reads as Deep.
        let stored = UserDefaults.standard.string(forKey: defaultModeKey) ?? "deep"
        return ["fast", "deep", "extended"].contains(stored) ? stored : "deep"
    }

    func draft(_ key: String) -> Draft { items[key] ?? Draft(message: "", mode: Self.defaultMode) }
    func set(_ key: String, message: String) { var d = draft(key); d.message = message; items[key] = d }
    func set(_ key: String, mode: String) { var d = draft(key); d.mode = mode; items[key] = d }
    func set(_ key: String, images: [DraftImage]) { var d = draft(key); d.images = images; items[key] = d }
    func clear(_ key: String) { var d = draft(key); d.message = ""; d.images = []; items[key] = d }
}

/// A message that may already be saved: retried with the same request id so it is never sent twice.
struct PendingRequest: Equatable {
    var id: String
    var message: String
    var mode: String
    var kind: ChatKind
    var threadId: String?
    var project: String?
    var images: [DraftImage] = []
    var agentEngine: String? = nil
    var agentServerModelKey: String? = nil
}

func plainMessage(_ error: Error) -> String {
    if let known = error as? BlackTeamError { return known.message }
    return error.localizedDescription
}

/// The app's one model: it owns the Backend, keeps a status snapshot and the open conversation fresh from the
/// Backend's change stream, and holds navigation, drafts and the errors to show. Every Backend call goes through it.
@MainActor
public final class AppModel: ObservableObject {
    public static let shared = AppModel()
    static let launched = Date()

    let backend: Backend
    @Published private(set) var codeEngine = "black-team"
    @Published private(set) var codeServerModelKey: String?
    @Published private(set) var connectingNativeHermes = false
    public let version: String
    let drafts = DraftStore()
    let starter = StarterDownload()
    let finder = ModelFinder()
    let memory = MemoryModel()
    let room = RoomModel()
    let phone = PhoneModel()
    let cluster = ClusterViewModel()
    /// Set by the windows so the model can bring the other one forward.
    public var openCamp: () -> Void = {}
    public var openCommand: () -> Void = {}

    @Published var schedulesSnapshot: SchedulesSnapshot?
    @Published var pinnedFiles: [String] = []
    private var pendingPins: [String] = []
    var waitingCount: Int { schedulesSnapshot?.inbox.filter(\.isWaiting).count ?? 0 }
    @Published var status: BackendStatus?
    @Published var statusFailure: String?
    @Published var commandPage: CommandPage = .overview
    @Published var campPage: CampPage = .chat
    @Published var showConfig = false
    @Published var showHelp = false
    @Published var sidebarVisible = true
    @Published var rightSidebarVisible = false
    /// The Right Inspector Sidebar's width, dragged from its left-edge sash; clamped in `RightInspectorSidebar`.
    @Published var rightSidebarWidth: CGFloat = 420
    @Published var inspectorTab: InspectorTab = .code
    let inspectorBrowser = InspectorBrowserModel()
    @Published var selectedHarness = "chat"
    @Published var events: [ActivityEvent] = []
    @Published var log: [String] = []
    @Published var launching = false
    @Published var threadId: String?
    @Published var thread: JSONValue?
    @Published var newKind: ChatKind = .chat
    @Published var projectId: String?
    @Published var error: String?
    @Published var notice: String?
    @Published var busy = false
    @Published var sending = false
    @Published var pending: PendingRequest?
    @Published var chatKey = 0
    @Published var installed: DiscoveryResult?
    @Published var startupNotice: String?
    /// Pictures are being prepared, or the vision file is being fetched.
    @Published var preparing = false
    @Published var visionInstall = VisionInstall()
    /// What would happen if the open conversation (or the new one) were sent from here: the notice before a first cloud send.
    @Published var privacyNow = PrivacyCheck()
    /// Set when a send was refused for privacy; the screen shows it with its choices where errors appear.
    @Published var refusal: PrivacyCheck?
    /// The subscription agent chosen for a new conversation in the model menu; nil for a saved model.
    @Published var agentChoice: AgentService?
    /// The subscription agents found on this Mac, read with the status.
    @Published var agentsInstalled: Set<AgentService> = []
    let imageCache = NSCache<NSString, NSImage>()
    /// How long each finished assistant reply took, keyed by message id ("Worked 4s" in the footer badge).
    @Published var turnDurations: [String: TimeInterval] = [:]
    /// The Agent Gym / Overnight Rematch panel's champion, history, captured tasks, and last report.
    @Published var evolution: EvolutionSnapshot?
    @Published var evolutionError: String?
    @Published var evolutionBusy = false

    private var lastRuntimeError = ""
    private var loops: [Task<Void, Never>] = []
    private var refreshing = false
    private var refreshAgain = false
    private var lastStatusAt = Date.distantPast
    private var statusScheduled = false
    private var activeTurnStart: (threadId: String, startedAt: Date)?

    // MARK: Start

    /// The real app: opens the data folder (BLACK_TEAM_DATA, or Application Support) and starts watching it.
    public convenience init() {
        _ = AppModel.launched
        let (backend, notice) = AppModel.openBackend()
        self.init(backend: backend, live: true)
        startupNotice = notice
    }

    /// `live: false` builds a model that does not watch anything, for the snapshot tests.
    init(backend: Backend, live: Bool) {
        self.backend = backend
        self.version = backend.version
        phone.autoRefresh = live
        if live {
            start()
            startCluster(backend)
            wireBrowserBridge()
        }
    }

    /// Lets BlackTeamKit's `browser` tool drive the Right Inspector Sidebar's own WKWebView, through
    /// `InspectorBrowserModel`, without BlackTeamKit ever importing WebKit.
    private func wireBrowserBridge() {
        BrowserBridge.shared.handler = { [weak self] command in
            guard let self else { return "The app is not available." }
            return try await self.runBrowserCommand(command)
        }
    }

    /// Opens the Browser tab, then runs one `BrowserCommand` against its WKWebView.
    func runBrowserCommand(_ command: BrowserCommand) async throws -> String {
        rightSidebarVisible = true
        inspectorTab = .browser
        return try await inspectorBrowser.runBrowserCommand(command)
    }

    /// Wires Instant Cluster's live orchestrator in, once there is a real runtime to control.
    private func startCluster(_ backend: Backend) {
        guard let runtime = backend.clusterRuntimeControl else { return }
        let folder = URL(fileURLWithPath: (try? backend.dataFolderPath()) ?? AppPaths.dataFolder())
        guard let trustStore = try? ClusterTrustStore(dataDirectory: folder) else { return }
        let discovery = ClusterDiscovery()
        let coordinator = ClusterCoordinator(trustStore: trustStore, discovery: discovery, runtime: runtime, liveMode: true)
        cluster.attach(coordinator, discovery: discovery)
        // Optimizing the model in use while hosting tunes the cluster launch, batch sizes included.
        backend.setTuneCluster { await coordinator.tuneCluster() }
        loops.append(Task { [weak self] in await self?.cluster.startBrowsing() })
    }

    private static func openBackend() -> (Backend, String?) {
        let version = (Bundle.main.object(forInfoDictionaryKey: "BlackTeamVersion") as? String) ?? "0.1.0-dev"
        do {
            let backend = try Backend(dataFolder: AppPaths.dataFolder(), version: version)
            backend.configureNativeHermes(resources: Bundle.main.resourceURL)
            return (backend, nil)
        } catch {
            // A full disk or a locked folder must not stop the window from opening.
            let temp = NSTemporaryDirectory() + "black-team-\(UUID().uuidString.prefix(8))"
            let backend = try! Backend(dataFolder: temp, version: version)
            return (backend, "Black Team could not open its data folder (\(plainMessage(error))), so this session is temporary and will not be saved.")
        }
    }

    private func start() {
        let backend = self.backend
        backend.startInAppScheduler()
        // The first time a model loads on this computer it is tuned for it, with a notice and a Skip (Runtime/AutoTune.swift).
        backend.startAutoTune()
        refreshSchedules()
        // Phone access listens from launch if it was left on. A port that is taken is shown on the Servers page.
        loops.append(Task { [weak self] in
            do { try await backend.startPhoneAccess() } catch { self?.phone.error = plainMessage(error) }
        })
        loops.append(Task { [weak self] in
            await self?.refresh()
            for await _ in backend.changes() { await self?.changed() }
        })
        // The hardware readout moves on its own, so it is read now and then even when nothing happens.
        loops.append(Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await self?.refresh()
            }
        })
    }

    /// Keep the desktop scheduler running when its windows are closed.
    public var hasEnabledLocalSchedules: Bool {
        let state = backend.schedulesSnapshot()
        return state.schedulerRunning && state.schedules.contains(where: \.enabled)
    }

    /// Ends the model server and every process Black Team started. Called when the app quits.
    public func shutdown() async {
        loops.forEach { $0.cancel() }
        loops = []
        await backend.shutdown()
    }

    // MARK: Reading the Backend

    private func changed() async {
        updateThread()
        let elapsed = Date().timeIntervalSince(lastStatusAt)
        if elapsed >= 0.4 { await refresh() }
        else if !statusScheduled {
            statusScheduled = true
            try? await Task.sleep(nanoseconds: UInt64((0.4 - elapsed) * 1_000_000_000))
            statusScheduled = false
            await refresh()
        }
    }

    private func updateThread() {
        updatePrivacy()
        guard let id = threadId else { return }
        let next = backend.thread(id)
        if next != thread { thread = next }
        updateTurnTiming(id)
    }

    /// Tracks how long the visible turn has been running, and captures the elapsed time once the reply finishes
    /// (for the "Worked Xs" footer badge). Only the first measurement for a message id is kept.
    private func updateTurnTiming(_ id: String) {
        if activity != nil {
            if activeTurnStart?.threadId != id { activeTurnStart = (id, Date()) }
        }
        guard let last = messages.last(where: { !$0.isUser }), last.state == "done", turnDurations[last.id] == nil,
              let start = activeTurnStart, start.threadId == id else { return }
        turnDurations[last.id] = Date().timeIntervalSince(start.startedAt)
        activeTurnStart = nil
    }

    /// Asks the Backend what a send from here would do. The Backend decides again when a message is really sent.
    func updatePrivacy() {
        guard status != nil else { return }
        let next: PrivacyCheck
        if let agent = activeAgent {
            next = backend.agentPrivacyCheck(service: agent, threadId: threadId, project: threadId == nil ? projectId : nil)
        } else {
            next = backend.privacyCheck(threadId: threadId, project: threadId == nil ? projectId : nil, kind: currentKind.rawValue)
        }
        if next != privacyNow { privacyNow = next }
        if refusal != nil, !next.refused { refusal = nil }
    }

    func refresh() async {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        repeat {
            refreshAgain = false
            do {
                let installed = Set(AgentService.allCases.filter { backend.agentInstalled($0) })
                if installed != agentsInstalled { agentsInstalled = installed }
                let next = try await backend.status()
                lastStatusAt = Date()
                if next != status { status = next }
                statusFailure = nil
                let failure = next.runtime.error ?? ""
                if failure != lastRuntimeError { lastRuntimeError = failure; if !failure.isEmpty { note("\(modelName): \(failure)") } }
            } catch { statusFailure = plainMessage(error) }
            updateThread()
            refreshSchedules()
        } while refreshAgain
        refreshing = false
    }

    func refreshSchedules() { let next = backend.schedulesSnapshot(); if next != schedulesSnapshot { schedulesSnapshot = next } }

    @discardableResult
    func saveSchedule(id: String? = nil, name: String, message: String, kind: String, when: ScheduleWhen,
                      permission: UnattendedPermission, model: String? = nil, project: String? = nil, enabled: Bool = true) -> Bool {
        do {
            try backend.saveSchedule(id: id, name: name, message: message, kind: kind, when: when, permission: permission, model: model, project: project, enabled: enabled)
            refreshSchedules(); return true
        } catch { self.error = plainMessage(error); return false }
    }
    func deleteSchedule(id: String) { do { try backend.deleteSchedule(id: id); refreshSchedules() } catch { self.error = plainMessage(error) } }
    func toggleSchedule(id: String, enabled: Bool) { do { try backend.setScheduleEnabled(id: id, enabled: enabled); refreshSchedules() } catch { self.error = plainMessage(error) } }
    func runScheduleNow(id: String) { do { try backend.runScheduleNow(id: id); refreshSchedules() } catch { self.error = plainMessage(error) } }
    func answerInbox(id: String, approve: Bool) { do { try backend.answerInbox(id: id, approve: approve); refreshSchedules() } catch { self.error = plainMessage(error) } }
    func dismissInboxNote(id: String) { do { try backend.dismissInboxNote(id: id); refreshSchedules() } catch { self.error = plainMessage(error) } }
    func pickPinnedFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true; panel.canChooseDirectories = true; panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { for url in panel.urls where !pinnedFiles.contains(url.path) { pinnedFiles.append(url.path) } }
    }
    func removePinnedFile(_ path: String) { pinnedFiles.removeAll { $0 == path } }

    // MARK: What the screens ask

    var setupComplete: Bool { status?.setupComplete ?? false }
    var modelName: String { status?.config.model.name ?? status?.runtime.name ?? "Black Team" }
    var threads: [ThreadSummary] { status?.threads ?? [] }
    var projects: [ProjectSummary] { status?.projects ?? [] }
    var activeProject: ProjectSummary? { projects.first { $0.id == projectId } }
    var messages: [ChatMessage] { ChatMessage.messages(of: thread) }
    var activeJob: Bool { status?.job?.state == "running" }

    // MARK: Where words go

    var cloud: CloudStatus { status?.cloud ?? CloudStatus() }
    var cloudSelected: Bool { cloud.selected }

    /// Whether the open conversation (or, for a new one, the model that would start it) leaves this Mac, and for where.
    var leavesThisMac: (cloud: Bool, provider: String) {
        if let thread, thread["privacy"]?.string == "cloud" { return (true, thread["provider"]?.string ?? "") }
        if thread == nil, let agent = activeAgent { return (true, agent.provider) }
        if thread != nil { return (false, "") }
        return (cloudSelected, cloud.provider)
    }

    /// Tokens used so far in the open cloud conversation.
    var usage: CloudUsage? {
        guard thread?["privacy"]?.string == "cloud", let saved = thread?["usage"] else { return nil }
        return CloudUsage(json: saved)
    }
    var locked: Bool { sending || pending != nil }

    /// The subscription agent the open conversation continues, or the one chosen for a new conversation.
    var threadAgent: AgentService? { AgentService.forEngine(thread?["engine"]?.string) }
    var activeAgent: AgentService? { thread == nil ? (newKind == .personal ? nil : agentChoice) : threadAgent }

    /// The model menu's subscription-agent entries: only the tools found on this Mac, and only for a new conversation or one with an agent.
    var agentMenu: [(key: String, label: String)] {
        guard thread == nil || threadAgent != nil else { return [] }
        return AgentService.allCases.filter { agentsInstalled.contains($0) }.map { ("agent:\($0.engine)", "\($0.displayName) \u{00B7} your subscription") }
    }

    /// Chooses a subscription agent for the next new conversation, or nil to go back to a model.
    func chooseAgent(_ agent: AgentService?) {
        agentChoice = agent
        updatePrivacy()
        // Checked once when the person selects the tool; the answer is kept for 12 hours by the kit.
        if let agent {
            Task { agentUpdates[agent] = await backend.agentUpdateStatus(service: agent) }
        }
    }

    /// Whether each subscription agent's version check found a newer one, once it has been selected.
    @Published var agentUpdates: [AgentService: AgentUpdateStatus] = [:]

    /// The permission level each subscription agent starts a new conversation with; Edit until changed.
    @Published var agentDefaultPermission: [AgentService: AgentPermission] = [:]
    /// The permission chosen for an open subscription-agent conversation, by conversation ID; it applies to the next message.
    @Published var threadPermissionChoice: [String: AgentPermission] = [:]

    /// The permission the next message to the open (or new) subscription-agent conversation is sent with.
    var agentPermission: AgentPermission {
        if let threadId { return threadPermissionChoice[threadId] ?? AgentPermission.of(thread: thread) }
        return agentChoice.flatMap { agentDefaultPermission[$0] } ?? .edit
    }

    /// "Skip routine approvals": routine terminal commands run without a card. Kept by the backend; this is the window's copy.
    @Published private(set) var skipRoutineApprovals = false
    func loadSkipRoutineApprovals() { skipRoutineApprovals = backend.skipRoutineApprovals }
    func setSkipRoutineApprovals(_ on: Bool) {
        backend.setSkipRoutineApprovals(on); skipRoutineApprovals = backend.skipRoutineApprovals
    }

    /// Changes the permission for the next message: the open conversation's, or the default for the new one's agent.
    func setAgentPermission(_ permission: AgentPermission) {
        if let threadId { threadPermissionChoice[threadId] = permission }
        else if let agentChoice { agentDefaultPermission[agentChoice] = permission }
    }

    /// Opens the subscription agent's own sign-in in Terminal (`Backend.openAgentSignIn`).
    func openAgentSignIn(_ agent: AgentService) async throws {
        try await backend.openAgentSignIn(service: agent)
    }

    /// Opens the subscription agent's own update in Terminal (`Backend.openAgentUpdate`).
    func openAgentUpdate(_ agent: AgentService) async throws {
        try await backend.openAgentUpdate(service: agent)
    }

    var currentKind: ChatKind {
        if let kind = thread?["kind"]?.string, let known = ChatKind(rawValue: kind) { return known }
        if activeAgent != nil { return .agent }
        return pending?.kind ?? newKind
    }

    /// The key of the draft for what is on screen: one per conversation, one per kind of new conversation.
    var draftKey: String { threadId ?? "new-\(currentKind.rawValue)\(projectId.map { "-" + $0 } ?? "")" }

    /// What the assistant is doing right now in the visible conversation, for the avatar and its label.
    var activity: ResponseActivity? {
        let activityThread = thread.flatMap { json -> ActivityThread? in
            guard let id = json["id"]?.string else { return nil }
            return ActivityThread(id: id, messages: ChatMessage.messages(of: json).map { ActivityMessage(id: $0.id, role: $0.role, state: $0.state) })
        }
        let job = status?.job.map { ActivityJob(threadId: $0.threadId, state: $0.state, kind: $0.kind, hasApproval: $0.approval != nil, progress: $0.progress) }
        return ResponseActivity.current(thread: activityThread, threadId: threadId, job: job, connection: "online")
    }

    /// The speed meter: the live job's, or the latest one saved in this conversation.
    var meter: SpeedInfo? {
        if let job = status?.job, job.threadId == threadId, threadId != nil, let live = SpeedInfo(job.meter) { return live }
        return messages.last(where: { $0.meter != nil })?.meter
    }

    // MARK: Navigation

    func showCamp(_ next: CampPage) {
        campPage = next
        error = nil
        notice = nil
    }

    func showCommand(_ next: CommandPage) {
        commandPage = next
        error = nil
        notice = nil
    }

    func openThread(_ id: String?) {
        if locked { campPage = .chat; return }
        threadId = id
        thread = id.flatMap { backend.thread($0) }
        campPage = .chat
        error = nil
        refusal = nil
        updatePrivacy()
        chatKey += 1
    }

    func startChat(_ kind: ChatKind) {
        if locked { campPage = .chat; return }
        newKind = kind
        openThread(nil)
    }

    /// The mode switch: show the open conversation if it is of that kind, else start one.
    func showMode(_ kind: ChatKind) {
        if campPage == .chat, currentKind == kind { return }
        if campPage != .chat, currentKind == kind, (threadId != nil || newKind == kind) {
            campPage = .chat; error = nil; notice = nil
            return
        }
        startChat(kind)
    }

    func openConversation(_ item: ThreadSummary) {
        projectId = item.project
        openThread(item.id)
    }

    /// Opening a project returns to its latest conversation, or starts one in its folder.
    func openProject(_ project: ProjectSummary) {
        if locked { campPage = .chat; return }
        projectId = project.id
        if let latest = threads.first(where: { $0.project == project.id }) { openThread(latest.id) } else { startChat(.agent) }
    }

    func leaveProject() {
        projectId = nil
        startChat(currentKind)
    }

    func createProject(name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let made = try backend.createProject(name: trimmed)
            await refresh()
            projectId = made.id
            startChat(.agent)
            notice = "Created \(made.name) in \(made.workspace)."
        } catch { self.error = plainMessage(error) }
    }

    func setPinned(_ id: String, _ pinned: Bool) async {
        do { try backend.setThreadPinned(id, pinned: pinned); await refresh() } catch { self.error = plainMessage(error) }
    }

    func move(_ id: String, toProject project: String?) async {
        do { try backend.moveThread(id, toProject: project); await refresh() } catch { self.error = plainMessage(error) }
    }

    /// "New project…" from a conversation's menu: makes the project and puts that conversation in it.
    func createProject(name: String, moving id: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let made = try backend.createProject(name: trimmed)
            try backend.moveThread(id, toProject: made.id)
            await refresh()
            notice = "Created \(made.name) and moved the conversation into it."
        } catch { self.error = plainMessage(error); await refresh() }
    }

    func rename(_ id: String, to title: String) async {
        do { try backend.renameThread(id, title: title); await refresh() } catch { self.error = plainMessage(error) }
    }

    // MARK: Actions

    /// Runs one setup action: errors and notices appear in place, never as an alert.
    @discardableResult
    func action<T>(success: String? = nil, _ work: () async throws -> T) async -> T? {
        if busy { return nil }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            let result = try await work()
            if let success { notice = success }
            await refresh()
            return result
        } catch {
            self.error = plainMessage(error)
            note("Error: \(plainMessage(error))")
            await refresh()
            return nil
        }
    }

    func switchModel(_ key: String) async {
        if let result = await action({ try await backend.switchTo(key: key) }) {
            updatePrivacy()
            let cloudNow = status?.cloud.selected == true
            notice = cloudNow ? "Now using \(result.name). Conversations with it leave this Mac." : "Now using \(result.name). Your next message starts it."
            record("Switched to \(result.name)")
        }
    }

    func forgetModel(_ key: String) async {
        await action(success: "Removed from your list. Nothing was deleted from your computer.") { try await backend.forget(key: key) }
    }

    func startModel() async {
        let server = status?.config.model.source == "server"
        let name = modelName
        if await action(success: server ? "Connecting to your local server." : "Starting your local model.", { try await backend.startModel() }) != nil {
            record("Started \(name)")
        }
    }

    func stopModel() async {
        let name = modelName
        if await action(success: "Model stopped.", { try await backend.stopModel() }) != nil { record("Stopped \(name)") }
    }

    /// The Camp "Servers & access" cards act on any saved model: it becomes the model in use first.
    func setServer(_ key: String, on: Bool) async {
        if status?.models.first(where: { $0.active })?.key != key {
            guard await action({ try await backend.switchTo(key: key) }) != nil else { return }
        }
        if on { await startModel() } else { await stopModel() }
    }

    /// "Open agent workspace": the model becomes the one in use, then Code opens in Camp.
    func openAgentWorkspace(_ key: String) async {
        if status?.models.first(where: { $0.active })?.key != key {
            guard await action({ try await backend.switchTo(key: key) }) != nil else { return }
        }
        startChat(.agent)
        openCamp()
        record("Opened Black Team Code with \(modelName)")
    }

    func saveModel(_ form: JSONValue) async {
        if let flag = await action(success: "Model saved. Send a message to begin.", { try await backend.saveSetup(form) }) {
            if let warning = flag.warning { notice = warning }
            showConfig = false
            record("Saved \(modelName)")
        }
    }

    func addModels(_ items: [JSONValue]) async -> Bool {
        let result = await action { try await backend.add(models: items) }
        guard result != nil else { return false }
        await refresh()
        return true
    }

    func scanApps() async {
        let backend = self.backend
        installed = await Task.detached { backend.discoverApps() }.value
    }

    func connect(app: FoundApp) async {
        await action(success: "\(app.name) connected. Open it from here any time.") { try await backend.connect(harness: app.id) }
    }

    func open(harness: HarnessEntry) async {
        // Each warm-up step (loading, reading the prompt, ready) shows in the notice while the launch runs. A step that arrives
        // after the launch finished is dropped, so it never replaces the final "opened" or error line.
        let progress: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in
                guard let self, self.busy else { return }
                self.notice = text
            }
        }
        if await action(success: "\(harness.name) opened with \(modelName).", { try await backend.launch(harness: harness.id, progress: progress) }) != nil {
            record("\(harness.name) opened with \(modelName)")
        }
    }

    func openDataFolder() {
        do { NSWorkspace.shared.open(URL(fileURLWithPath: try backend.dataFolderPath())) } catch { self.error = plainMessage(error) }
    }

    /// Adds a line to "Recent activity" and to the diagnostics log.
    func record(_ text: String) {
        events.insert(ActivityEvent(text: text, time: Date().formatted(date: .omitted, time: .shortened)), at: 0)
        if events.count > 6 { events.removeLast(events.count - 6) }
        note(text)
    }

    func note(_ text: String) {
        let stamp = Date().formatted(.dateTime.month(.abbreviated).day().hour(.twoDigits(amPM: .omitted)).minute().second())
        log.append("\(stamp) \(text)")
        if log.count > 200 { log.removeFirst(log.count - 200) }
    }

    func openHelp(_ topic: String) {
        do { if let url = URL(string: try backend.helpLink(topic: topic)) { NSWorkspace.shared.open(url) } } catch { self.error = plainMessage(error) }
    }

    /// Asks the person for a file or folder with the system chooser.
    func choose(_ kind: String) -> String? {
        do { return FileChooser.choose(try backend.pickerRequest(kind)) } catch { self.error = plainMessage(error); return nil }
    }

    // MARK: Conversations

    var nativeHermesAvailable: Bool { backend.nativeHermesAvailable }

    var pinnedCodeServer: String? {
        if let threadId, !threadId.isEmpty { return thread?["agentServerModelKey"]?.string }
        return codeEngine == "hermes" ? codeServerModelKey : nil
    }

    func chooseCodeEngine(_ engine: String, serverModelKey: String? = nil) {
        guard threadId == nil, pending == nil, !connectingNativeHermes else { return }
        error = nil
        if engine == "black-team" {
            codeEngine = engine
            codeServerModelKey = nil
            return
        }
        connectingNativeHermes = true
        Task {
            defer { connectingNativeHermes = false }
            do {
                try await backend.enableInstalledHermesForNative()
                codeEngine = "hermes"
                codeServerModelKey = serverModelKey
            } catch {
                self.error = plainMessage(error)
            }
        }
    }

    /// Sends a message. `false` leaves the words in the composer so nothing is lost.
    @discardableResult
    func send(_ text: String, mode: String, images given: [DraftImage]? = nil) -> Bool {
        guard !sending, !connectingNativeHermes else { return false }
        sending = true
        error = nil
        defer { sending = false }
        let images = given ?? pending?.images ?? drafts.draft(draftKey).images
        if currentKind == .agent, !images.isEmpty { error = ImageRules.codeRefusal; return false }
        // A private conversation is not sent to a cloud model, and a local-only project does not use one. The Backend refuses it too;
        // asking first lets the screen offer the choices instead of an error.
        // A subscription agent is asked the same question, about the same conversation, before anything starts.
        let agent = activeAgent
        if pending == nil {
            let check = agent.map { backend.agentPrivacyCheck(service: $0, threadId: threadId, project: threadId == nil ? projectId : nil) }
                ?? backend.privacyCheck(threadId: threadId, project: threadId == nil ? projectId : nil, kind: currentKind.rawValue)
            if check.refused { refusal = check; return false }
        }
        refusal = nil
        if pending == nil { pendingPins = pinnedFiles }
        let sentPins = pendingPins
        let prompt = sentPins.isEmpty ? text : "[Pinned files:\n" + sentPins.map { "- \($0)\n" }.joined() + "]\n\n" + text
        let newCode = currentKind == .agent && threadId == nil && agent == nil
        let payload = pending ?? PendingRequest(id: UUID().uuidString.lowercased(), message: prompt, mode: mode, kind: currentKind,
                                                threadId: threadId, project: threadId == nil ? projectId : nil, images: images,
                                                agentEngine: newCode ? codeEngine : nil,
                                                agentServerModelKey: newCode && codeEngine == "hermes" ? codeServerModelKey : nil)
        pending = payload
        do {
            let result: SubmitResult
            if let agent {
                result = try backend.submitAgentTask(service: agent, message: payload.message, requestId: payload.id, threadId: payload.threadId,
                                                     project: payload.project, permission: agentPermission)
            } else {
                result = try backend.submit(message: payload.message, kind: payload.kind.rawValue, mode: payload.mode, requestId: payload.id,
                                            threadId: payload.threadId, project: payload.project, images: payload.images.map(\.upload),
                                            agentEngine: payload.agentEngine, agentServerModelKey: payload.agentServerModelKey)
            }
            pending = nil
            pinnedFiles.removeAll { sentPins.contains($0) }; pendingPins = []
            let key = draftKey
            threadId = result.threadId
            thread = backend.thread(result.threadId)
            drafts.clear(key)
            Task { await refresh() }
            return true
        } catch {
            // A message the Backend already saved is recovered, not sent twice.
            if let saved = backend.request(payload.id) {
                pending = nil
                pinnedFiles.removeAll { sentPins.contains($0) }; pendingPins = []
                threadId = saved.threadId
                thread = backend.thread(saved.threadId)
                drafts.clear(draftKey)
                Task { await refresh() }
                return true
            }
            if error is BlackTeamError { pending = nil; pendingPins = [] }
            let check = agent.map { backend.agentPrivacyCheck(service: $0, threadId: payload.threadId, project: payload.project) }
                ?? backend.privacyCheck(threadId: payload.threadId, project: payload.project, kind: payload.kind.rawValue)
            if check.refused { refusal = check; return false }
            self.error = error is BlackTeamError ? plainMessage(error) : "The message could not be sent. Retry it to recover the same response."
            return false
        }
    }

    /// Sends the last question again after a failed or stopped reply.
    func retryLast() {
        guard let last = messages.last(where: { $0.isUser }) else { return }
        // The pictures of that message are read back from their files, so a retry sends them again.
        let images = last.images.compactMap { ref in
            (try? backend.image(threadId: threadId ?? "", imageId: ref.id)).map { DraftImage(ImageUpload(name: ref.name, data: $0.data)) }
        }
        send(last.content, mode: drafts.draft(draftKey).mode, images: images)
    }

    func cancel() {
        _ = backend.cancel()
        Task { await refresh() }
    }

    // MARK: Agent Gym / Overnight Rematch (Evolution/, App/BackendEvolution.swift)

    func loadEvolution() {
        evolution = backend.evolutionSnapshot()
    }

    /// Bookmarks a failed (or otherwise worth-replaying) assistant turn for the overnight rematch.
    func saveToRematch(_ message: ChatMessage) {
        let all = messages
        let precedingUser = all.firstIndex(where: { $0.id == message.id }).flatMap { index in all[..<index].last(where: \.isUser) }
        guard let last = precedingUser ?? all.last(where: \.isUser) else { return }
        let workspace = activeProject?.workspace ?? FileManager.default.homeDirectoryForCurrentUser.path
        do {
            try backend.captureRematchTask(title: String(last.content.prefix(80)), prompt: last.content, workspacePath: workspace,
                                            verifyCommand: "", split: .dev, failureReason: message.error)
            loadEvolution()
            notice = "Saved to Overnight Rematch."
        } catch { evolutionError = plainMessage(error) }
    }

    func captureRematchTask(title: String, prompt: String, workspacePath: String, verifyCommand: String, split: RematchSplit) {
        do {
            try backend.captureRematchTask(title: title, prompt: prompt, workspacePath: workspacePath, verifyCommand: verifyCommand, split: split)
            loadEvolution()
        } catch { evolutionError = plainMessage(error) }
    }

    func deleteRematchTask(id: String) {
        do { try backend.deleteRematchTask(id: id); loadEvolution() } catch { evolutionError = plainMessage(error) }
    }

    func runOvernightRematchNow() {
        guard !evolutionBusy else { return }
        evolutionBusy = true
        evolutionError = nil
        Task {
            do { _ = try await backend.runOvernightRematchNow() } catch { evolutionError = plainMessage(error) }
            evolutionBusy = false
            loadEvolution()
        }
    }

    func rollbackChampion(toVersion version: Int) {
        do { _ = try backend.rollbackChampion(toVersion: version); loadEvolution() } catch { evolutionError = plainMessage(error) }
    }

    /// "Roll back this task": puts back the files the subscription agent changed in that run. The reply then reads "Rolled back".
    func rollBack(_ message: ChatMessage) {
        guard let threadId, let run = message.run else { return }
        do {
            _ = try backend.rollBack(threadId: threadId, runId: run)
            thread = backend.thread(threadId)
            Task { await refresh() }
        } catch { self.error = plainMessage(error) }
    }

    func approve(_ choice: String) {
        guard let approval = status?.job?.approval else { return }
        do { try backend.approve(id: approval.id, digest: approval.digest, choice: choice) } catch { self.error = plainMessage(error) }
        Task { await refresh() }
    }

    func undo(_ id: String) -> Bool {
        do {
            let result = try backend.undo(id)
            notice = result.removed ? "Removed \(result.path), which this edit had created." : "Put \(result.path) back as it was."
            return true
        } catch { self.error = plainMessage(error); return false }
    }

    func remember(_ message: ChatMessage) {
        let title = String(message.content.replacingOccurrences(of: "[#*_`>\\[\\]]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).prefix(48))
        do {
            let id = try backend.memoryRemember(title: title.isEmpty ? "Saved reply" : title, text: String(message.content.prefix(4000)), project: projectId)
            notice = "Saved to memory as \(id). Open Memory to rename or edit it."
        } catch { self.error = plainMessage(error) }
    }

    func reveal(_ file: PublishedFile) {
        do { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: try backend.artifactFile(file.id).path)]) }
        catch { self.error = plainMessage(error) }
    }

    /// Saves a published file under its own name in Downloads and opens it.
    func open(file: PublishedFile) {
        do {
            let source = URL(fileURLWithPath: try backend.artifactFile(file.id).path)
            let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? URL(fileURLWithPath: NSHomeDirectory())
            var target = downloads.appendingPathComponent(file.name)
            var n = 1
            while FileManager.default.fileExists(atPath: target.path) {
                let base = (file.name as NSString).deletingPathExtension, ext = (file.name as NSString).pathExtension
                target = downloads.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
                n += 1
            }
            try FileManager.default.copyItem(at: source, to: target)
            NSWorkspace.shared.open(target)
        } catch { self.error = (error as? BlackTeamError)?.message ?? "That file could not be opened." }
    }
}

/// What the menu bar and the app delegate call.
extension AppModel {
    public func newConversation() { startChat(currentKind); openCamp() }
    public func stopResponse() { cancel() }
    public var canStopResponse: Bool { activeJob }
    public func showAbout() { AboutPanel.show(version: version, runtime: status?.downloadedRuntime?.tag) }
}

/// The standard About panel, with the version and the runtime in the credits.
enum AboutPanel {
    @MainActor static func show(version: String, runtime: String?) {
        let credits = NSAttributedString(string: "Private AI. Total control.\nLocal by default. A cloud model is used only when you choose one." + (runtime.map { "\nllama.cpp build \($0)" } ?? ""),
                                         attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        NSApplication.shared.orderFrontStandardAboutPanel(options: [
            .applicationName: "Black Team Agent", .applicationVersion: version, .version: "", .credits: credits,
        ])
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
}

// MARK: Choices after a privacy refusal

extension AppModel {
    /// "Start a new cloud conversation": the words stay in the box and go to a fresh conversation, which the pre-send notice describes.
    func startNewCloudConversation() {
        let old = drafts.draft(draftKey)
        refusal = nil
        // A new conversation with the same subscription agent keeps the agent.
        if let agent = threadAgent { agentChoice = agent }
        startChat(currentKind)
        drafts.set(draftKey, message: old.message)
        drafts.set(draftKey, mode: old.mode)
        updatePrivacy()
    }

    /// "Switch back to <local model>": the model changes, the words stay in the box.
    func switchBackToLocal(_ check: PrivacyCheck) async {
        guard !check.localModelKey.isEmpty else { return }
        await switchModel(check.localModelKey)
        refusal = nil
    }

    /// "Send this conversation to <service>", after the person has read the confirmation that names the service. The whole conversation
    /// so far goes with the next message, which is sent right away.
    func sendToCloud(_ check: PrivacyCheck) {
        guard let id = threadId else { return }
        do {
            if let agent = threadAgent {
                try backend.convertToCloud(threadId: id, confirmingProvider: check.provider, agent: agent)
            } else {
                try backend.convertToCloud(threadId: id, confirmingProvider: check.provider)
            }
            thread = backend.thread(id)
            refusal = nil
            updatePrivacy()
            let draft = drafts.draft(draftKey)
            send(draft.message.trimmingCharacters(in: .whitespacesAndNewlines), mode: draft.mode)
        } catch { self.error = plainMessage(error) }
    }

    /// A project row's menu: cloud models are refused in a project until it is allowed here, once, on purpose.
    func setProjectCloud(_ project: ProjectSummary, allowed: Bool) async {
        await action(success: allowed ? "\(project.name) may now use cloud models. Conversations in it that use one leave this Mac."
                                       : "\(project.name) is local only again.") {
            _ = try backend.setProjectCloud(project.id, allowed: allowed, confirmed: allowed)
        }
        updatePrivacy()
    }
}
