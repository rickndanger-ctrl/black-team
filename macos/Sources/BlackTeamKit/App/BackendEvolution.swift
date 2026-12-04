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

/// A bounded coding agent whose tools are restricted to the disposable workspace.
struct BackendCandidateSolver: CandidateSolver {
    let runtime: BackendRuntime
    let fetch: HTTPFetch
    let maxTurns: Int

    init(runtime: BackendRuntime, fetch: @escaping HTTPFetch, maxTurns: Int = 8) {
        self.runtime = runtime; self.fetch = fetch; self.maxTurns = max(1, min(8, maxTurns))
    }

    private static func schema(_ name: String, _ description: String, _ properties: [String: JSONValue], _ required: [String]) -> JSONValue {
        ["type": "function", "function": ["name": .string(name), "description": .string(description),
            "parameters": ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }), "additionalProperties": false]]]
    }
    private static let tools: [JSONValue] = {
        let path: JSONValue = ["type": "string", "description": "Workspace-relative path"]
        let text: JSONValue = ["type": "string"]
        return [schema("list_files", "List a workspace directory", ["path": path], []),
                schema("read_file", "Read a workspace file", ["path": path], ["path"]),
                schema("write_file", "Write a non-test file", ["path": path, "content": text], ["path", "content"]),
                schema("edit_file", "Replace one exact occurrence in a non-test file", ["path": path, "old_text": text, "new_text": text], ["path", "old_text", "new_text"]),
                schema("run_verify", "Run the task's verification command", [:], [])]
    }()

    func solve(task: CapturedTask, workspacePath: String, champion: ChampionManifest, candidateIndex: Int) async throws -> String {
        let deadline = Date().addingTimeInterval(180)
        let endpoint: String
        let headers: [String: String]
        do { endpoint = try localEndpoint(try await runtime.start()); headers = try await runtime.requestHeaders() }
        catch { throw BlackTeamError("No local model is running, so the overnight rematch has nothing to solve tasks with.") }
        let root = URL(fileURLWithPath: workspacePath, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let hint = candidateIndex == 0 ? "Find the smallest reliable fix." : "Try an alternative approach to the obvious fix."
        var messages: [JSONValue] = [
            ["role": "system", "content": "You are a coding agent in a disposable workspace. Use tools to inspect and edit files, then run_verify. Never change tests. Finish with a short summary."],
            ["role": "user", "content": .string("\(hint)\nTask: \(task.title)\n\(task.prompt)\nPlaybook: \(champion.playbookAdditions.joined(separator: " | "))")]
        ]
        for _ in 0..<maxTurns {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else { throw BlackTeamError("The rematch solver timed out.") }
            var request = URLRequest(url: URL(string: endpoint + "/chat/completions")!)
            request.httpMethod = "POST"; request.timeoutInterval = remaining
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            let body: JSONValue = ["model": "black-team-local", "temperature": .number(candidateIndex == 0 ? 0.2 : 0.55),
                                   "stream": false, "messages": .array(messages), "tools": .array(Self.tools)]
            request.httpBody = Data(body.text().utf8)
            let (data, response) = try await fetch(request)
            guard Date() < deadline else { throw BlackTeamError("The rematch solver timed out.") }
            guard (200..<300).contains(response.statusCode) else { throw BlackTeamError("The local model refused the rematch request (HTTP \(response.statusCode)).") }
            guard let message = try JSONValue.parse(data)["choices"]?[0]?["message"] else { throw BlackTeamError("The local model returned no usable reply for this task.") }
            let calls = message["tool_calls"]?.array ?? []
            if calls.isEmpty {
                guard let content = message["content"]?.string, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BlackTeamError("The local model returned no usable reply for this task.") }
                return content
            }
            messages.append(message)
            for call in calls.prefix(16) {
                guard Date() < deadline else { throw BlackTeamError("The rematch solver timed out.") }
                let id = call["id"]?.string ?? ""
                let name = call["function"]?["name"]?.string ?? ""
                let arguments = (try? JSONValue.parse(call["function"]?["arguments"]?.string ?? "")) ?? .null
                let result: String
                do { result = try perform(name, arguments, root: root, task: task, remaining: deadline.timeIntervalSinceNow) }
                catch { result = "Error: \(error.localizedDescription)" }
                messages.append(["role": "tool", "tool_call_id": .string(id), "content": .string(result)])
            }
            if calls.count > 16 { throw BlackTeamError("Too many tool calls in one response.") }
        }
        throw BlackTeamError("The rematch solver reached its turn limit.")
    }

    private func perform(_ name: String, _ args: JSONValue, root: URL, task: CapturedTask, remaining: TimeInterval) throws -> String {
        let fm = FileManager.default
        func field(_ key: String) throws -> String {
            guard let value = args[key]?.string else { throw BlackTeamError("Missing \(key).") }; return value
        }
        func jailed(_ path: String, writing: Bool = false) throws -> URL {
            guard !path.hasPrefix("/"), !path.contains("\0"), !path.split(separator: "/").contains("..") else { throw BlackTeamError("Path escapes the workspace.") }
            let parts = path.split(separator: "/").filter { $0 != "." }
            let relative = parts.joined(separator: "/")
            if writing && (relative.isEmpty || relative.range(of: #"(^|/)Tests/|Tests\.swift$|_test\.[^/]+$"#, options: .regularExpression) != nil) {
                throw BlackTeamError("Protected test files cannot be changed.")
            }
            var url = root
            for part in parts {
                url.appendPathComponent(String(part))
                if CoreFS.isSymlink(url.path) { throw BlackTeamError("Symbolic links are not allowed in workspace paths.") }
                let resolved = url.standardizedFileURL.resolvingSymlinksInPath().path
                guard resolved == root.path || resolved.hasPrefix(root.path + "/") else { throw BlackTeamError("Path escapes the workspace.") }
            }
            return url
        }
        switch name {
        case "list_files":
            let url = try jailed(args["path"]?.string ?? ".")
            return String(try fm.contentsOfDirectory(atPath: url.path).sorted().joined(separator: "\n").prefix(12000))
        case "read_file":
            return String(try String(contentsOf: jailed(field("path")), encoding: .utf8).prefix(12000))
        case "write_file":
            let url = try jailed(field("path"), writing: true)
            let content = try field("content")
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try content.write(to: url, atomically: true, encoding: .utf8)
            return "File written."
        case "edit_file":
            let url = try jailed(field("path"), writing: true)
            let old = try field("old_text"), new = try field("new_text")
            guard !old.isEmpty else { throw BlackTeamError("old_text must not be empty.") }
            let content = try String(contentsOf: url, encoding: .utf8)
            guard let range = content.range(of: old), content[range.upperBound...].range(of: old) == nil else { throw BlackTeamError("old_text must match exactly once.") }
            var updated = content; updated.replaceSubrange(range, with: new)
            try updated.write(to: url, atomically: true, encoding: .utf8)
            return "File edited."
        case "run_verify":
            var copyTask = task; copyTask.workspacePath = root.path; copyTask.baseCommit = nil
            let snapshot = try IsolatedWorkspace.make(for: copyTask); defer { snapshot.cleanup() }
            let result = DeterministicVerifier(timeout: max(0.1, min(60, remaining))).run(copyTask, in: snapshot)
            return "Exit code: \(result.exitCode); passed: \(result.passed); protected files untouched: \(result.protectedFilesUntouched)\n\(result.outputTail)"
        default: throw BlackTeamError("Unknown tool.")
        }
    }
}

/// Propose one lesson from actual failures, or use a safe fallback when the model cannot help.
func proposePlaybookLesson(report: MorningLevelUpReport?, champion: ChampionManifest, runtime: BackendRuntime, fetch: HTTPFetch) async -> String {
    let fallback = "Run the project's own verify command before declaring a task done."
    guard let report else { return fallback }
    let failures = (report.baselineMetrics.receipts + (report.candidateMetrics?.receipts ?? [])).filter { !$0.passed }
    guard !failures.isEmpty, await runtime.status().ready else { return fallback }
    do {
        let endpoint = try localEndpoint(try await runtime.start())
        var request = URLRequest(url: URL(string: endpoint + "/chat/completions")!)
        request.httpMethod = "POST"; request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in try await runtime.requestHeaders() { request.setValue(value, forHTTPHeaderField: key) }
        let receipts = failures.prefix(6).map { "\($0.taskTitle): \(String($0.outputTail.prefix(500)))" }.joined(separator: "\n")
        let body: JSONValue = ["model": "black-team-local", "temperature": 0.2, "stream": false, "messages": [
            ["role": "system", "content": "Distill one crisp, concrete, generalizable coding lesson from these failures. Return exactly one sentence, at most 180 characters."],
            ["role": "user", "content": .string(receipts)]]]
        request.httpBody = Data(body.text().utf8)
        let (data, response) = try await fetch(request)
        guard (200..<300).contains(response.statusCode), let raw = try JSONValue.parse(data)["choices"]?[0]?["message"]?["content"]?.string else { return fallback }
        let lesson = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lesson.isEmpty, lesson.count <= 180, !lesson.contains("\n"),
              lesson.filter({ ".!?".contains($0) }).count <= 1,
              !champion.playbookAdditions.contains(where: { $0.caseInsensitiveCompare(lesson) == .orderedSame }) else { return fallback }
        return lesson
    } catch { return fallback }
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
                                 candidatePlaybookAdditions: [await proposePlaybookLesson(report: champions.latestReport(), champion: champion, runtime: solverRuntime, fetch: solverFetch)],
                                 candidateRoutingNotes: champion.routingNotes,
                                 solverFor: { _ in BackendCandidateSolver(runtime: solverRuntime, fetch: solverFetch) })
    }

    public func rollbackChampion(toVersion version: Int) throws -> ChampionManifest {
        try evolutionChampions.rollback(toVersion: version)
    }
}
