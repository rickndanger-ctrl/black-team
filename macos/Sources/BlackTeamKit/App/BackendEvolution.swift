import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// "The Overnight Rematch": captures failed or bookmarked tasks, replays them in isolated workspaces
// against the current champion and candidate playbook mutations, and promotes a candidate only when
// it strictly beats the champion with zero regressions (Evolution/).

/// Everything the Agent Gym panel needs in one call.
public struct EvolutionSnapshot: Codable, Equatable, Sendable {
    public var champion: ChampionManifest
    public var history: [ChampionManifest]
    public var tasks: [CapturedTask]
    public var latestReport: MorningLevelUpReport?
    public var running: Bool

    public init(champion: ChampionManifest, history: [ChampionManifest], tasks: [CapturedTask], latestReport: MorningLevelUpReport?, running: Bool) {
        self.champion = champion; self.history = history; self.tasks = tasks; self.latestReport = latestReport; self.running = running
    }
}

/// Whether an overnight rematch is running right now; one at a time, like `TuneState`.
final class RematchState: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    var running: Bool { lock.lock(); defer { lock.unlock() }; return active }
    /// False when one is already running.
    func begin() -> Bool { lock.lock(); defer { lock.unlock() }; if active { return false }; active = true; return true }
    func end() { lock.lock(); active = false; lock.unlock() }
}

/// Solves a captured task by asking the active local model for a single focused patch/command/lesson,
/// run inside the given isolated workspace path. Reports "no local model running" when there is none.
struct BackendCandidateSolver: CandidateSolver {
    let runtime: BackendRuntime
    let fetch: HTTPFetch

    func solve(task: CapturedTask, workspacePath: String, champion: ChampionManifest, candidateIndex: Int) async throws -> String {
        let endpoint: String
        let headers: [String: String]
        do {
            endpoint = try await runtime.start()
            headers = try await runtime.requestHeaders()
        } catch {
            throw BlackTeamError("No local model is running, so the overnight rematch has nothing to solve tasks with.")
        }
        _ = try localEndpoint(endpoint)
        let playbook = champion.playbookAdditions.isEmpty ? "" : "\nLearned playbook so far:\n" + champion.playbookAdditions.map { "- \($0)" }.joined(separator: "\n")
        let instructions = """
        You are working inside the folder \(workspacePath). Solve this task by editing files and running the verify
        command yourself if you can, or by describing the exact shell commands and file edits to make.
        Reply with a short, concrete plan or patch — no chit-chat.\(playbook)

        Task: \(task.title)
        \(task.prompt)

        Verify with: \(task.verifyCommand)
        """
        var request = URLRequest(url: URL(string: endpoint + "/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let body: JSONValue = [
            "model": "black-team-local", "temperature": 0.2, "stream": false,
            "messages": [
                ["role": "system", "content": "You are a careful coding agent working inside one isolated workspace. Be concrete."],
                ["role": "user", "content": .string(instructions)],
            ],
        ]
        request.httpBody = Data(body.text().utf8)
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode) else { throw BlackTeamError("The local model refused the rematch request (HTTP \(response.statusCode)).") }
        guard let reply = try? JSONValue.parse(data), let content = reply["choices"]?[0]?["message"]?["content"]?.string, !content.isEmpty else {
            throw BlackTeamError("The local model returned no usable reply for this task.")
        }
        _ = content
        throw BlackTeamError("The local model returned advice, but this rematch solver cannot apply edits yet.")
    }
}

extension Backend {
    var evolutionTasks: TraceCaptureStore { TraceCaptureStore(dataFolder: dataFolder) }
    var evolutionChampions: ChampionStore { ChampionStore(dataFolder: dataFolder) }

    /// Everything the Agent Gym panel shows in one call.
    public func evolutionSnapshot() -> EvolutionSnapshot {
        let champions = evolutionChampions
        return EvolutionSnapshot(champion: champions.current(), history: champions.history(), tasks: evolutionTasks.list(),
                                  latestReport: champions.latestReport(), running: rematchState.running)
    }

    /// Bookmarks a task (typically a failed turn) for the overnight rematch.
    @discardableResult
    public func captureRematchTask(title: String, prompt: String, workspacePath: String, verifyCommand: String, split: RematchSplit,
                                    taskFamily: String = "general", failureReason: String? = nil) throws -> CapturedTask {
        try evolutionTasks.capture(title: title, prompt: prompt, workspacePath: workspacePath, verifyCommand: verifyCommand,
                                    split: split, taskFamily: taskFamily, failureReason: failureReason)
    }

    public func deleteRematchTask(id: String) throws { try evolutionTasks.remove(id: id) }

    /// Runs the full overnight rematch right now, synchronously from the caller's point of view (the UI runs it in a Task).
    public func runOvernightRematchNow() async throws -> MorningLevelUpReport {
        guard rematchState.begin() else { throw BlackTeamError("An overnight rematch is already running.") }
        defer { rematchState.end() }
        let champions = evolutionChampions
        let store = evolutionTasks
        let champion = champions.current()
        let runner = OvernightRematchRunner()
        let solverRuntime = runtime
        let solverFetch = fetch
        return await runner.run(store: store, champions: champions,
                                 candidatePlaybookAdditions: [playbookLessonFor(champion: champion)],
                                 candidateRoutingNotes: champion.routingNotes,
                                 solverFor: { _ in BackendCandidateSolver(runtime: solverRuntime, fetch: solverFetch) })
    }

    /// A short, generic lesson the candidate tries this run. A fuller implementation would ask the model
    /// to propose its own lesson from the receipts of the previous report; this keeps the gate meaningful
    /// (a real candidate manifest, really replayed) without inventing claims about what it learned.
    private func playbookLessonFor(champion: ChampionManifest) -> String {
        "Run the project's own verify command before declaring a task done."
    }

    public func rollbackChampion(toVersion version: Int) throws -> ChampionManifest {
        try evolutionChampions.rollback(toVersion: version)
    }
}
