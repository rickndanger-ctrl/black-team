import SwiftUI
import BlackTeamKit

/// "AGENT GYM": the overnight rematch's champion version, captured tasks by split, the Run Rematch
/// Now button, an inline Add Task form, and the Morning Level-Up Diff card. Styled identically to
/// InstantClusterPanel — neutral theme.field/theme.surface2, hairline theme.line, a terracotta accent
/// dot, WarmWaveText while running. No green/red filled boxes anywhere.
struct EvolutionPanel: View {
    @ObservedObject var model: AppModel
    @Environment(\.btTheme) private var theme
    @State private var showAddTask = false
    @State private var newTitle = ""
    @State private var newPrompt = ""
    @State private var newVerify = ""
    @State private var newSplit: RematchSplit = .dev

    private var snapshot: EvolutionSnapshot? { model.evolution }

    var body: some View {
        WorkCard(label: "AGENT GYM", title: "Overnight Rematch") {
            CardText("Run captured tasks in disposable workspace copies against a champion and candidate playbook. The current local model integration cannot apply edits yet. Verification commands run with your normal user permissions.")
            statusBanner.padding(.top, 14)
            if let notice = model.evolutionError { BTBanner(kind: .error, message: notice) { model.evolutionError = nil }.padding(.top, 14) }
            taskCounts.padding(.top, 16)
            addTaskSection.padding(.top, 16)
            if !(snapshot?.tasks.isEmpty ?? true) { taskList.padding(.top, 16) }
            if let report = snapshot?.latestReport { Divider().overlay(theme.line).padding(.vertical, 18); diffCard(report) }
        }
        .onAppear { if model.evolution == nil { model.loadEvolution() } }
    }

    // MARK: Status

    private var statusBanner: some View {
        let running = snapshot?.running ?? false
        let version = snapshot?.champion.version ?? 1
        return HStack(spacing: 12) {
            if running { WarmPulsingDot(size: 8) } else { Circle().fill(theme.accent).frame(width: 8, height: 8) }
            VStack(alignment: .leading, spacing: 2) {
                if running {
                    WarmWaveText(text: "RUNNING THE OVERNIGHT REMATCH\u{2026}", font: BTFont.mono(11, .semibold))
                } else {
                    Text("CHAMPION V\(version)").font(BTFont.mono(11, .semibold)).foregroundStyle(theme.ink)
                }
                Text(running ? "Replaying captured tasks in isolated workspaces." : "Workspace files are copied for each attempt.")
                    .btBody(11, 1.4, theme.muted)
            }
            Spacer(minLength: 8)
            Button("Run Rematch Now") { model.runOvernightRematchNow() }
                .buttonStyle(.btSecondary)
                .disabled(running || model.evolutionBusy)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(theme.line, lineWidth: 1))
    }

    // MARK: Task counts

    private var taskCounts: some View {
        let tasks = snapshot?.tasks ?? []
        return HStack(spacing: 14) {
            ForEach(RematchSplit.allCases, id: \.self) { split in
                let count = tasks.filter { $0.split == split }.count
                HStack(spacing: 6) {
                    Circle().fill(theme.accent).frame(width: 6, height: 6)
                    Text("\(splitLabel(split)) \u{00B7} \(count)").font(BTFont.mono(10.5)).foregroundStyle(theme.ink2)
                }
            }
            Spacer()
        }
    }

    private func splitLabel(_ split: RematchSplit) -> String {
        switch split {
        case .dev: return "Dev"
        case .promotion: return "Promotion"
        case .audit: return "Audit"
        }
    }

    // MARK: Add task

    private var addTaskSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            BTPlainDetails(title: "Add Task") {
                VStack(alignment: .leading, spacing: 10) {
                    BTTextField("Title", text: $newTitle)
                    BTTextField("Prompt", text: $newPrompt)
                    BTTextField("Verify command (e.g. swift test)", text: $newVerify, mono: true)
                    BTSegmented(options: RematchSplit.allCases.map { ($0, splitLabel($0)) }, selection: $newSplit)
                    HStack {
                        Spacer()
                        Button("Capture Task") {
                            model.captureRematchTask(title: newTitle, prompt: newPrompt,
                                                      workspacePath: model.activeProject?.workspace ?? FileManager.default.homeDirectoryForCurrentUser.path,
                                                      verifyCommand: newVerify, split: newSplit)
                            newTitle = ""; newPrompt = ""; newVerify = ""
                        }
                        .buttonStyle(.btPrimary)
                        .disabled(newTitle.trimmingCharacters(in: .whitespaces).isEmpty || newPrompt.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                .padding(.top, 10)
            }
        }
    }

    // MARK: Task list

    private var taskList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("CAPTURED TASKS").btEyebrow(theme)
            ForEach(snapshot?.tasks ?? []) { task in taskRow(task) }
        }
    }

    private func taskRow(_ task: CapturedTask) -> some View {
        HStack(spacing: 12) {
            Circle().fill(theme.accent).frame(width: 6, height: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(task.title).font(BTFont.body(13, .medium)).foregroundStyle(theme.ink)
                Text("\(splitLabel(task.split)) \u{00B7} \(task.taskFamily)").font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
            }
            Spacer()
            Button("Remove") { model.deleteRematchTask(id: task.id) }
                .buttonStyle(.plain).font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
    }

    // MARK: Morning Level-Up Diff

    private func diffCard(_ report: MorningLevelUpReport) -> some View {
        let history = snapshot?.history ?? []
        return VStack(alignment: .leading, spacing: 10) {
            Text("MORNING LEVEL-UP DIFF").btEyebrow(theme)
            HStack(spacing: 24) {
                metric("BASELINE V\(report.baselineVersion)", report.baselineMetrics)
                if let candidate = report.candidateMetrics { metric("CANDIDATE", candidate) }
            }
            Text(decisionLine(report)).font(BTFont.mono(11, .semibold)).foregroundStyle(theme.ink).padding(.top, 4)
            CardText(report.reason, small: true)
            if !report.playbookDiff.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("PLAYBOOK ADDITIONS").btEyebrow(theme).padding(.top, 6)
                    ForEach(report.playbookDiff, id: \.self) { line in
                        Text("\u{2022} \(line)").btBody(11.5, 1.5, theme.ink2)
                    }
                }
            }
            if history.count > 1 {
                HStack {
                    Spacer()
                    Button("Rollback to v\(report.baselineVersion)") { model.rollbackChampion(toVersion: report.baselineVersion) }
                        .buttonStyle(.btSecondary)
                }
                .padding(.top, 8)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 8).fill(theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
    }

    private func decisionLine(_ report: MorningLevelUpReport) -> String {
        switch report.decision {
        case "promoted": return "Promoted to v\(report.promotedVersion ?? report.baselineVersion + 1)."
        case "no_tasks": return "No tasks captured yet."
        default: return "Champion unchanged."
        }
    }

    private func metric(_ label: String, _ metrics: EvalMetrics) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(BTFont.mono(9)).tracking(1).foregroundStyle(theme.muted)
            Text(String(format: "%.0f%%", metrics.passRate * 100)).font(BTFont.mono(18, .semibold)).foregroundStyle(theme.ink)
            Text("\(metrics.tasksPassed)/\(metrics.tasksAttempted) tasks solved").font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
        }
    }
}
