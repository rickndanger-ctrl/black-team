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
    @State private var messagesConnected = false
    @State private var axTrusted: Bool = AXIsProcessTrusted()

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkCard(label: "PERSONAL CONNECTIONS", title: "Connect your Mac apps") {
                CardText("Grant macOS permissions for Personal mode to work with your Mac apps. Sending email or iMessages requires your approval.").padding(.bottom, 12)
                VStack(spacing: 8) {
                    connectionRow(title: "Apple Mail", detail: "Read inbox, draft replies & send emails with 1-tap approval", actionLabel: connectingApp == "Mail" ? "Connecting\u{2026}" : "Connect") {
                        connectAutomation(appName: "Mail", probe: "tell application \"Mail\" to return name")
                    }
                    connectionRow(title: "Calendar", detail: "Check your agenda & create events locally", actionLabel: connectingApp == "Calendar" ? "Connecting\u{2026}" : "Connect") {
                        connectAutomation(appName: "Calendar", probe: "tell application \"Calendar\" to return name")
                    }
                    connectionRow(title: "Reminders", detail: "Read open lists & add reminders locally", actionLabel: connectingApp == "Reminders" ? "Connecting\u{2026}" : "Connect") {
                        connectAutomation(appName: "Reminders", probe: "tell application \"Reminders\" to return name")
                    }
                    connectionRow(
                        title: "Messages",
                        detail: messagesConnected ? "Ready to send iMessages with your approval" : "Connect your iMessage account to send approved texts",
                        actionLabel: connectingApp == "Messages" ? "Connecting…" : messagesConnected ? "Check Again" : "Connect",
                        active: messagesConnected
                    ) {
                        connectAutomation(appName: "Messages", probe: PersonalTools.messagesConnectionProbe)
                    }
                    connectionRow(title: "Desktop Control (UI Map)", detail: axTrusted ? "Accessibility enabled \u{2014} ready to inspect and drive any Mac app" : "Required for Clawd-Cursor-style UI map inspection & element clicks", actionLabel: axTrusted ? "Enabled" : "Grant Access", active: axTrusted) {
                        requestAccessibility()
                    }
                }
                if let note = connectionNote {
                    Text(note).btBody(11, 1.5, theme.muted).padding(.top, 10)
                }
            }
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

    private func connectionRow(title: String, detail: String, actionLabel: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Circle().fill(active ? theme.accent : theme.faint).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(BTFont.body(12.5, .semibold)).foregroundStyle(theme.ink)
                Text(detail).btBody(11, 1.4, theme.muted)
            }
            Spacer(minLength: 8)
            Button(actionLabel, action: action)
                .buttonStyle(.btSecondary)
                .disabled(connectingApp != nil)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
    }

    private func connectAutomation(appName: String, probe: String) {
        connectingApp = appName
        connectionNote = "Triggering macOS permission prompt for \(appName)\u{2026}"
        if appName == "Messages" {
            NSApp.activate(ignoringOtherApps: true)
            Task {
                let result = await PersonalTools.connectMessages()
                connectingApp = nil
                messagesConnected = result.exitCode == 0
                if messagesConnected {
                    connectionNote = "Messages connected and ready."
                } else if result.stderr.contains("MESSAGES_SIGN_IN_REQUIRED") {
                    connectionNote = "Sign in to iMessage in Messages, then check the connection again."
                } else {
                    connectionNote = "Allow Messages under Black Team in System Settings → Privacy & Security → Automation. Then check the connection again."
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
                }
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
            var message = "\(appName) connected and ready."
            var succeeded = false
            do {
                try process.run()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    succeeded = true
                } else {
                    let err = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if err.contains("MESSAGES_SIGN_IN_REQUIRED") {
                        message = "Sign in to iMessage in the Messages app on this Mac, then check the connection again."
                    } else if err.contains("-1743") || err.isEmpty {
                        message = "Allow \(appName) under Black Team Agent in System Settings \u{2192} Privacy & Security \u{2192} Automation."
                    } else {
                        message = "\(appName): \(err)"
                    }
                }
            } catch {
                message = "Could not probe \(appName): \(error.localizedDescription)"
            }
            let outcome = (succeeded: succeeded, message: message)
            await MainActor.run {
                connectingApp = nil
                connectionNote = outcome.message
                if appName == "Messages" { messagesConnected = outcome.succeeded }
            }
        }
    }

    private func requestAccessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        axTrusted = trusted
        if trusted {
            connectionNote = "Desktop Control (Accessibility) is enabled."
        } else {
            connectionNote = "Toggle Black Team Agent on in System Settings \u{2192} Privacy & Security \u{2192} Accessibility."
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
