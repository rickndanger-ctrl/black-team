import Foundation

// The "champion": the playbook additions and routing notes the overnight rematch has promoted so far,
// plus the full, immutable history of every version it has ever promoted. Stored under
// `<dataFolder>/evolution/`, private like the rest of Black Team's local state.

/// One task's result inside an evaluation run.
public struct TaskEvalReceipt: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var taskId: String
    public var taskTitle: String
    public var split: RematchSplit
    public var passed: Bool
    public var durationSec: Double
    public var candidateIndex: Int
    public var outputTail: String
    public var protectedFilesUntouched: Bool

    public init(id: String = UUID().uuidString, taskId: String, taskTitle: String, split: RematchSplit, passed: Bool, durationSec: Double,
                candidateIndex: Int, outputTail: String, protectedFilesUntouched: Bool) {
        self.id = id; self.taskId = taskId; self.taskTitle = taskTitle; self.split = split; self.passed = passed
        self.durationSec = durationSec; self.candidateIndex = candidateIndex; self.outputTail = outputTail
        self.protectedFilesUntouched = protectedFilesUntouched
    }
}

/// What one evaluation run (a champion or a candidate, over one split) measured.
public struct EvalMetrics: Codable, Equatable, Sendable {
    public var tasksAttempted: Int
    public var tasksPassed: Int
    public var passRate: Double
    public var medianDurationSec: Double
    public var regressions: Int
    public var receipts: [TaskEvalReceipt]

    public init(tasksAttempted: Int, tasksPassed: Int, passRate: Double, medianDurationSec: Double, regressions: Int, receipts: [TaskEvalReceipt]) {
        self.tasksAttempted = tasksAttempted; self.tasksPassed = tasksPassed; self.passRate = passRate
        self.medianDurationSec = medianDurationSec; self.regressions = regressions; self.receipts = receipts
    }

    public static let empty = EvalMetrics(tasksAttempted: 0, tasksPassed: 0, passRate: 0, medianDurationSec: 0, regressions: 0, receipts: [])
}

/// A promoted (or the starting) workspace playbook: what the agent gets told at the top of its system prompt.
public struct ChampionManifest: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var version: Int
    public var createdAt: Date
    public var parentVersion: Int?
    public var playbookAdditions: [String]
    public var routingNotes: String
    public var promotedReason: String
    public var metrics: EvalMetrics?

    public init(id: String, version: Int, createdAt: Date, parentVersion: Int?, playbookAdditions: [String], routingNotes: String,
                promotedReason: String, metrics: EvalMetrics?) {
        self.id = id; self.version = version; self.createdAt = createdAt; self.parentVersion = parentVersion
        self.playbookAdditions = playbookAdditions; self.routingNotes = routingNotes; self.promotedReason = promotedReason
        self.metrics = metrics
    }

    static func starter(now: Date) -> ChampionManifest {
        ChampionManifest(id: CoreFS.hex(16), version: 1, createdAt: now, parentVersion: nil, playbookAdditions: [],
                          routingNotes: "", promotedReason: "Starting champion.", metrics: nil)
    }
}

/// The overnight run's full report: what the baseline and the candidate measured, and what happened.
public struct MorningLevelUpReport: Codable, Equatable, Sendable {
    public var runId: String
    public var startedAt: Date
    public var finishedAt: Date
    public var state: String
    public var baselineVersion: Int
    public var promotedVersion: Int?
    public var baselineMetrics: EvalMetrics
    public var candidateMetrics: EvalMetrics?
    public var decision: String
    public var reason: String
    public var playbookDiff: [String]

    public init(runId: String, startedAt: Date, finishedAt: Date, state: String, baselineVersion: Int, promotedVersion: Int?,
                baselineMetrics: EvalMetrics, candidateMetrics: EvalMetrics?, decision: String, reason: String, playbookDiff: [String]) {
        self.runId = runId; self.startedAt = startedAt; self.finishedAt = finishedAt; self.state = state
        self.baselineVersion = baselineVersion; self.promotedVersion = promotedVersion
        self.baselineMetrics = baselineMetrics; self.candidateMetrics = candidateMetrics
        self.decision = decision; self.reason = reason; self.playbookDiff = playbookDiff
    }
}

/// Persists `champion.json` (the live champion), `history/v<N>.json` (every version ever promoted, immutable
/// once written) and `last-report.json` under `<dataFolder>/evolution/`.
public final class ChampionStore: @unchecked Sendable {
    public let dataFolder: String
    private static let lock = NSLock()
    private let now: @Sendable () -> Date

    public init(dataFolder: String, now: @escaping @Sendable () -> Date = { Date() }) { self.dataFolder = dataFolder; self.now = now }

    private var folder: String { dataFolder + "/evolution" }
    private var championFile: String { folder + "/champion.json" }
    private var historyFolder: String { folder + "/history" }
    private var reportFile: String { folder + "/last-report.json" }
    private func historyFile(_ version: Int) -> String { historyFolder + "/v\(version).json" }

    private func plainFile(_ path: String, limit: Int) -> Data? {
        let info = CoreFS.stat(path)
        guard info.error == 0, (info.mode & S_IFMT) == S_IFREG, info.size <= limit, !CoreFS.isSymlink(path) else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    /// The live champion; a fresh v1 starter is created and saved the first time this is asked.
    public func current() -> ChampionManifest {
        Self.lock.lock(); defer { Self.lock.unlock() }
        if let data = plainFile(championFile, limit: 4 * 1024 * 1024), let saved = try? JSONDecoder().decode(ChampionManifest.self, from: data) {
            return saved
        }
        let starter = ChampionManifest.starter(now: now())
        try? privateDirectory(folder)
        try? writeJSON(championFile, starter)
        try? privateDirectory(historyFolder)
        try? writeJSON(historyFile(starter.version), starter)
        return starter
    }

    /// Every version ever promoted (including the starter), oldest first.
    public func history() -> [ChampionManifest] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: historyFolder) else { return [] }
        var manifests: [ChampionManifest] = []
        for name in names where name.hasSuffix(".json") {
            guard let data = plainFile(historyFolder + "/" + name, limit: 4 * 1024 * 1024),
                  let manifest = try? JSONDecoder().decode(ChampionManifest.self, from: data) else { continue }
            manifests.append(manifest)
        }
        return manifests.sorted { $0.version < $1.version }
    }

    /// Atomically makes `manifest` the live champion and appends it to the immutable history.
    public func promote(_ manifest: ChampionManifest) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        try privateDirectory(folder)
        try privateDirectory(historyFolder)
        guard let data = plainFile(championFile, limit: 4 * 1024 * 1024),
              let current = try? JSONDecoder().decode(ChampionManifest.self, from: data),
              current.version == manifest.parentVersion else { throw BlackTeamError("Champion changed during the rematch.") }
        guard !FileManager.default.fileExists(atPath: historyFile(manifest.version)) else { throw BlackTeamError("Champion version already exists.") }
        try writeJSON(historyFile(manifest.version), manifest)
        try writeJSON(championFile, manifest)
    }

    /// Restores the champion to exactly the manifest once promoted as `version`; throws when it was never promoted.
    @discardableResult
    public func rollback(toVersion version: Int) throws -> ChampionManifest {
        Self.lock.lock()
        guard let data = plainFile(historyFile(version), limit: 4 * 1024 * 1024), let manifest = try? JSONDecoder().decode(ChampionManifest.self, from: data) else {
            Self.lock.unlock()
            throw BlackTeamError("Champion version \(version) was never promoted on this Mac.")
        }
        defer { Self.lock.unlock() }
        try privateDirectory(folder)
        try writeJSON(championFile, manifest)
        return manifest
    }

    public func saveReport(_ report: MorningLevelUpReport) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        try privateDirectory(folder)
        try writeJSON(reportFile, report)
    }

    public func latestReport() -> MorningLevelUpReport? {
        Self.lock.lock(); defer { Self.lock.unlock() }
        guard let data = plainFile(reportFile, limit: 16 * 1024 * 1024) else { return nil }
        return try? JSONDecoder().decode(MorningLevelUpReport.self, from: data)
    }
}
