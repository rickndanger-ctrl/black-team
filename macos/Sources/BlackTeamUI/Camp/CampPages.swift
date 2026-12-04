import SwiftUI
import AppKit
import ApplicationServices
import BlackTeamKit

// Plugins ("Tools & workspace"), DSH sessions and Servers & access (Companion.jsx, AgentPanels.jsx, MobileApp.jsx).

/// `.notice`: a quiet outlined line.
struct CampNotice: View {
    let text: String
    @Environment(\.btTheme) private var theme
    var body: some View {
        Text(text).btBody(12, 1.6, theme.ink).frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 17).padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.surface2))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.line2, lineWidth: 1))
    }
}

/// A field-looking, read-only line (`input` in `.workspace-setting`).
struct FieldText: View {
    let text: String
    var mono = false
    var monoSize: CGFloat = 11
    var disabled = false
    @Environment(\.btTheme) private var theme
    var body: some View {
        HStack { Text(text).font(mono ? BTFont.mono(monoSize) : BTFont.body(12)).foregroundStyle(disabled ? theme.faint : theme.ink).lineLimit(1).minimumScaleFactor(mono ? 0.8 : 1).truncationMode(.middle); Spacer(minLength: 0) }
            .padding(.horizontal, 12).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.field))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.line2, lineWidth: 1))
            .opacity(disabled ? 0.45 : 1)
    }
}

// MARK: - Plugins

struct PluginsPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @State private var connectionNote: String?
    @State private var connectingApp: String?
    @State private var mailConnected = false
    @State private var calendarConnected = false
    @State private var remindersConnected = false
    @AppStorage("messagesAccountVerified") private var messagesAccountVerified = false
    @State private var messagesPermitted = false
    @State private var refreshingAutomation = false
    @State private var axTrusted: Bool = AXIsProcessTrusted()

    private var messagesConnected: Bool { messagesPermitted && messagesAccountVerified }

    private var connectedCount: Int {
        [mailConnected, calendarConnected, remindersConnected, messagesConnected, axTrusted].filter { $0 }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkCard(label: "PERSONAL CONNECTIONS \u{00B7} \(connectedCount) OF 5 CONNECTED", title: "Connect your Mac apps") {
                CardText("Grant macOS permissions for Personal mode to work with your Mac apps. Sending email or iMessages requires your approval.").padding(.bottom, 12)
                VStack(spacing: 8) {
                    connectionRow(
                        title: "Apple Mail",
                        detail: mailConnected ? "Connected \u{2014} ready to read inbox, draft replies & send with 1-tap approval" : "Read inbox, draft replies & send emails with 1-tap approval",
                        connecting: connectingApp == "Mail",
                        connected: mailConnected,
                        actionLabel: "Connect"
                    ) {
                        connectAutomation(appName: "Mail", bundleId: "com.apple.mail", probe: "tell application \"Mail\" to return (count of accounts) as text")
                    }
                    connectionRow(
                        title: "Calendar",
                        detail: calendarConnected ? "Connected \u{2014} ready to check agenda & create events" : "Check your agenda & create events locally",
                        connecting: connectingApp == "Calendar",
                        connected: calendarConnected,
                        actionLabel: "Connect"
                    ) {
                        connectAutomation(appName: "Calendar", bundleId: "com.apple.iCal", probe: "tell application \"Calendar\" to return (count of calendars) as text")
                    }
                    connectionRow(
                        title: "Reminders",
                        detail: remindersConnected ? "Connected \u{2014} ready to read lists & add reminders" : "Read open lists & add reminders locally",
                        connecting: connectingApp == "Reminders",
                        connected: remindersConnected,
                        actionLabel: "Connect"
                    ) {
                        connectAutomation(appName: "Reminders", bundleId: "com.apple.reminders", probe: "tell application \"Reminders\" to return (count of lists) as text")
                    }
                    connectionRow(
                        title: "Messages",
                        detail: messagesConnected ? "Ready to send iMessages with your approval" : "Connect your iMessage account to send approved texts",
                        connecting: connectingApp == "Messages",
                        connected: messagesConnected,
                        actionLabel: "Connect"
                    ) {
                        connectAutomation(appName: "Messages", bundleId: PersonalTools.messagesBundleID, probe: PersonalTools.messagesConnectionProbe)
                    }
                    connectionRow(
                        title: "Desktop Control (UI Map)",
                        detail: axTrusted ? "Connected \u{2014} Accessibility enabled to inspect & drive any Mac app" : "Required for Clawd-Cursor-style UI map inspection & element clicks",
                        connecting: false,
                        connected: axTrusted,
                        actionLabel: "Grant Access"
                    ) {
                        requestAccessibility()
                    }
                }
                if let note = connectionNote {
                    Text(note).btBody(11, 1.5, theme.muted).padding(.top, 10)
                }
            }
            .onAppear { refreshConnectionStates() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refreshConnectionStates()
            }
            WorkCard(label: "APPROVALS", title: "When your local model asks first") {
                Toggle("Skip approval cards for routine terminal commands", isOn: Binding(
                    get: { model.skipRoutineApprovals }, set: { model.setSkipRoutineApprovals($0) }))
                    .toggleStyle(.switch).padding(.top, 14)
                CardText("On: installs, moving files, stopping processes and similar everyday commands run without a card, and each one is marked \u{201C}not asked\u{201D} in the conversation. Meant for small jobs: it switches itself off whenever Black Team restarts.")
                CardText("Always asks, on or off: deleting or wiping (rm, dd), admin rights (sudo), shutting down, reaching another computer (ssh, scp, rsync), git push and history rewrites, timers and login items (crontab, launchctl), any download or upload (curl, wget), npx, docker run, anything piped into a shell, secret files, sending mail or texts, adding calendar events, clicking or typing in other apps, and every scheduled run.").padding(.bottom, 10)
            }
            .onAppear { model.loadSkipRoutineApprovals() }
            WorkCard(label: "WORKSPACE", title: "Where your agent works") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Folder on this computer").font(BTFont.body(12, .semibold)).foregroundStyle(theme.ink).frame(height: 18, alignment: .leading)
                    HStack(spacing: 10) {
                        FieldText(text: model.status?.config.workspace ?? "")
                        Button("Choose folder") { chooseFolder() }.buttonStyle(.btSecondary).disabled(model.busy)
                    }
                }
                .padding(.top, 16)
                CardText("Choose an existing folder. Agent tools run as your Mac user; this folder is the starting location, not a sandbox.").padding(.bottom, 10)
            }
            WorkCard(label: "ENGINE", title: "What runs your Code conversations") {
                HStack(spacing: 2) {
                    engineButton("Black Team", selected: true)
                }
                .padding(3)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
                .overlay(RoundedRectangle(cornerRadius: 8).inset(by: 0.5).stroke(theme.line, lineWidth: 1))
                .padding(.top, 0)
                CardText("Black Team\u{2019}s own engine, built for local models: it measures your model\u{2019}s speed and sizes its work to match, and shows every change.").padding(.bottom, 10)
            }
        }
        .padding(.top, 16)
    }

    private func engineButton(_ title: String, selected: Bool) -> some View {
        Button {} label: {
            Text(title).font(BTFont.body(12, .medium)).foregroundStyle(selected ? theme.ink : theme.muted)
                .padding(.horizontal, 14).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 5).fill(selected ? theme.surface2 : .clear))
                .overlay(RoundedRectangle(cornerRadius: 5).inset(by: 0.5).stroke(selected ? theme.line2 : .clear, lineWidth: 1))
                .btShadow(selected ? theme.shadow : .none)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func chooseFolder() {
        guard let path = model.choose("workspace") else { return }
        Task { await model.action(success: "Workspace set to \(path).", { try await model.backend.saveSetup(["workspace": .string(path)]) }) }
    }

    private func connectionRow(title: String, detail: String, connecting: Bool, connected: Bool, actionLabel: String, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            if connecting {
                WarmPulsingDot(size: 7)
            } else if connected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.accent)
            } else {
                Circle().fill(theme.faint).frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(BTFont.body(12.5, .semibold)).foregroundStyle(theme.ink)
                Text(detail).btBody(11, 1.4, connected ? theme.ink2 : theme.muted)
            }
            Spacer(minLength: 8)
            if connecting {
                WarmWaveText(text: "Connecting\u{2026}", font: BTFont.mono(10.5, .medium))
                    .padding(.horizontal, 10).padding(.vertical, 6)
            } else if connected {
                Button(action: action) {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        Text("Connected").font(BTFont.mono(10.5, .medium))
                    }
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(theme.surface2))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.accent.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Click to re-verify \(title)")
            } else {
                Button(actionLabel, action: action)
                    .buttonStyle(.btSecondary)
                    .disabled(connectingApp != nil)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(connected ? theme.accent.opacity(0.35) : theme.line, lineWidth: 1))
    }

    /// Silent live permission check (does NOT trigger dialogs) so checkmarks stay accurate across launches
    /// and update the instant the user returns from System Settings.
    private func refreshConnectionStates() {
        axTrusted = AXIsProcessTrusted()
        messagesPermitted = UserDefaults.standard.bool(forKey: Self.grantKey(PersonalTools.messagesBundleID))
        guard connectingApp == nil, !refreshingAutomation else { return }
        refreshingAutomation = true
        Task {
            let states = await Task.detached {
                (Self.isAutomationPermitted(bundleId: "com.apple.mail"),
                 Self.isAutomationPermitted(bundleId: "com.apple.iCal"),
                 Self.isAutomationPermitted(bundleId: "com.apple.reminders"))
            }.value
            mailConnected = states.0
            calendarConnected = states.1
            remindersConnected = states.2
            refreshingAutomation = false
        }
    }

    private nonisolated static func grantKey(_ bundleId: String) -> String { "automationGranted.\(bundleId)" }

    /// macOS can only answer for an app that is running. For a closed app this returns what was last seen, so a granted
    /// app keeps its checkmark instead of showing as disconnected.
    private nonisolated static func isAutomationPermitted(bundleId: String) -> Bool {
        let remembered = UserDefaults.standard.bool(forKey: grantKey(bundleId))
        var target = AEDesc()
        guard let data = bundleId.data(using: .utf8) else { return remembered }
        let created = data.withUnsafeBytes { bytes -> OSStatus in
            guard let base = bytes.baseAddress else { return OSStatus(paramErr) }
            return OSStatus(AECreateDesc(DescType(typeApplicationBundleID), base, bytes.count, &target))
        }
        guard created == noErr else { return remembered }
        defer { AEDisposeDesc(&target) }
        let status = AEDeterminePermissionToAutomateTarget(&target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        switch status {
        case noErr: UserDefaults.standard.set(true, forKey: grantKey(bundleId)); return true
        case OSStatus(errAEEventNotPermitted), OSStatus(errAEEventWouldRequireUserConsent):
            UserDefaults.standard.set(false, forKey: grantKey(bundleId)); return false
        default: return remembered   // procNotFound: the app is closed
        }
    }

    private func connectAutomation(appName: String, bundleId: String, probe: String) {
        connectingApp = appName
        connectionNote = "Checking macOS Automation permission for \(appName)\u{2026}"
        if appName == "Messages" {
            NSApp.activate(ignoringOtherApps: true)
            Task {
                let result = await PersonalTools.runScript(PersonalTools.messagesConnectionProbe)
                connectingApp = nil
                let granted = result.exitCode == 0 || result.stderr.contains("MESSAGES_SIGN_IN_REQUIRED")
                messagesAccountVerified = result.exitCode == 0
                if granted {
                    UserDefaults.standard.set(true, forKey: Self.grantKey(bundleId))
                    connectionNote = result.exitCode == 0
                        ? "Messages connected and ready."
                        : "Sign in to iMessage in Messages, then check the connection again."
                } else if result.stderr.contains("-1743") {
                    UserDefaults.standard.set(false, forKey: Self.grantKey(bundleId))
                    connectionNote = "Allow Messages under Black Team in System Settings → Privacy & Security → Automation. Then check the connection again."
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
                } else {
                    connectionNote = "Messages did not answer the connection check. If macOS asks for permission, allow it, then check the connection again."
                }
                refreshConnectionStates()
            }
            return
        }
        Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", probe]
            let errPipe = Pipe()
            process.standardOutput = Pipe()
            process.standardError = errPipe
            var succeeded = false
            var denied = false
            var message = "\(appName) connected and ready."
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    succeeded = true
                } else {
                    let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    denied = err.contains("-1743") || err.localizedCaseInsensitiveContains("not authorized")
                    if err.contains("MESSAGES_SIGN_IN_REQUIRED") {
                        message = "Sign in to iMessage in the Messages app on this Mac, then check the connection again."
                    } else if denied || err.isEmpty {
                        let guidance = "Turn on \(appName) under Black Team Agent in System Settings \u{2192} Privacy & Security \u{2192} Automation"
                        message = appName == "Messages"
                            ? guidance + ", then check the connection again."
                            : guidance + " \u{2014} this card updates automatically when you return."
                    } else {
                        message = "\(appName): \(err)"
                    }
                }
            } catch {
                message = "Could not probe \(appName): \(error.localizedDescription)"
            }
            let outcome = (succeeded: succeeded, denied: denied, message: message)
            await MainActor.run {
                connectingApp = nil
                connectionNote = outcome.message
                if outcome.succeeded {
                    UserDefaults.standard.set(true, forKey: Self.grantKey(bundleId))
                } else if outcome.denied {
                    UserDefaults.standard.set(false, forKey: Self.grantKey(bundleId))
                    // The prompt only appears once; after a "Don't Allow" the switch lives in System Settings.
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
                }
                refreshConnectionStates()
            }
        }
    }

    private func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        axTrusted = trusted
        if trusted {
            connectionNote = "Desktop Control (Accessibility) is connected and ready."
        } else {
            connectionNote = "Toggle Black Team Agent on in System Settings \u{2192} Privacy & Security \u{2192} Accessibility \u{2014} this card updates automatically when you return."
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}

// MARK: - DSH sessions

/// DeepSeek Harness keeps its sessions in a folder that belongs to its own install; Black Team has no stable place to
/// read them from on a Mac, so the page shows the daily page's empty state.
struct SessionsPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CampNotice(text: "Open a harness, choose its session in the sidebar, then review changes or send your next instruction.")
            Text("No saved DSH sessions yet.").font(BTFont.body(13)).foregroundStyle(theme.ink).btLines(13, 1.5).padding(.top, 16)
        }
    }
}

// MARK: - Servers & access

struct ServersPage: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme

    var body: some View {
        let runtime = model.status?.runtime
        VStack(alignment: .leading, spacing: 0) {
            PhoneAccessCard(model: model, phone: model.phone)
            ForEach(model.status?.models ?? [], id: \.key) { item in
              if item.isCloud {
                // No server to start: it is reached over the internet when a message is sent.
                WorkCard(label: "CLOUD", title: item.name) {
                    CardText("Reached over the internet at \(item.provider). Conversations with it leave this Mac, and memory is not used in them.").padding(.bottom, 4)
                    HStack(spacing: 10) {
                        Button("Open agent workspace") { Task { await model.openAgentWorkspace(item.key) } }.buttonStyle(.btSecondary).disabled(model.busy)
                    }
                    .padding(.top, 4)
                }
              } else {
                let ready = item.active && runtime?.ready == true
                let starting = item.active && runtime?.state == "starting"
                let on = ready || starting
                WorkCard(label: ready ? "READY" : starting ? "STARTING" : "OFFLINE", title: item.name) {
                    CardText(item.active && runtime?.busy == true ? "Model is working" : ready ? "Ready for your next request" : "Start this model to chat or launch an agent.").padding(.bottom, 4)
                    HStack(spacing: 10) {
                        Button(on ? "Stop server" : "Start server") { Task { await model.setServer(item.key, on: !on) } }.buttonStyle(.btPrimary).disabled(model.busy)
                        Button("Open agent workspace") { Task { await model.openAgentWorkspace(item.key) } }.buttonStyle(.btSecondary).disabled(model.busy)
                    }
                    .padding(.top, 4)
                }
              }
            }
            PhoneAppCard()
        }
        .padding(.top, 16)
        // Tailscale is asked when the page opens and every so often while it stays open.
        .task {
            while !Task.isCancelled && model.phone.autoRefresh {
                await model.phone.refresh(model)
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
    }
}
