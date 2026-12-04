import Foundation

// A captured failed (or deliberately bookmarked) agent task, saved locally so it can be replayed
// overnight against fresh playbook candidates. Nothing here ever leaves this Mac: text is sanitized
// of anything secret-shaped before it touches disk, the same way the rest of Black Team's local
// state (History, OrgStore) is private (0700 folders, 0600 files, atomic writes).

/// Which of the three rematch layers a captured task belongs to.
public enum RematchSplit: String, Codable, CaseIterable, Sendable {
    case dev, promotion, audit
}

/// One task worth replaying: the prompt that was given, where it ran, and how to tell a pass from a failure.
public struct CapturedTask: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var prompt: String
    public var workspacePath: String
    /// The git commit the task started from, when the workspace is a git repository; nil otherwise.
    public var baseCommit: String?
    public var verifyCommand: String
    public var split: RematchSplit
    public var taskFamily: String
    public var createdAt: Date
    public var failureReason: String?

    public init(id: String, title: String, prompt: String, workspacePath: String, baseCommit: String? = nil, verifyCommand: String,
                split: RematchSplit, taskFamily: String, createdAt: Date, failureReason: String? = nil) {
        self.id = id; self.title = title; self.prompt = prompt; self.workspacePath = workspacePath; self.baseCommit = baseCommit
        self.verifyCommand = verifyCommand; self.split = split; self.taskFamily = taskFamily; self.createdAt = createdAt
        self.failureReason = failureReason
    }
}

/// Persists captured tasks to `<dataFolder>/evolution/tasks.json`, private like every other store here.
public final class TraceCaptureStore: @unchecked Sendable {
    public let dataFolder: String
    private static let lock = NSLock()

    public init(dataFolder: String) { self.dataFolder = dataFolder }

    private var folder: String { dataFolder + "/evolution" }
    private var file: String { folder + "/tasks.json" }

    private struct TasksFile: Codable { var version = 1; var tasks: [CapturedTask] }

    private func plainFile(_ path: String, limit: Int) -> Data? {
        let info = CoreFS.stat(path)
        guard info.error == 0, (info.mode & S_IFMT) == S_IFREG, info.size <= limit, !CoreFS.isSymlink(path) else { return nil }
        return FileManager.default.contents(atPath: path)
    }

    private func readAll() -> [CapturedTask] {
        guard let data = plainFile(file, limit: 16 * 1024 * 1024), let saved = try? JSONDecoder().decode(TasksFile.self, from: data) else { return [] }
        var seen = Set<String>()
        return saved.tasks.filter { seen.insert($0.id).inserted }
    }

    private func writeAll(_ tasks: [CapturedTask]) throws {
        try privateDirectory(folder)
        try writeJSON(file, TasksFile(tasks: tasks))
    }

    /// Every captured task, or only those in one split.
    public func list(split: RematchSplit? = nil) -> [CapturedTask] {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let all = readAll()
        guard let split else { return all }
        return all.filter { $0.split == split }
    }

    /// Removes anything shaped like a secret before it is ever written to disk.
    public func sanitize(_ text: String) -> String {
        var out = redactSecrets(text)
        for pattern in [#"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----"#, #"\bghp_[A-Za-z0-9]{20,}"#,
                        #"(?i)api[_-]?key\s*=\s*\S+"#] {
            out = out.replacingOccurrences(of: pattern, with: "[redacted]", options: .regularExpression)
        }
        return out
    }

    /// Captures a task, auto-resolving the git HEAD of `workspacePath` when it is inside a repository.
    @discardableResult
    public func capture(title: String, prompt: String, workspacePath: String, verifyCommand: String, split: RematchSplit,
                         taskFamily: String, failureReason: String? = nil, now: Date = Date()) throws -> CapturedTask {
        let cleanTitle = JS.trim(title), cleanWorkspace = JS.trim(workspacePath)
        guard !cleanTitle.isEmpty, cleanTitle.count <= 160 else { throw BlackTeamError("Give this rematch task a short title.") }
        guard !cleanWorkspace.isEmpty else { throw BlackTeamError("A rematch task needs a workspace folder.") }
        let base = OrgGit.toplevel(cleanWorkspace) != nil ? OrgGit.head(cleanWorkspace) : nil
        let task = CapturedTask(id: CoreFS.hex(16), title: sanitize(String(cleanTitle.prefix(160))), prompt: sanitize(prompt),
                                 workspacePath: cleanWorkspace, baseCommit: base, verifyCommand: sanitize(verifyCommand),
                                 split: split, taskFamily: JS.trim(taskFamily).isEmpty ? "general" : sanitize(String(JS.trim(taskFamily).prefix(60))),
                                 createdAt: now, failureReason: failureReason.map { sanitize($0) })
        Self.lock.lock(); defer { Self.lock.unlock() }
        var tasks = readAll()
        tasks.append(task)
        try writeAll(tasks)
        return task
    }

    /// Removes a captured task; does nothing when it is not there.
    public func remove(id: String) throws {
        Self.lock.lock(); defer { Self.lock.unlock() }
        var tasks = readAll()
        tasks.removeAll { $0.id == id }
        try writeAll(tasks)
    }
}
