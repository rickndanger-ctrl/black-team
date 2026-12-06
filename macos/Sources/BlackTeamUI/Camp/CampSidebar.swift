import SwiftUI
import AppKit
import BlackTeamKit

/// The "Black Team Camp" window's sidebar (`.companion-nav`): pages, the way back to the Command center,
/// New conversation, projects with their conversations nested under them, conversations, theme switch and note.
struct CampSidebar: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @Environment(\.btFlatLayout) private var flat
    @Environment(\.btMetrics) private var metrics
    @AppStorage(ThemeSetting.storageKey) private var storedTheme = ThemeSetting.system.rawValue
    @State private var naming: String?
    @State private var renaming: String?
    @State private var renameText = ""
    /// The conversation a "New project…" name is being typed for.
    @State private var projectFor: String?
    @State private var projectName = ""
    /// The project the person is being asked about: allowing cloud models is confirmed once, on purpose.
    @State private var allowing: ProjectSummary?

    private var loose: [ThreadSummary] {
        model.threads.filter { item in item.project == nil || !model.projects.contains { $0.id == item.project } }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                BrandWordmark().padding(.bottom, 14)
                Text("WORKSPACE").font(BTFont.mono(9)).tracking(1.44).foregroundStyle(theme.faint).frame(height: 13.5).padding(.horizontal, 12)
                VStack(spacing: 2) {
                    NavRow(title: "Chat", icon: .chat, selected: model.campPage == .chat) { model.showCamp(.chat) }
                    NavRow(title: "Models", icon: .chip, selected: model.campPage == .models) { model.showCamp(.models) }
                    NavRow(title: "Harnesses", icon: .terminal, selected: model.campPage == .harnesses) { model.showCamp(.harnesses) }
                    NavRow(title: "Schedules", symbol: "calendar", badge: model.waitingCount, selected: model.campPage == .schedules) { model.showCamp(.schedules) }
                    NavRow(title: "Phone QR", symbol: "qrcode", selected: model.campPage == .servers) { model.showCamp(.servers) }
                    NavRow(title: "Settings", symbol: "gearshape", selected: model.campPage == .settings) { model.showCamp(.settings) }
                }
                Button { model.newConversation() } label: {
                    HStack(spacing: 8) { Text("\u{FF0B} New conversation").font(BTFont.body(12, .medium)); Spacer(minLength: 0) }
                        .foregroundStyle(theme.ink)
                        .padding(.horizontal, 16).frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.surface2))
                        .overlay(RoundedRectangle(cornerRadius: Theme.radius).inset(by: 0.5).stroke(theme.line2, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(model.locked)
                .accessibilityLabel("New conversation")
                lists
                SidebarClusterRow(model: model)
                HStack { BlackTeamHelpButton(model: model); Spacer(minLength: 0) }.padding(.top, 4)
                ThemePicker(stored: $storedTheme)
                TextWeightPicker().padding(.top, 6)
            }
            .padding(.top, metrics.sidebarTop).padding(.horizontal, metrics.sidebarSide).padding(.bottom, 20)
            .frame(width: metrics.sidebarWidth - 1, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            Rectangle().fill(theme.line).frame(width: 1)
        }
        .frame(width: metrics.sidebarWidth)
        .frame(maxHeight: .infinity)
        .background(theme.sidebar.ignoresSafeArea())

    }

    /// `nav button.launch`: a hairline above, the grid icon, the name and an arrow.
    private var commandRow: some View {
        Button { model.openCommand() } label: {
            HStack(spacing: 11) {
                IconView(.grid, size: 16)
                Text("Command center").font(BTFont.body(12.5, .medium)).lineLimit(1)
                Spacer(minLength: 0)
                IconView(.arrow, size: 14).foregroundStyle(theme.faint)
            }
            .foregroundStyle(theme.muted)
            .padding(.horizontal, 12).padding(.top, 8).frame(height: 46)
            .overlay(alignment: .top) { Rectangle().fill(theme.line).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
        .accessibilityLabel("Command center")
    }

    // MARK: Projects and conversations

    @ViewBuilder private var lists: some View {
        let content = VStack(alignment: .leading, spacing: 2) {
            let pinned = model.threads.filter(\.pinned)
            if !pinned.isEmpty {
                heading("Pinned", button: false)
                ForEach(pinned, id: \.id) { item in conversationRow(item, nested: false) }
            }
            heading("Projects", button: true)
            if let name = naming {
                BTTextField("Project name", text: Binding(get: { name }, set: { naming = String($0.prefix(60)) }), compactHeight: 30)
                    .onSubmit { let value = name; naming = nil; Task { await model.createProject(name: value) } }
                    .onExitCommand { naming = nil }
                    .padding(.leading, 12).padding(.trailing, 4).padding(.bottom, 4)
            }
            if model.projects.isEmpty {
                if naming == nil { sideNote("Press \u{FF0B} to start a project.") }
            } else {
                ForEach(model.projects, id: \.id) { project in projectBlock(project) }
            }
            heading("Conversations", button: false)
            ForEach(loose, id: \.id) { item in conversationRow(item, nested: false) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        if flat { content.frame(minHeight: 0, maxHeight: .infinity, alignment: .top).clipped() } else {
            ScrollView { content }.scrollIndicators(.automatic).frame(minHeight: 40)
        }
    }

    private func heading(_ title: String, button: Bool) -> some View {
        HStack(spacing: 0) {
            Text(title.uppercased()).font(BTFont.mono(9)).tracking(1.44).foregroundStyle(theme.faint)
            Spacer(minLength: 0)
            if button {
                Button { naming = naming == nil ? "" : nil } label: {
                    Text("\u{FF0B}").font(BTFont.body(13)).foregroundStyle(theme.muted)
                        .frame(width: 22, height: 22)
                        .overlay(RoundedRectangle(cornerRadius: 5).inset(by: 0.5).stroke(theme.line2, lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(model.locked)
                .help("New project").accessibilityLabel("New project")
            }
        }
        .frame(height: button ? 22 : 13.5)
        .padding(.leading, 12).padding(.trailing, 4).padding(.top, 10).padding(.bottom, 4)
    }

    private func sideNote(_ text: String) -> some View {
        Text(text).btBody(11, 1.5, theme.faint).padding(.horizontal, 12).padding(.top, 2).padding(.bottom, 6)
    }

    private func projectBlock(_ project: ProjectSummary) -> some View {
        let mine = model.threads.filter { $0.project == project.id }
        let open = model.projectId == project.id
        return VStack(alignment: .leading, spacing: 2) {
            Button { open ? model.leaveProject() : model.openProject(project) } label: {
                HStack(spacing: 9) {
                    IconView(.folder, size: 14).foregroundStyle(open ? theme.accent : theme.muted)
                    Text(project.name).font(BTFont.body(12, .medium)).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if !mine.isEmpty { Text("\(mine.count)").font(BTFont.mono(10)).foregroundStyle(theme.faint) }
                }
                .foregroundStyle(open ? theme.ink : theme.ink2)
                .padding(.horizontal, 13).padding(.vertical, 11)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 8).fill(open ? theme.accent.opacity(theme.isDark ? 0.20 : 0.13) : .clear))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(open ? theme.accent.opacity(0.32) : .clear, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!project.exists || model.locked)
            .contextMenu {
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.workspace)]) }.disabled(!project.exists)

            }
            .accessibilityLabel(project.name)
            .accessibilityValue(open ? "expanded" : "collapsed")
            if open {
                if mine.isEmpty { sideNote("No conversations yet. Send a message to start.") }
                ForEach(mine, id: \.id) { conversationRow($0, nested: true) }
            }
        }
    }

    private func conversationRow(_ item: ThreadSummary, nested: Bool) -> some View {
        let selected = model.threadId == item.id && model.campPage == .chat
        let title = item.title.isEmpty ? "Untitled conversation" : item.title
        return Group {
            if projectFor == item.id {
                BTTextField("New project name", text: Binding(get: { projectName }, set: { projectName = String($0.prefix(60)) }), compactHeight: 30)
                    .onSubmit { let id = item.id, name = projectName; projectFor = nil; Task { await model.createProject(name: name, moving: id) } }
                    .onExitCommand { projectFor = nil }
            } else if renaming == item.id {
                BTTextField("Title", text: $renameText, compactHeight: 30)
                    .onSubmit { let id = item.id, text = renameText; renaming = nil; Task { await model.rename(id, to: text) } }
                    .onExitCommand { renaming = nil }
            } else {
                Button { model.openConversation(item) } label: {
                    HStack(alignment: .top, spacing: 9) {
                        Image(systemName: "bubble.left")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundStyle(selected ? theme.accent : theme.faint)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(title).font(BTFont.body(12)).lineSpacing(max(0, 12 * 1.45 - BTFont.natural(12)))
                                .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
                            Text("\(item.privacy == "cloud" ? "Cloud \u{00B7} \(item.provider)" : model.cloudSelected ? "On this Mac" : model.activeCard?.name ?? model.modelName) \u{00B7} \(ChatKind(rawValue: item.kind)?.label ?? item.kind.capitalized)")
                                .font(BTFont.mono(9)).tracking(0.5).foregroundStyle(theme.faint).padding(.top, 4)
                                .lineLimit(1).truncationMode(.tail)
                        }
                    }
                    .foregroundStyle(selected ? theme.ink : theme.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 11).padding(.trailing, 10).padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 8).fill(selected ? theme.accent.opacity(theme.isDark ? 0.20 : 0.14) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? theme.accent.opacity(0.35) : .clear, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.locked)
                .contextMenu {
                    let busy = model.activeJob && model.status?.job?.threadId == item.id
                    Button(item.pinned ? "Unpin" : "Pin") { Task { await model.setPinned(item.id, !item.pinned) } }.disabled(busy)
                    Menu("Move to project") {
                        ForEach(model.projects.filter { $0.id != item.project }, id: \.id) { project in
                            Button(project.name) { Task { await model.move(item.id, toProject: project.id) } }
                        }
                        if item.project != nil { Button("No project") { Task { await model.move(item.id, toProject: nil) } } }
                        Divider()
                        Button("New project\u{2026}") { projectName = ""; projectFor = item.id }
                    }
                    .disabled(busy)
                    Button("Rename\u{2026}") { renameText = item.title; renaming = item.id }.disabled(busy)
                }
                .accessibilityLabel(title)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(.leading, nested ? 14 : 0)
        .overlay(alignment: .leading) { if nested { Rectangle().fill(theme.line2).frame(width: 1).padding(.leading, 14) } }
    }
}
