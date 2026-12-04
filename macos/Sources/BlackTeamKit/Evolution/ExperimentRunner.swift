import Foundation

// The Karpathy-style "overnight rematch": replay captured tasks against the current champion and
// against candidate playbook mutations in disposable workspaces, and promote the candidate only
// when it strictly beats the champion on a held-out set with zero regressions.

/// Proposes a fix for a captured task inside an isolated workspace. A production implementation calls
/// the local model; a test gives a deterministic mock.
public protocol CandidateSolver: Sendable {
    func solve(task: CapturedTask, workspacePath: String, champion: ChampionManifest, candidateIndex: Int) async throws -> String
}

/// The text to show for an error, as `plainMessage` does in the interface layer.
private func rematchErrorText(_ error: Error) -> String { (error as? BlackTeamError)?.message ?? "\(error)" }

/// Runs `attempts` (default 2) independent solve attempts for one task, each in its own fresh
/// `IsolatedWorkspace`, verifies each with `DeterministicVerifier`, and keeps the fastest attempt
/// that both passed and left protected test files untouched.
public struct VerifiedCandidateSearch: Sendable {
    public var attempts: Int
    public var verifier: DeterministicVerifier

    public init(attempts: Int = 2, verifier: DeterministicVerifier = DeterministicVerifier()) { self.attempts = attempts; self.verifier = verifier }

    /// Tries every attempt, even after one already passed, so the fastest passing one can be chosen.
    public func run(task: CapturedTask, champion: ChampionManifest, solver: CandidateSolver) async -> TaskEvalReceipt {
        var passing: [(result: VerifyResult, index: Int)] = []
        var lastFailure: VerifyResult?
        for index in 0..<max(1, attempts) {
            guard let workspace = try? IsolatedWorkspace.make(for: task) else {
                lastFailure = VerifyResult(exitCode: -1, passed: false, outputTail: "Could not prepare an isolated workspace.", durationSec: 0, protectedFilesUntouched: true)
                continue
            }
            defer { workspace.cleanup() }
            do { _ = try await solver.solve(task: task, workspacePath: workspace.path, champion: champion, candidateIndex: index) } catch {
                lastFailure = VerifyResult(exitCode: -1, passed: false, outputTail: redactSecrets(rematchErrorText(error)), durationSec: 0, protectedFilesUntouched: true)
                continue
            }
            let result = verifier.run(task, in: workspace)
            if result.passed && result.protectedFilesUntouched { passing.append((result, index)) } else { lastFailure = result }
        }
        if let best = passing.min(by: { $0.result.durationSec < $1.result.durationSec }) {
            return TaskEvalReceipt(taskId: task.id, taskTitle: task.title, split: task.split, passed: true, durationSec: best.result.durationSec,
                                    candidateIndex: best.index, outputTail: best.result.outputTail, protectedFilesUntouched: true)
        }
        let failure = lastFailure ?? VerifyResult(exitCode: -1, passed: false, outputTail: "No attempt produced a result.", durationSec: 0, protectedFilesUntouched: true)
        return TaskEvalReceipt(taskId: task.id, taskTitle: task.title, split: task.split, passed: false, durationSec: failure.durationSec,
                                candidateIndex: attempts - 1, outputTail: failure.outputTail, protectedFilesUntouched: failure.protectedFilesUntouched)
    }
}

/// The full three-layer rematch: dev evaluation, candidate dev evaluation, and (only when the candidate
/// strictly beats the champion on dev with zero regressions) a sealed promotion-set evaluation that
/// decides whether to atomically promote.
public struct OvernightRematchRunner: Sendable {
    public var search: VerifiedCandidateSearch
    public var now: @Sendable () -> Date

    public init(search: VerifiedCandidateSearch = VerifiedCandidateSearch(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.search = search; self.now = now
    }

    private func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }

    /// Evaluates one manifest ("champion" or "candidate") against `tasks`, running every task through
    /// `search`, then summarizing the receipts into `EvalMetrics`.
    public func evaluate(_ manifest: ChampionManifest, tasks: [CapturedTask], solver: CandidateSolver) async -> EvalMetrics {
        guard !tasks.isEmpty else { return .empty }
        var receipts: [TaskEvalReceipt] = []
        for task in tasks { receipts.append(await search.run(task: task, champion: manifest, solver: solver)) }
        let passed = receipts.filter(\.passed).count
        return EvalMetrics(tasksAttempted: receipts.count, tasksPassed: passed, passRate: Double(passed) / Double(receipts.count),
                            medianDurationSec: median(receipts.map(\.durationSec)), regressions: 0, receipts: receipts)
    }

    /// Runs the full rematch for one candidate manifest (the champion's playbook plus `playbookAdditions`
    /// and `routingNotes`) against the tasks captured in `store`, and decides whether to promote it.
    public func run(store: TraceCaptureStore, champions: ChampionStore, candidatePlaybookAdditions: [String], candidateRoutingNotes: String,
                     solverFor: @Sendable (ChampionManifest) -> CandidateSolver) async -> MorningLevelUpReport {
        let startedAt = now()
        let champion = champions.current()
        let devTasks = store.list(split: .dev)
        let promotionTasks = store.list(split: .promotion)

        guard !devTasks.isEmpty else {
            let report = MorningLevelUpReport(runId: CoreFS.hex(16), startedAt: startedAt, finishedAt: now(), state: "finished",
                                               baselineVersion: champion.version, promotedVersion: nil, baselineMetrics: .empty,
                                               candidateMetrics: nil, decision: "no_tasks", reason: "No dev tasks are captured yet, so there is nothing to rematch.",
                                               playbookDiff: [])
            try? champions.saveReport(report)
            return report
        }

        let baselineMetrics = await evaluate(champion, tasks: devTasks, solver: solverFor(champion))

        let candidate = ChampionManifest(id: CoreFS.hex(16), version: max(champion.version, champions.history().map(\.version).max() ?? 0) + 1, createdAt: startedAt, parentVersion: champion.version,
                                          playbookAdditions: champion.playbookAdditions + candidatePlaybookAdditions,
                                          routingNotes: candidateRoutingNotes.isEmpty ? champion.routingNotes : candidateRoutingNotes,
                                          promotedReason: "", metrics: nil)
        let candidateDevMetrics = await evaluate(candidate, tasks: devTasks, solver: solverFor(candidate))
        let regressions = countRegressions(baseline: baselineMetrics, candidate: candidateDevMetrics)

        let beatsOnDev = candidateDevMetrics.passRate > baselineMetrics.passRate && regressions == 0
        guard beatsOnDev else {
            let report = MorningLevelUpReport(runId: CoreFS.hex(16), startedAt: startedAt, finishedAt: now(), state: "finished",
                                               baselineVersion: champion.version, promotedVersion: nil, baselineMetrics: baselineMetrics,
                                               candidateMetrics: candidateDevMetrics, decision: "kept_champion",
                                               reason: "The candidate did not beat the champion on the dev set with zero regressions.",
                                               playbookDiff: candidatePlaybookAdditions)
            try? champions.saveReport(report)
            return report
        }

        guard !promotionTasks.isEmpty else {
            let report = MorningLevelUpReport(runId: CoreFS.hex(16), startedAt: startedAt, finishedAt: now(), state: "finished",
                                               baselineVersion: champion.version, promotedVersion: nil, baselineMetrics: baselineMetrics,
                                               candidateMetrics: candidateDevMetrics, decision: "kept_champion",
                                               reason: "The candidate beat the champion on dev, but no sealed promotion tasks are captured to confirm it.",
                                               playbookDiff: candidatePlaybookAdditions)
            try? champions.saveReport(report)
            return report
        }

        // Sealed promotion set: a paired baseline vs candidate run neither side was tuned against.
        let baselinePromotionMetrics = await evaluate(champion, tasks: promotionTasks, solver: solverFor(champion))
        let candidatePromotionMetrics = await evaluate(candidate, tasks: promotionTasks, solver: solverFor(candidate))
        let promotionRegressions = countRegressions(baseline: baselinePromotionMetrics, candidate: candidatePromotionMetrics)

        guard candidatePromotionMetrics.passRate > baselinePromotionMetrics.passRate && promotionRegressions == 0 else {
            let report = MorningLevelUpReport(runId: CoreFS.hex(16), startedAt: startedAt, finishedAt: now(), state: "finished",
                                               baselineVersion: champion.version, promotedVersion: nil, baselineMetrics: baselinePromotionMetrics,
                                               candidateMetrics: candidatePromotionMetrics, decision: "kept_champion",
                                               reason: "The candidate did not clear the sealed promotion gate, so the champion is unchanged. Rollback is available.",
                                               playbookDiff: candidatePlaybookAdditions)
            try? champions.saveReport(report)
            return report
        }

        var promoted = candidate
        promoted.metrics = candidatePromotionMetrics
        promoted.promotedReason = String(format: "Beat champion v%d on dev (%.0f%% \u{2192} %.0f%%) and the sealed promotion set (%.0f%% \u{2192} %.0f%%) with zero regressions.",
                                          champion.version, baselineMetrics.passRate * 100, candidateDevMetrics.passRate * 100,
                                          baselinePromotionMetrics.passRate * 100, candidatePromotionMetrics.passRate * 100)
        do {
            try champions.promote(promoted)
        } catch {
            let report = MorningLevelUpReport(runId: CoreFS.hex(16), startedAt: startedAt, finishedAt: now(), state: "finished",
                                               baselineVersion: champion.version, promotedVersion: nil, baselineMetrics: baselinePromotionMetrics,
                                               candidateMetrics: candidatePromotionMetrics, decision: "kept_champion",
                                               reason: "The candidate earned promotion but could not be saved: \(rematchErrorText(error))",
                                               playbookDiff: candidatePlaybookAdditions)
            try? champions.saveReport(report)
            return report
        }

        let report = MorningLevelUpReport(runId: CoreFS.hex(16), startedAt: startedAt, finishedAt: now(), state: "finished",
                                           baselineVersion: champion.version, promotedVersion: promoted.version,
                                           baselineMetrics: baselinePromotionMetrics, candidateMetrics: candidatePromotionMetrics,
                                           decision: "promoted", reason: promoted.promotedReason, playbookDiff: candidatePlaybookAdditions)
        try? champions.saveReport(report)
        return report
    }

    /// A regression: a task the baseline passed that the candidate failed.
    private func countRegressions(baseline: EvalMetrics, candidate: EvalMetrics) -> Int {
        let basePassed = Set(baseline.receipts.filter(\.passed).map(\.taskId))
        let candidateFailed = Set(candidate.receipts.filter { !$0.passed }.map(\.taskId))
        return basePassed.intersection(candidateFailed).count
    }
}
