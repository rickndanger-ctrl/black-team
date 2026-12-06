import Foundation

// Black Team Code tools. Small schemas, small results: on a local model every token read costs time.

public struct ApprovalRequest: Equatable, Sendable {
    public var command: String
    public var description: String
}

public struct TodoItem: Codable, Equatable, Sendable {
    public var text: String
    public var done: Bool
    public init(text: String, done: Bool) { self.text = text; self.done = done }
}

/// What one edit or write changed, kept so it can be shown and undone.
public struct ToolChange: Codable, Equatable, Sendable {
    public var id: String
    public var path: String
    public var created: Bool
    public var added: Int
    public var removed: Int
    public var diff: String
    public var json: JSONValue {
        ["id": .string(id), "path": .string(path), "created": .bool(created), "added": .number(Double(added)), "removed": .number(Double(removed)), "diff": .string(diff)]
    }
}

public struct ToolArtifact: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var size: Int
    public var sha256: String
    public var json: JSONValue {
        ["id": .string(id), "name": .string(name), "size": .number(Double(size)), "sha256": .string(sha256)]
    }
}

public struct ScheduleDraft: Codable, Equatable, Sendable {
    public var name: String
    public var message: String
    public var kind: String
    public var whenText: String
    public var when: ScheduleWhen
    public var permission: UnattendedPermission
    public var model: String?
    public var project: String?
    public static let scheduleDraftMarker = "__BT_SCHEDULE_DRAFT__:"

    public init(name: String, message: String, kind: String, whenText: String, when: ScheduleWhen, permission: UnattendedPermission, model: String? = nil, project: String? = nil) {
        self.name = name; self.message = message; self.kind = kind; self.whenText = whenText
        self.when = when; self.permission = permission; self.model = model; self.project = project
    }
    public static func extract(from text: String) -> ScheduleDraft? {
        guard let range = text.range(of: scheduleDraftMarker) else { return nil }
        let line = text[range.upperBound...].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        return try? JSONDecoder().decode(Self.self, from: Data(line.utf8))
    }
}

/// What one tool call returns: the text the model reads, a line for the work log, and any change or attachment.
public struct ToolResult: Equatable, Sendable {
    public var output: String
    public var log: String?
    public var error: Bool
    public var change: ToolChange?
    public var artifact: ToolArtifact?

    public init(output: String, log: String? = nil, error: Bool = false, change: ToolChange? = nil, artifact: ToolArtifact? = nil) {
        self.output = output; self.log = log; self.error = error; self.change = change; self.artifact = artifact
    }

    /// The same record as the JavaScript returns.
    public var json: JSONValue {
        var object: [String: JSONValue] = ["output": .string(output), "log": log.map { .string($0) } ?? .null]
        if error { object["error"] = .bool(true) }
        if let change { object["change"] = change.json }
        if let artifact { object["artifact"] = artifact.json }
        return .object(object)
    }
}

public struct UndoResult: Equatable, Sendable {
    public var path: String
    public var removed: Bool
}

public final class Tools: @unchecked Sendable {
    public typealias Ask = @Sendable (ApprovalRequest) async -> String

    // MARK: Constants

    public static let SECRET = JSPattern(#"(^|\/)(\.ssh|\.gnupg|\.aws|\.env(\..*)?|.*\.key|.*\.pem|id_[a-z0-9]+|credentials(\..*)?|auth\.json|\.netrc)(\/|\z)"#, caseInsensitive: true)
    // Commands that change the system, reach the network, or delete things wait for the user's approval.
    public static let RISKY = JSPattern(#"(^|[;&|`(\s])(sudo|su|rm|rmdir|mv|dd|mkfs|shred|truncate|chmod|chown|kill|pkill|killall|shutdown|reboot|systemctl|loginctl|crontab|curl|wget|ssh|scp|sftp|rsync|nc|ncat|telnet|tailscale|docker|podman|pacman|yay|apt|dnf|pip3?\s+(install|uninstall)|uv\s+(pip|tool|add)|npm\s+(i|install|uninstall|publish|exec)|npx|pnpm|yarn|git\s+(push|reset|clean|rebase|checkout\s+--|restore|stash\s+drop|branch\s+-D))(\s|\z)|(^|\s)(\/etc\/|\/usr\/|\/boot\/|\/var\/|~\/\.|\$HOME\/\.)|(^|[\s\/"'=])\.(config|local|ssh|gnupg|aws|kube|docker|pki|netrc|npmrc)(\/|\s|"|'|\z)"#)
    // With "skip routine approvals" on, a risky command still waits for the person when it deletes or wipes, uses admin
    // rights, powers the Mac down, reaches another computer, changes what runs on a timer, rewrites or publishes git
    // history, or pipes something into a shell or an interpreter.
    public static let ALWAYS_ASK = JSPattern(#"(^|[;&|`(\s"'])(sudo|su|rm|rmdir|dd|mkfs|shred|truncate|shutdown|reboot|crontab|launchctl|ssh|scp|sftp|rsync|nc|ncat|telnet|git\s+(push|reset|clean|rebase|checkout\s+--|restore|stash\s+drop|branch\s+-D))(\s|"|'|\z)|\s-delete(\s|\z)|\|\s*(sudo\s+)?(sh|bash|zsh|fish|python3?|node|perl|ruby|osascript)(\s|\z)"#)

    // Also kept behind a card: sending data out with curl or wget, running a package straight off the internet (npx),
    // starting or entering a container, and writing where macOS or the shell picks things up at login.
    static let ALWAYS_ASK_MORE = JSPattern(#"(^|[;&|`(\s"'])(curl|wget)\s([^|;&]*\s)?(-T|-d|-F|--data[\w-]*|--form[\w-]*|--upload-file|--post-data|--post-file|--body-data|--body-file)(\s|=|\z)|(^|[;&|`(\s"'])(npx|docker\s+(run|exec)|podman\s+(run|exec))(\s|\z)|LaunchAgents|LaunchDaemons|\.git\/hooks|\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|profile)(\s|"|'|;|\z)"#)

    // System and dot-folder paths (the path part of RISKY): a command that names one always asks.
    static let ASK_PATHS = JSPattern(#"(^|\s|"|'|=|<|>)(\/etc\/|\/usr\/|\/opt\/|\/boot\/|\/var\/|\/Library\/|~\/\.|\$HOME\/\.|~\/Library\/)|(^|[\s\/"'=])\.(config|local|ssh|gnupg|aws|kube|docker|pki|netrc|npmrc)(\/|\s|"|'|\z)"#)
    // Anything that talks to the network keeps its card: what a download does next cannot be judged from its text.
    static let FETCHER = JSPattern(#"(^|[;&|`(\s"'\/])(curl|wget|npm\s+exec|pnpm\s+dlx|yarn\s+dlx|bunx)(\s|\z)"#)

    /// True when this command keeps its approval card even with "skip routine approvals" on.
    public static func alwaysAsks(_ command: String) -> Bool {
        if ALWAYS_ASK.test(command) || ALWAYS_ASK_MORE.test(command) || ASK_PATHS.test(command) || FETCHER.test(command) { return true }
        return SECRET.test(command) || SECRET_WORD.test(command)
    }
    // A secret file named anywhere in a command (SECRET above is written for a single path, so it misses `cat .env`).
    static let SECRET_WORD = JSPattern(#"(^|[\s\/"'=<>])(\.ssh|\.gnupg|\.aws|\.netrc|\.env(\.[\w.-]+)?|id_(rsa|dsa|ecdsa|ed25519)[\w.-]*|[\w.-]+\.(key|pem)|credentials(\.[\w.-]+)?|auth\.json)(\s|\/|"|'|;|\z)"#, caseInsensitive: true)

    private static func param(_ properties: [String: JSONValue], _ required: [String] = []) -> JSONValue {
        .object(["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) })])
    }
    private static func entry(_ name: String, _ description: String, _ parameters: JSONValue) -> JSONValue {
        .object(["type": "function", "function": .object(["name": .string(name), "description": .string(description), "parameters": parameters])])
    }
    private static let schemaList: [JSONValue] = [
        entry("read", "Read lines of a text file, numbered. Search first; read only what you need.", param(["path": ["type": "string", "minLength": 1], "start": ["type": "integer", "description": "First line, from 1"], "lines": ["type": "integer", "description": "How many lines"]], ["path"])),
        entry("search", "Search file contents with a regular expression (ripgrep). Returns path:line:text.", param(["pattern": ["type": "string", "minLength": 1], "path": ["type": "string", "description": "File or folder; default workspace"], "glob": ["type": "string", "description": "e.g. *.py"]], ["pattern"])),
        entry("list", "List a folder.", param(["path": ["type": "string"]])),
        entry("edit", "Replace one exact piece of text in a file. `old` must match exactly once.", param(["path": ["type": "string", "minLength": 1], "old": ["type": "string", "minLength": 1], "new": ["type": "string"]], ["path", "old", "new"])),
        entry("write", "Create or overwrite a file in the workspace.", param(["path": ["type": "string", "minLength": 1], "content": ["type": "string", "maxLength": 400000]], ["path", "content"])),
        entry("run", "Run a shell command in the workspace. Output is shortened; pipe long output through tail.", param(["command": ["type": "string", "minLength": 1, "maxLength": 4000], "timeout": ["type": "integer", "description": "Seconds, default 120"]], ["command"])),
        entry("todo", "Replace your todo list. Keep it current: it survives when older tool output is trimmed.", param(["items": ["type": "array", "maxItems": 40, "items": ["type": "object", "properties": ["text": ["type": "string"], "done": ["type": "boolean"]], "required": ["text"]]]], ["items"])),
        entry("publish", "Attach a finished workspace file to the conversation so it can be downloaded on the phone.", param(["path": ["type": "string", "minLength": 1]], ["path"])),
        entry("map", "Ask the code map of the workspace which files and functions relate to a question. Returns names with paths and line numbers. Use it before reading many files. Code only.", param(["question": ["type": "string", "minLength": 1, "maxLength": 500], "refresh": ["type": "boolean", "description": "Rebuild the map first, after large changes"]], ["question"])),
        entry("schedule_task", "Propose a schedule for the user to confirm. Never creates it.", param([
            "name": ["type": "string"], "message": ["type": "string"],
            "kind": ["type": "string", "enum": ["chat", "agent", "personal", "rematch"]], "when": ["type": "string"],
            "permission": ["type": "string", "enum": ["read-only", "ask", "allow-in-project"]],
            "model": ["type": "string"], "project": ["type": "string"]
        ], ["name", "message", "kind", "when"])),
    ]
    /// The tool list sent to the model: a JSON array of `{type: "function", function: {name, description, parameters}}`.
    public static let SCHEMAS: JSONValue = .array(schemaList)

    // The in-harness browser (sandboxed to the Right Inspector Sidebar's own WKWebView, never the system) and native
    // desktop control. Offered separately from SCHEMAS/call so a model that only knows the file tools is unaffected.
    private static let browserReadOnlyActions = ["open", "read", "snapshot", "search", "open_many", "tabs", "close"]
    private static let browserAllActions = browserReadOnlyActions + ["click", "click_ref", "type", "fill_ref", "eval"]
    private static func browserParams(_ actions: [String]) -> [String: JSONValue] {
        ["action": ["type": "string", "enum": .array(actions.map { .string($0) })],
         "url": ["type": "string"], "selector": ["type": "string", "description": "CSS selector"], "text": ["type": "string"], "script": ["type": "string"],
         "tab_id": ["type": "string", "description": "Target tab, e.g. tab-1..tab-4; default tab-1"],
         "ref": ["type": "integer", "description": "The [N] element index from the last indexed snapshot, for click_ref / fill_ref"],
         "snapshot_id": ["type": "string", "description": "The Snapshot id from the last indexed snapshot; rejects a click_ref/fill_ref against a stale page"],
         "query": ["type": "string", "description": "Search text for the search action"],
         "urls": ["type": "array", "items": ["type": "string"], "description": "Up to 4 URLs to open concurrently, for open_many"],
         "submit": ["type": "boolean", "description": "For fill_ref: submit the form / send Enter after setting the value"]]
    }
    /// Every browser action, for a run that may change pages.
    public static let BROWSER_SCHEMA: JSONValue = entry("browser", "Drive the in-harness multi-tab Browser (up to 4 tabs): open a page, read an indexed snapshot of its text and interactive elements, click or fill an element by its [N] ref, search the web, open several URLs at once, or run script. Sandboxed to its own web views.",
        param(browserParams(browserAllActions), ["action"]))
    /// Read-only actions only: no click, click_ref, type, fill_ref, or eval. Offered instead of `BROWSER_SCHEMA` when the run must not change anything.
    public static let BROWSER_SCHEMA_READONLY: JSONValue = entry("browser", "Drive the in-harness multi-tab Browser (up to 4 tabs) read-only: open a page, read an indexed snapshot of its text and interactive elements, search the web, open several URLs at once, or list/close tabs. This run cannot click, type, or run script.",
        param(browserParams(browserReadOnlyActions), ["action"]))
    public static let COMPUTER_SCHEMA: JSONValue = entry("computer", "Control this Mac's screen, mouse and keyboard: list windows, open an app, take a screenshot, click, scroll, type or send a hotkey. Clicking, typing and hotkeys need Accessibility permission and the user's approval.",
        param(["action": ["type": "string", "enum": ["list_windows", "open_app", "screenshot", "click", "double_click", "right_click", "scroll", "type", "hotkey", "inspect_ui", "click_el", "type_el"]],
               "name": ["type": "string", "description": "App name, for open_app or inspect_ui"], "el_id": ["type": "string", "description": "Element ID from UI map"], "snapshot_id": ["type": "string", "description": "Required snapshot ID for element actions"], "expect": ["type": "string", "description": "Expected text after action"], "submit": ["type": "boolean"], "x": ["type": "number"], "y": ["type": "number"],
               "dx": ["type": "number", "description": "Scroll delta x"], "dy": ["type": "number", "description": "Scroll delta y"],
               "text": ["type": "string", "description": "Text to type"], "keys": ["type": "array", "items": ["type": "string"], "description": "e.g. [\"cmd\",\"c\"]"]], ["action"]))
    /// `browser` and `computer`, kept out of `SCHEMAS` so the existing tool list is unchanged for every model that does not ask for them.
    public static let DESKTOP_SCHEMAS: [JSONValue] = [BROWSER_SCHEMA, COMPUTER_SCHEMA]
    /// The actions of `computer` that touch the mouse or keyboard and so wait for the user's approval, like `run`.
    private static let computerRisky: Set<String> = ["click", "double_click", "right_click", "scroll", "type", "hotkey", "click_el", "type_el"]

    // MARK: State

    private let root: String, home: String, denied: [String]
    private let artifacts: String, undoDir: String, owner: String
    private let limit: @Sendable () -> Int
    private let ask: Ask
    private let signal: CancelSignal?
    private let useRtk: Bool
    private let graph: String, graphDir: String
    /// How a scheduled (unattended) run is held: nil is the usual interactive rule (only risky commands ask).
    private let unattended: UnattendedPermission?
    /// The person's "skip routine approvals" switch, read each time so turning it off takes effect on the next command.
    private let skipRoutine: @Sendable () -> Bool
    /// True when this run must not change pages: `browser` click/click_ref/type/fill_ref/eval are rejected at dispatch time, whatever schema the model was shown.
    private let browserReadOnly: Bool
    /// Guards overwrites of files this Tools instance has not read, and notices outside changes.
    private let enforceReadBeforeOverwrite: Bool
    /// Hides a repeated read of the same lines when the file has not changed in between.
    private let dedupRepeatedReads: Bool
    private let lock = NSLock()
    private var todoItems: [TodoItem] = []
    private var stale = false
    private var modified: Set<String> = []
    private var syntaxErrors: [String: String] = [:]
    /// sha256 of the full text this instance last read, edited or wrote at each path.
    private var fileStamps: [String: String] = [:]
    /// Keys of line ranges already shown in this context; one repeat is allowed per key.
    private var generationReads: Set<String> = []
    /// Consecutive failed `edit` attempts on each file, so a second failure can show context.
    private var editFailures: [String: Int] = [:]

    public var modifiedFiles: [String] { lock.lock(); defer { lock.unlock() }; return modified.sorted() }
    public var lastSyntaxError: [String: String] { lock.lock(); defer { lock.unlock() }; return syntaxErrors }
    private func checkModified(_ file: String) -> String {
        let diagnostic = SyntaxCheck.check(path: file)
        lock.lock(); modified.insert(file); syntaxErrors[file] = diagnostic; lock.unlock()
        return diagnostic.map { "\n[SYNTAX CHECK FAILED — fix before finishing]\n\($0)" } ?? ""
    }

    public var todo: [TodoItem] { lock.lock(); defer { lock.unlock() }; return todoItems }
    /// True once this conversation has changed files, so the next map question rebuilds the map.
    public var mapStale: Bool { lock.lock(); defer { lock.unlock() }; return stale }
    private func setStale(_ value: Bool) { lock.lock(); stale = value; lock.unlock() }

    /// Starts a new generation of reads, so the same line range is shown in full again.
    public func resetReadDedup() { lock.lock(); generationReads.removeAll(); lock.unlock() }

    /// Restores baselines for files already read, edited, or written in earlier turns of the same conversation.
    public func seedKnownPaths(fromLog entries: [String]) {
        for entry in entries {
            let rel: String?
            if entry.hasPrefix("read ") {
                rel = entry.dropFirst(5).split(separator: " ", maxSplits: 1).first.map(String.init)
            } else if entry.hasPrefix("edit ") || entry.hasPrefix("write ") {
                let rest = entry.hasPrefix("edit ") ? entry.dropFirst(5) : entry.dropFirst(6)
                rel = rest.components(separatedBy: " (").first
            } else {
                rel = nil
            }
            guard let rel, !rel.isEmpty, let resolved = try? resolve(.string(rel)), let current = try? PathUtil.readText(resolved) else { continue }
            lock.lock(); fileStamps[resolved] = sha256Hex(current); lock.unlock()
        }
    }

    /// The tools offered to the model. `map` is offered only when a graphify program and a folder for its maps were given.
    public var schemas: JSONValue {
        guard var all = Tools.SCHEMAS.array else { return .array([]) }
        // A read-only scheduled run is not even offered the tools that change things.
        if unattended != nil { all.removeAll { $0["function"]?["name"]?.string == "schedule_task" } }
        if unattended == .readOnly { all = all.filter { !Tools.changing.contains($0["function"]?["name"]?.string ?? "") } }
        if !graph.isEmpty && !graphDir.isEmpty { return .array(all) }
        return .array(all.filter { $0["function"]?["name"]?.string != "map" })
    }
    /// The tools that change files or run commands.
    static let changing: Set<String> = ["edit", "write", "run", "publish"]
    public var schemaList: [JSONValue] { schemas.array ?? [] }

    /// Finds an optional program (rtk, graphify) on PATH. Returns nil when it is not installed.
    public static func findProgram(_ name: String) -> String? { lookUpProgram(name) }

    /// graph: the graphify executable, when installed; its map of the workspace is kept under graphDir, not in the project.
    public init(workspace: String, artifacts: String, undoDir: String, home: String = NSHomeDirectory(), owner: String = "The user", deny: [String] = [], limit: @escaping @Sendable () -> Int = { 8000 }, ask: @escaping Ask = { _ in "deny" }, signal: CancelSignal? = nil, useRtk: Bool = true, graph: String = "", graphDir: String = "", unattended: UnattendedPermission? = nil, browserReadOnly: Bool = false, skipRoutineApprovals: @escaping @Sendable () -> Bool = { false }, enforceReadBeforeOverwrite: Bool = false, dedupRepeatedReads: Bool = false) throws {
        self.enforceReadBeforeOverwrite = enforceReadBeforeOverwrite
        self.dedupRepeatedReads = dedupRepeatedReads
        self.unattended = unattended
        // A scheduled run has nobody watching, so the switch never applies to it.
        let attended = unattended == nil
        self.skipRoutine = { attended && skipRoutineApprovals() }
        self.browserReadOnly = browserReadOnly
        guard let realRoot = PathUtil.realpath(workspace) else { throw BlackTeamError("ENOENT: no such file or directory: \(workspace)") }
        guard let realHome = PathUtil.realpath(home) else { throw BlackTeamError("ENOENT: no such file or directory: \(home)") }
        root = realRoot
        self.home = realHome
        // Black Team's own data (settings, conversations, memory vault) is not the model's to read as files.
        denied = deny.map { PathUtil.realpath($0) ?? PathUtil.resolve(FileManager.default.currentDirectoryPath, $0) }
        self.artifacts = artifacts; self.undoDir = undoDir; self.owner = owner; self.limit = limit; self.ask = ask
        self.signal = signal; self.useRtk = useRtk; self.graph = graph; self.graphDir = graphDir
    }

    private func relative(_ file: String) -> String {
        let value = PathUtil.relative(root, file)
        return value.isEmpty ? "." : value
    }
    private func inside(_ real: String, _ base: String) -> Bool { real == base || real.hasPrefix(base + "/") }

    // MARK: Paths

    /// Resolve a model-supplied path. Reads stay inside the home folder; writes stay inside the workspace.
    private func resolve(_ input: JSONValue?, write: Bool = false) throws -> String {
        guard let text = input?.string, !text.isEmpty, !text.contains("\0") else { throw fail("Give a file path.") }
        let expanded = text.hasPrefix("~/") ? PathUtil.join(home, String(text.dropFirst(2))) : text
        let target = PathUtil.resolve(root, expanded)
        var existing = target
        while !PathUtil.exists(existing) { existing = PathUtil.dirname(existing) }
        guard let realExisting = PathUtil.realpath(existing) else { throw posixFailure(ENOENT) }
        let real = PathUtil.join(realExisting, PathUtil.relative(existing, target))
        if !(inside(real, root) || (!write && inside(real, home))) {
            throw fail("\(write ? "You can write only inside the workspace" : "That path is outside the folders you can read"). Use a path relative to the workspace, such as notes.txt or src/app.js. Call list with no path to see the workspace.")
        }
        if Tools.SECRET.test(real) { throw fail("That file holds credentials and is off limits.") }
        if denied.contains(where: { inside(real, $0) }) { throw fail("That folder is Black Team\u{2019}s private data and is off limits. Use recall for memory.") }
        return real
    }

    // JavaScript's `Math.floor(x) || fallback`, with x as a tool argument.
    private func whole(_ value: JSONValue?, _ fallback: Int) -> Int {
        var number = Double.nan
        switch value {
        case .number(let n)?: number = n
        case .string(let s)?: number = s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0 : (Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) ?? .nan)
        case .bool(let b)?: number = b ? 1 : 0
        case .null?: number = 0
        default: break
        }
        guard !number.isNaN else { return fallback }
        let floored = floor(max(-1e12, min(1e12, number)))
        return floored == 0 ? fallback : Int(floored)
    }

    // MARK: Fuzzy typo recovery

    /// Case-insensitive + Levenshtein-distance filenames near `path`'s basename, from its own directory (or a
    /// shallow listing of `workspace` when that directory is missing). Used to turn a file-not-found into a
    /// "Did you mean" hint so a local model self-corrects a voice-dictation typo instead of looping.
    public static func fuzzyFileCandidates(for path: String, in workspace: String, limit: Int = 3) -> [String] {
        let wanted = PathUtil.basename(path)
        guard !wanted.isEmpty else { return [] }
        let dir = PathUtil.dirname(PathUtil.resolve(workspace, path))
        let searchDir = PathUtil.exists(dir) ? dir : workspace
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: searchDir) else { return [] }
        let wantedLower = wanted.lowercased()
        let scored = names.compactMap { name -> (String, Int)? in
            guard name != wanted else { return nil }
            let distance = levenshtein(wantedLower, name.lowercased())
            return distance <= 2 ? (name, distance) : nil
        }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 < $1.1 }
        return scored.prefix(limit).map(\.0)
    }

    /// Bounded edit distance between two short strings (filenames), case already normalized by the caller.
    private static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    private func typoHint(for path: String) -> String {
        let candidates = Tools.fuzzyFileCandidates(for: path, in: root)
        return candidates.isEmpty ? "" : "\nDid you mean: \(candidates.joined(separator: ", "))?"
    }

    // MARK: Undo

    /// Every edit keeps what the file held before, so the change can be shown and undone.
    private func recordChange(file: String, before: String?, after: String) async throws -> ToolChange {
        try FileManager.default.createDirectory(atPath: undoDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = randomHex(12), name = PathUtil.relative(root, file)
        let old = "\(undoDir)/\(id).before"
        try PathUtil.writeData(old, Data((before ?? "").utf8), mode: 0o600)
        var diff = ""
        let result = await capture("diff", ["-u", "--label", "a/\(name)", "--label", "b/\(name)", old, file], timeout: 3600, maxBuffer: 8 * 1024 * 1024)
        if result.status == 1 { diff = result.stdout }
        try? FileManager.default.removeItem(atPath: old)
        let body = diff.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("+++") && !$0.hasPrefix("---") }
        func text(_ value: String) -> String { JSONValue.string(value).text() }
        let record = "{\"root\":\(text(root)),\"file\":\(text(file)),\"existed\":\(before != nil),\"before\":\(text(before ?? "")),\"after\":\(text(sha256Hex(after)))}"
        try PathUtil.writeData("\(undoDir)/\(id).json", Data(record.utf8), mode: 0o600)
        let entries = ((try? FileManager.default.contentsOfDirectory(atPath: undoDir)) ?? []).filter { $0.hasSuffix(".json") }
        let kept = entries.map { (entry: $0, at: PathUtil.stat("\(undoDir)/\($0)")?.mtimeMs ?? 0) }.sorted { $0.at > $1.at }
        for stale in kept.dropFirst(300) { try? FileManager.default.removeItem(atPath: "\(undoDir)/\(stale.entry)") }
        let shown = JSString.length(diff) > 6000 ? "\(JSString.prefix(diff, 6000))\n\u{2026} the rest of this change is not shown \u{2026}" : diff
        return ToolChange(id: id, path: name, created: before == nil, added: body.filter { $0.hasPrefix("+") }.count, removed: body.filter { $0.hasPrefix("-") }.count, diff: shown)
    }

    /// Puts a file back as it was before one edit. Refuses when the file has changed again since, so a later edit is never lost.
    public static func undoChange(_ dir: String, _ id: String?) throws -> UndoResult {
        let gone = BlackTeamError("That change is no longer available.")
        guard let id, id.count == 24, id.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { throw gone }
        let record = "\(dir)/\(id).json"
        guard let data = try? PathUtil.readData(record), let saved = try? JSONValue.parse(data),
              let savedRoot = saved["root"]?.string, let savedFile = saved["file"]?.string,
              let existed = saved["existed"]?.bool, let after = saved["after"]?.string else { throw gone }
        let before = saved["before"]?.string ?? ""
        guard let root = PathUtil.realpath(savedRoot), let folder = PathUtil.realpath(PathUtil.dirname(savedFile)) else { throw BlackTeamError("That file is no longer inside its workspace.") }
        if folder != root && !folder.hasPrefix(root + "/") { throw BlackTeamError("That file is no longer inside its workspace.") }
        guard PathUtil.exists(savedFile), let current = try? PathUtil.readText(savedFile), sha256Hex(current) == after else {
            throw BlackTeamError("The file has changed since this edit, so it was not undone. Undo the later change first.")
        }
        if existed { try PathUtil.writeData(savedFile, Data(before.utf8), mode: 0o644) } else { try FileManager.default.removeItem(atPath: savedFile) }
        try? FileManager.default.removeItem(atPath: record)
        return UndoResult(path: PathUtil.relative(root, savedFile), removed: !existed)
    }

    // MARK: Text helpers

    public static func renderTodo(_ items: [TodoItem]) -> String {
        items.isEmpty ? "(empty)" : items.map { "[\($0.done ? "x" : " ")] \($0.text)" }.joined(separator: "\n")
    }

    /// Keeps the start and the end of a long text. Limits count UTF-16 units, as JavaScript does, and never cut a pair in two.
    public static func clip(_ text: String, _ limit: Int) -> String {
        let units = Array(text.utf16)
        if units.count <= limit { return text }
        let head = Int(floor(Double(limit) * 0.6)), tail = limit - head
        var headEnd = min(head, units.count)
        if headEnd > 0 && UTF16.isLeadSurrogate(units[headEnd - 1]) { headEnd -= 1 }
        var tailStart = units.count - tail
        if tailStart > 0 && tailStart < units.count && UTF16.isTrailSurrogate(units[tailStart]) && UTF16.isLeadSurrogate(units[tailStart - 1]) { tailStart += 1 }
        return "\(String(decoding: units[0..<headEnd], as: UTF16.self))\n\u{2026} \(units.count - limit) characters left out \u{2026}\n\(String(decoding: units[tailStart...], as: UTF16.self))"
    }

    private func atomicWrite(_ file: String, _ content: String) throws {
        let temporary = "\(file).\(randomHex(6)).tmp"
        let mode = PathUtil.exists(file) ? (PathUtil.stat(file)?.mode ?? 0o644) : 0o644
        do {
            try PathUtil.writeData(temporary, Data(content.utf8), mode: mode)
            if rename(temporary, file) != 0 { throw posixFailure(errno) }
        } catch {
            unlink(temporary)
            throw error
        }
    }

    // MARK: Tools

    private func read(_ args: [String: JSONValue]) throws -> ToolResult {
        let file = try resolve(args["path"])
        let info: FileStat
        do { info = try PathUtil.statThrowing(file) } catch {
            if isMissing(error) { throw fail("No such file or folder." + typoHint(for: args["path"]?.string ?? file)) }
            throw error
        }
        if !info.isFile { throw fail("Not a file. Use list for folders.") }
        if info.size > 5 * 1024 * 1024 { throw fail("File is over 5 MB. Use search, or run with head/tail.") }
        let fullText = try PathUtil.readText(file), sha = sha256Hex(fullText)
        var all = PathUtil.splitLines(fullText)
        if all.last == "" { all.removeLast() }
        lock.lock(); fileStamps[file] = sha; editFailures[file] = 0; lock.unlock()
        let from = max(1, whole(args["start"], 1)), count = max(1, min(whole(args["lines"], 200), 2000))
        if dedupRepeatedReads {
            let key = "\(file):\(from):\(count):\(sha)"
            lock.lock()
            let seen = generationReads.contains(key)
            if seen { generationReads.remove(key) } else { generationReads.insert(key) }
            lock.unlock()
            if seen {
                let last = min(all.count, from + count - 1)
                return ToolResult(output: "[Unchanged since earlier read in this context: \(relative(file)) lines \(from)-\(last) of \(all.count). Use the lines already shown above, or read a different line range.]", log: "read \(relative(file)) (unchanged)")
            }
        }
        var rows: [String] = []
        let budget = limit()
        var used = 0, last = from - 1
        var n = from
        while n <= min(all.count, from + count - 1) {
            let line = all[n - 1]
            let row = "\(n)|\(JSString.length(line) > 400 ? JSString.prefix(line, 400) + "\u{2026}" : line)"
            if used + JSString.length(row) + 1 > budget && !rows.isEmpty { break }
            rows.append(row); used += JSString.length(row) + 1; last = n
            n += 1
        }
        let more = last < all.count ? " Next: start=\(last + 1)." : ""
        return ToolResult(output: "\(rows.joined(separator: "\n"))\n(lines \(from)-\(last) of \(all.count).\(more))", log: "read \(relative(file)) \(from)-\(last) of \(all.count)")
    }

    private func search(_ args: [String: JSONValue]) async throws -> ToolResult {
        guard let pattern = args["pattern"]?.string, !pattern.isEmpty else { throw fail("Give a pattern.") }
        let target = try resolve(args["path"] ?? ".")
        let glob = args["glob"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let text = await grep(pattern, target, glob)
        // Search recurses, so every result is held to the same rules as read: no credential files, no private data.
        let lead = try! NSRegularExpression(pattern: #"^(.+?):\d+:"#)
        let allowed = { (row: String) -> Bool in
            guard let match = lead.firstMatch(in: row, range: NSRange(location: 0, length: row.utf16.count)), let range = Range(match.range(at: 1), in: row) else { return true }
            guard let real = PathUtil.realpath(PathUtil.resolve(self.root, String(row[range]))) else { return false }
            return !Tools.SECRET.test(real) && !self.denied.contains(where: { real == $0 || real.hasPrefix($0 + "/") })
        }
        let rows = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init).filter(allowed).map { $0.hasPrefix(root + "/") ? String($0.dropFirst(root.count + 1)) : $0 }
        var shown: [String] = []
        let budget = limit()
        var used = 0
        for row in rows {
            if used + JSString.length(row) + 1 > budget || shown.count >= 80 { break }
            shown.append(row); used += JSString.length(row) + 1
        }
        let note = rows.count > shown.count ? "\n(\(rows.count - shown.count) more matches. Narrow the pattern or path.)" : ""
        return ToolResult(output: shown.isEmpty ? "No matches." : shown.joined(separator: "\n") + note, log: "search \(JSONValue.string(pattern).text()) in \(relative(target)) \u{2192} \(rows.count) lines")
    }

    private func list(_ args: [String: JSONValue]) throws -> ToolResult {
        let dir = try resolve(args["path"] ?? ".")
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: dir) } catch {
            if isMissing(error) { throw posixFailure(ENOENT) }
            throw fail(PathUtil.exists(dir) ? "ENOTDIR: not a directory, scandir '\(dir)'" : error.localizedDescription)
        }
        let locale = Locale(identifier: "en")
        let entries = names.map { (name: $0, directory: PathUtil.stat("\(dir)/\($0)", follow: false)?.isDirectory ?? false) }.sorted { a, b in
            if a.directory != b.directory { return a.directory }
            return a.name.compare(b.name, options: [], range: nil, locale: locale) == .orderedAscending
        }
        let rows = entries.prefix(200).map { entry -> String in
            if entry.directory { return "\(entry.name)/" }
            let size = PathUtil.stat("\(dir)/\(entry.name)").map { String($0.size) } ?? "?"
            return "\(entry.name)  \(size) bytes"
        }
        return ToolResult(output: (rows.isEmpty ? "(empty)" : rows.joined(separator: "\n")) + (entries.count > 200 ? "\n(\(entries.count - 200) more)" : ""), log: "list \(relative(dir)) (\(entries.count))")
    }

    /// A scheduled run at the "ask" level asks before every change to a file; nil means go ahead.
    private func confirmChange(_ verb: String, _ file: String) async -> ToolResult? {
        guard unattended == .ask else { return nil }
        let choice = await ask(ApprovalRequest(command: "\(verb) \(relative(file))", description: "Change this file in your project?"))
        if choice == "once" { return nil }
        return ToolResult(output: "\(owner) declined this change. Do not retry it; continue another way or ask.", log: "\(verb) declined: \(relative(file))", error: true)
    }

    private func edit(_ args: [String: JSONValue]) async throws -> ToolResult {
        let file = try resolve(args["path"], write: true)
        if let declined = await confirmChange("edit", file) { return declined }
        guard let old = args["old"]?.string, !old.isEmpty, let next = args["new"]?.string else { throw fail("Give old and new text.") }
        let text: String
        do { text = try PathUtil.readText(file) } catch {
            if isMissing(error) { throw fail("No such file or folder." + typoHint(for: args["path"]?.string ?? file)) }
            throw error
        }
        // Tolerant match: exact text, then line endings, indentation and typographic characters.
        switch FuzzyEdit.match(in: text, old: old, new: next) {
        case .identical:
            throw fail("No changes made: `old` and `new` are identical.")
        case .ambiguous(let count, _):
            throw fail("`old` matches \(count) places. Include more surrounding text so it matches once.")
        case .none:
            let failures = lock.withLock { () -> Int in
                let nextCount = editFailures[file, default: 0] + 1
                editFailures[file] = nextCount
                return nextCount
            }
            let target = old.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
            func tokens(_ value: String) -> Set<String> { Set(value.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }) }
            let wanted = tokens(target)
            let fileLines = text.components(separatedBy: .newlines)
            let closest = fileLines.enumerated().compactMap { index, line -> (Int, String, Int)? in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { return nil }
                let overlap = wanted.intersection(tokens(trimmed)).count
                let prefix = zip(target.lowercased(), trimmed.lowercased()).prefix { $0 == $1 }.count
                let score = overlap * 10 + min(prefix, 30)
                return score > 0 ? (index + 1, trimmed, score) : nil
            }.sorted { $0.2 == $1.2 ? $0.0 < $1.0 : $0.2 > $1.2 }.prefix(3)
            let hints = closest.map { "  L\($0.0): \(String($0.1.prefix(180)))" }.joined(separator: "\n")
            var message = "`old` was not found. Read the lines again and copy them exactly."
            if !hints.isEmpty { message += "\nClosest lines in file:\n" + hints }
            // A second miss means copying lines is not working: show the whole neighbourhood now.
            if failures >= 2, let bestLine = closest.first?.0 {
                message += "\nContext around L\(bestLine):\n" + (max(1, bestLine - 6)...min(fileLines.count, bestLine + 6)).map { lineNo in
                    "\(lineNo)|\(fileLines[lineNo - 1].prefix(200))"
                }.joined(separator: "\n")
            }
            throw fail(message)
        case .unique(let match):
            let updated = text.replacingCharacters(in: match.range, with: match.replacement)
            try atomicWrite(file, updated)
            let change = try await recordChange(file: file, before: text, after: updated)
            let updatedSha = sha256Hex(updated)
            lock.withLock { fileStamps[file] = updatedSha; editFailures[file] = 0 }
            setStale(true)
            let delta = "+\(change.added) \u{2212}\(change.removed) lines"
            let matched = match.strategy == "exact" ? "" : ", matched \(match.strategy)"
            return ToolResult(output: "Edited \(relative(file)) (\(delta)\(matched))." + checkModified(file), log: "edit \(relative(file)) (\(delta))", change: change)
        }
    }

    private func write(_ args: [String: JSONValue]) async throws -> ToolResult {
        let file = try resolve(args["path"], write: true)
        if let declined = await confirmChange("write", file) { return declined }
        guard let content = args["content"]?.string else { throw fail("Give the file content.") }
        if JSString.length(content) > 400000 { throw fail("Content is too large for one write.") }
        try FileManager.default.createDirectory(atPath: PathUtil.dirname(file), withIntermediateDirectories: true)
        let existed = PathUtil.exists(file)
        let before = existed ? try PathUtil.readText(file) : nil
        if existed && enforceReadBeforeOverwrite {
            let current = try PathUtil.readText(file)
            if !current.isEmpty {
                let stamp = lock.withLock { fileStamps[file] }
                guard let stamp else { throw fail("Refused to overwrite existing file \(relative(file)) because you have not read it in this session. Read it first or use edit for targeted changes.") }
                if stamp != sha256Hex(current) { throw fail("File \(relative(file)) was modified on disk since you last read or edited it. Read it again before overwriting.") }
            }
        }
        try atomicWrite(file, content)
        let change = try await recordChange(file: file, before: before, after: content)
        let writtenSha = sha256Hex(content)
        lock.withLock { fileStamps[file] = writtenSha; editFailures[file] = 0 }
        setStale(true)
        let bytes = content.utf8.count
        return ToolResult(output: "\(existed ? "Overwrote" : "Created") \(relative(file)) (\(bytes) bytes)." + checkModified(file), log: "write \(relative(file)) (\(bytes) bytes)", change: change)
    }

    private func run(_ args: [String: JSONValue]) async throws -> ToolResult {
        guard let command = args["command"]?.string, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, JSString.length(command) <= 4000 else { throw fail("Give one shell command.") }
        // A scheduled run asks before every terminal command, whatever the command is. (Read-only never reaches here.)
        let alwaysAsk = unattended == .ask || unattended == .allowInProject
        let ownData = denied.contains(where: { command.contains(PathUtil.basename($0)) })
        // These always raise a card while the person's Bypass switch is off, whatever else the command looks like.
        let mustAsk = alwaysAsk || ownData || Tools.alwaysAsks(command)
        let risky = mustAsk || Tools.RISKY.test(command)
        // Bypass: the person is at the window and has switched every command card off. A scheduled run never gets here unasked.
        let unasked = risky && skipRoutine()
        if risky && !unasked {
            let choice = await ask(ApprovalRequest(command: command, description: "Run this command on your computer?"))
            if choice != "once" { return ToolResult(output: "\(owner) declined this command. Do not retry it; continue another way or ask.", log: "run declined: \(JSString.prefix(command, 100))", error: true) }
        }
        let actual = useRtk ? await rewrite(command) : command
        if signal?.isCancelled == true { throw fail("Stopped before the command ran.") }
        let seconds = max(1, min(whole(args["timeout"], 120), 600))
        let result = await execute(command: actual, seconds: seconds)
        let status = result.timedOut ? "timed out after \(seconds)s" : "exit \(result.code)"
        let trimmed = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastLine = JSString.prefix(trimmed.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? "", 120)
        return ToolResult(output: "\(status)\n\(Tools.clip(trimmed.isEmpty ? "(no output)" : trimmed, limit()))", log: "run\(unasked ? " (not asked)" : ""): \(JSString.prefix(command, 100)) \u{2192} \(status)\(lastLine.isEmpty ? "" : ": \(lastLine)")", error: result.timedOut || result.code != 0)
    }

    // The map is graphify's code graph of the workspace: built on first use, rebuilt after this
    // conversation edits files, after ten minutes, or on request. Queries stay within the result budget.
    private func map(_ args: [String: JSONValue]) async throws -> ToolResult {
        if graph.isEmpty || graphDir.isEmpty { throw fail("No code map tool is installed on this computer.") }
        guard let question = args["question"]?.string, !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, JSString.length(question) <= 500 else { throw fail("Ask one question about the code.") }
        let dir = "\(graphDir)/\(String(sha256Hex(root).prefix(16)))", file = "\(dir)/graphify-out/graph.json"
        var age = Double.infinity
        if let info = PathUtil.stat(file) { age = Date().timeIntervalSince1970 * 1000 - info.mtimeMs }
        var note = ""
        if args["refresh"]?.bool == true || mapStale || age > 10 * 60 * 1000 {
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let built = await execute(program: graph, args: ["extract", root, "--code-only", "--out", dir], seconds: 300)
            if built.timedOut || !PathUtil.exists(file) {
                throw fail("The code map could not be built\(built.timedOut ? " in five minutes" : ""): \(lastLine(built.text, 200))")
            }
            setStale(false)
            note = "Map \(age == .infinity ? "built" : "rebuilt"). "
        }
        let tokens = max(400, min(2000, Int(floor(Double(limit()) / 3.5 * 0.8))))
        let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = await execute(program: graph, args: ["query", trimmedQuestion, "--graph", file, "--budget", String(tokens)], seconds: 120)
        let text = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let errorLine = try! NSRegularExpression(pattern: "^error:", options: [.caseInsensitive, .anchorsMatchLines])
        if answer.timedOut || answer.code != 0 || errorLine.firstMatch(in: text, range: NSRange(location: 0, length: text.utf16.count)) != nil {
            throw fail("The code map could not answer: \(lastLine(text, 200))")
        }
        return ToolResult(output: note + Tools.clip(text, limit()), log: "map: \(JSString.prefix(trimmedQuestion, 80))")
    }

    private func lastLine(_ text: String, _ count: Int) -> String {
        let line = JSString.prefix(text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? "", count)
        return line.isEmpty ? "no output" : line
    }

    private func todo(_ args: [String: JSONValue]) throws -> ToolResult {
        guard let items = args["items"]?.array, items.count <= 40 else { throw fail("Give up to 40 items.") }
        func asText(_ value: JSONValue?) -> String {
            switch value {
            case .string(let s)?: return s
            case .number(let n)?: return n.rounded() == n && abs(n) < 1e15 ? String(Int64(n)) : String(n)
            case .bool(let b)?: return b ? "true" : "false"
            case .array(let list)?: return list.map { asText($0) }.joined(separator: ",")
            case .object?: return "[object Object]"
            default: return ""
            }
        }
        let next = items.map { TodoItem(text: JSString.prefix(asText($0["text"]), 200), done: $0["done"]?.bool == true) }.filter { !$0.text.isEmpty }
        lock.lock(); todoItems = next; lock.unlock()
        return ToolResult(output: Tools.renderTodo(next), log: nil)
    }

    private func publish(_ args: [String: JSONValue]) throws -> ToolResult {
        let file = try resolve(args["path"], write: true)
        let info = try PathUtil.statThrowing(file)
        if !info.isFile { throw fail("Publish a regular file; zip folders first.") }
        if info.size > 250 * 1024 * 1024 { throw fail("File exceeds the 250 MB limit.") }
        let id = randomHex(16)
        let dest = "\(artifacts)/\(id)"
        try FileManager.default.copyItem(atPath: file, toPath: dest)
        chmod(dest, 0o600)
        let name = PathUtil.basename(file)
        let artifact = ToolArtifact(id: id, name: name, size: Int(info.size), sha256: sha256Hex(try PathUtil.readData(dest)))
        return ToolResult(output: "Attached \(artifact.name) (\(artifact.size) bytes) to the conversation.", log: "publish \(relative(file))", artifact: artifact)
    }

    // MARK: Desktop (browser + computer)

    /// Runs `browser` or `computer`. Kept apart from `call` so the two have their own schemas and approval rule:
    /// every `browser` action and `computer`'s `list_windows`/`open_app`/`screenshot` run at once; the rest of
    /// `computer` (mouse/keyboard) asks first, the same way a risky shell command does.
    public func callDesktop(_ name: String, _ args: JSONValue? = nil) async -> ToolResult {
        if browserReadOnly, name == "computer" {
            return ToolResult(output: "Error: this run is read-only, so computer is not available.", log: "computer blocked (read-only)", error: true)
        }
        guard let schema = Tools.DESKTOP_SCHEMAS.first(where: { $0["function"]?["name"]?.string == name }) else {
            return ToolResult(output: "Unknown tool \(name). Tools: browser, computer.", log: nil, error: true)
        }
        if let problem = ToolArguments.refusal(name, args ?? [:], schema: schema) { return ToolResult(output: problem, log: nil, error: true) }
        let arguments = args?.object ?? [:]
        let action = arguments["action"]?.string ?? ""
        if name == "browser" { return await browserTool(action, arguments) }
        return await computerTool(action, arguments)
    }

    /// Actions that change a page or run arbitrary script; rejected outright when `browserReadOnly` is set, even if
    /// the model was somehow given a schema that still lists them (a mismatched cached schema, a hand-rolled call).
    private static let browserChanging: Set<String> = ["click", "click_ref", "type", "fill_ref", "eval"]

    private func browserTool(_ action: String, _ args: [String: JSONValue]) async -> ToolResult {
        if browserReadOnly, Tools.browserChanging.contains(action) {
            return ToolResult(output: "Error: this run is read-only, so browser \(action) is not available. Use open, read, snapshot, search, open_many, tabs, or close.", log: "browser \(action) blocked (read-only)", error: true)
        }
        let command = BrowserCommand(action: action, url: args["url"]?.string, selector: args["selector"]?.string, text: args["text"]?.string, script: args["script"]?.string,
                                      tabId: args["tab_id"]?.string, ref: args["ref"]?.int, snapshotId: args["snapshot_id"]?.string,
                                      query: args["query"]?.string, urls: args["urls"]?.array?.compactMap(\.string), submit: args["submit"]?.bool)
        do {
            let output = try await BrowserBridge.shared.run(command)
            return ToolResult(output: output, log: "browser \(action)")
        } catch {
            let message = (error as? BlackTeamError)?.message ?? error.localizedDescription
            return ToolResult(output: "Error: \(message)", log: "browser \(action) failed", error: true)
        }
    }

    private func computerTool(_ action: String, _ args: [String: JSONValue]) async -> ToolResult {
        var command = "computer \(action)"
        if action == "click_el" || action == "type_el" {
            guard let id = args["el_id"]?.string, let snapshot = args["snapshot_id"]?.string,
                  let label = DesktopAX.shared.label(id: id, snapshotId: snapshot) else {
                return ToolResult(output: "Error: provide a current snapshot_id and valid element ID; inspect again.", log: nil, error: true)
            }
            if action == "type_el", args["text"]?.string == nil { return ToolResult(output: "Give text to type.", log: nil, error: true) }
            command = "computer \(action) \(label)\nSnapshot: \(snapshot)" + (action == "type_el" ? "\nText: \(args["text"]?.string ?? "")\nSubmit: \(args["submit"]?.bool == true)" : "")
        }
        if Tools.computerRisky.contains(action) && !skipRoutine() {
            let choice = await ask(ApprovalRequest(command: command, description: "Let the model control this desktop element?"))
            guard choice == "once" else {
                return ToolResult(output: "\(owner) declined this. Do not retry it; continue another way or ask.", log: "computer \(action) declined", error: true)
            }
        }
        let x = args["x"]?.double ?? 0, y = args["y"]?.double ?? 0
        switch action {
        case "inspect_ui": return ToolResult(output: DesktopAX.shared.inspectUI(appName: args["name"]?.string), log: "computer inspect_ui")
        case "click_el": return ToolResult(output: await DesktopAX.shared.clickElement(elId: args["el_id"]?.string ?? "", snapshotId: args["snapshot_id"]?.string, expect: args["expect"]?.string), log: "computer click_el")
        case "type_el": return ToolResult(output: await DesktopAX.shared.typeElement(elId: args["el_id"]?.string ?? "", text: args["text"]?.string ?? "", submit: args["submit"]?.bool == true, snapshotId: args["snapshot_id"]?.string, expect: args["expect"]?.string), log: "computer type_el")
        case "list_windows": return ToolResult(output: ComputerUse.listWindows(), log: "computer list_windows")
        case "open_app":
            guard let appName = args["name"]?.string, !appName.isEmpty else { return ToolResult(output: "Give an app name.", log: nil, error: true) }
            return ToolResult(output: await ComputerUse.openApp(appName), log: "computer open_app \(appName)")
        case "screenshot": return ToolResult(output: ComputerUse.screenshot(), log: "computer screenshot")
        case "click": return ToolResult(output: ComputerUse.click(x: x, y: y), log: "computer click")
        case "double_click": return ToolResult(output: ComputerUse.doubleClick(x: x, y: y), log: "computer double_click")
        case "right_click": return ToolResult(output: ComputerUse.rightClick(x: x, y: y), log: "computer right_click")
        case "scroll": return ToolResult(output: ComputerUse.scroll(deltaX: args["dx"]?.double ?? 0, deltaY: args["dy"]?.double ?? 0), log: "computer scroll")
        case "type":
            guard let text = args["text"]?.string else { return ToolResult(output: "Give text to type.", log: nil, error: true) }
            return ToolResult(output: ComputerUse.type(text), log: "computer type")
        case "hotkey":
            guard let keys = args["keys"]?.array?.compactMap(\.string), !keys.isEmpty else { return ToolResult(output: "Give a list of keys.", log: nil, error: true) }
            return ToolResult(output: ComputerUse.hotkey(keys), log: "computer hotkey \(keys.joined(separator: "+"))")
        default: return ToolResult(output: "Unknown computer action \(action).", log: nil, error: true)
        }
    }

    // MARK: Processes

    // ripgrep when it is installed; plain grep otherwise, so search works on any system.
    private func grep(_ pattern: String, _ target: String, _ glob: String?) async -> String {
        func run(_ command: String, _ args: [String]) async -> (missing: Bool, text: String) {
            let result = await capture(command, args, cwd: root, timeout: 20, maxBuffer: 4 * 1024 * 1024)
            if result.missing { return (true, "") }
            let text = result.failed && result.status != 1 && result.stdout.isEmpty
                ? "search failed: \(JSString.prefix(result.stderr.isEmpty ? "Command failed: \(command)" : result.stderr, 300))"
                : result.stdout
            return (false, text)
        }
        let rg = ["-n", "-H", "--no-heading", "--color", "never", "--max-columns", "240", "--max-columns-preview", "-m", "20", "--sort", "path"] + (glob.map { ["-g", $0] } ?? []) + ["-e", pattern, "--", target]
        let plain = ["-rnIEH", "-m", "20", "--exclude-dir=.git", "--exclude-dir=node_modules"] + (glob.map { ["--include=\($0)"] } ?? []) + ["-e", pattern, "--", target]
        let first = await run("rg", rg)
        if !first.missing { return first.text }
        let fallback = await run("grep", plain)
        if fallback.missing { return "search failed: install ripgrep or grep." }
        return fallback.text.split(separator: "\n", omittingEmptySubsequences: false).map { JSString.prefix(String($0), 300) }.joined(separator: "\n")
    }

    // RTK shortens noisy command output. It is optional and fails open.
    private func rewrite(_ command: String) async -> String {
        let result = await capture("rtk", ["rewrite", command], timeout: 2, maxBuffer: 1024 * 1024)
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.missing, result.status == 0 || result.status == 3, !out.isEmpty { return out }
        return command
    }

    private struct Execution { var code: Int32; var text: String; var timedOut: Bool }

    private func environment() -> [String: String] {
        var env: [String: String] = [:]
        let fixed: Set<String> = ["PATH", "HOME", "USER", "LANG", "TERM", "TMPDIR"]
        for (key, value) in currentEnvironment() {
            let locale = key.hasPrefix("LC_") && key.count > 3 && key.dropFirst(3).allSatisfy { ($0 >= "A" && $0 <= "Z") || $0 == "_" }
            if fixed.contains(key) || locale { env[key] = value }
        }
        env["TERM"] = "dumb"; env["NO_COLOR"] = "1"
        return env
    }

    // A shell command, or a program run without a shell, with the same bounded environment and the same stop handling.
    private func execute(command: String, seconds: Int) async -> Execution {
        await launch(executable: "/bin/bash", arguments: ["-c", command], seconds: seconds)
    }
    private func execute(program: String, args: [String], seconds: Int) async -> Execution {
        guard let found = lookUpProgram(program) else { return Execution(code: 127, text: "spawn \(program) ENOENT", timedOut: false) }
        return await launch(executable: found, arguments: args, seconds: seconds)
    }
    private func launch(executable: String, arguments: [String], seconds: Int) async -> Execution {
        let job = ExecJob(executable: executable, arguments: arguments, cwd: root, env: environment(), seconds: Double(seconds), signal: signal)
        let result = await job.run()
        return Execution(code: result.code ?? 1, text: String(decoding: result.combined, as: UTF8.self), timedOut: result.timedOut)
    }

    // MARK: Calling

    /// Runs one tool call by name. Failures come back as a result the model can read, never as a thrown error.
    public func call(_ name: String, _ args: JSONValue? = nil) async -> ToolResult {
        let names = ["schedule_task", "read", "search", "list", "edit", "write", "run", "map", "todo", "publish"]
        guard names.contains(name) else { return ToolResult(output: "Unknown tool \(name). Tools: \(names.joined(separator: ", ")).", log: nil, error: true) }
        if (unattended == .readOnly && Tools.changing.contains(name)) || (unattended != nil && name == "schedule_task") {
            return ToolResult(output: "Error: this scheduled task is read-only. It can read and search, but it cannot change files or run commands.", log: nil, error: true)
        }
        // The arguments are checked against the tool's own schema first; a mismatch goes back to the model as the answer.
        if let problem = Tools.argumentProblem(name, args ?? [:]) { return ToolResult(output: problem, log: nil, error: true) }
        let arguments = args?.object ?? [:]
        do {
            switch name {
            case "schedule_task":
                let words = arguments["when"]?.string ?? ""
                let when = try ScheduleWhen.parse(words)
                try when.validate()
                guard let permission = UnattendedPermission(rawValue: arguments["permission"]?.string ?? "ask") else { throw BlackTeamError("Choose a valid permission.") }
                let name = (arguments["name"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let kind = arguments["kind"]?.string ?? ""
                var message = (arguments["message"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if kind == "rematch" && message.isEmpty { message = "Overnight Rematch" }
                let model = arguments["model"]?.string.flatMap { $0.isEmpty ? nil : $0 }
                let project = arguments["project"]?.string.flatMap { $0.isEmpty ? nil : $0 }
                try ScheduleStore.validate(Schedule(name: name, project: project, kind: kind, message: message, model: model, when: when, permission: permission))
                let draft = ScheduleDraft(name: name, message: message, kind: kind, whenText: words, when: when, permission: permission, model: model, project: project)
                let json = String(decoding: try JSONEncoder().encode(draft), as: UTF8.self)
                return ToolResult(output: "Proposed \(name), \(when.describe()). Click Create Schedule on the confirmation card.\n" + ScheduleDraft.scheduleDraftMarker + json, log: nil)
            case "read": return try read(arguments)
            case "search": return try await search(arguments)
            case "list": return try list(arguments)
            case "edit": return try await edit(arguments)
            case "write": return try await write(arguments)
            case "run": return try await run(arguments)
            case "map": return try await map(arguments)
            case "todo": return try todo(arguments)
            default: return try publish(arguments)
            }
        } catch {
            let message: String
            if isMissing(error) { message = "No such file or folder. Paths are relative to the workspace; call list with no path to see what is there." }
            else if let failure = error as? ToolFailure { message = failure.message }
            else if let known = error as? BlackTeamError { message = known.message }
            else { message = error.localizedDescription }
            return ToolResult(output: "Error: \(message)", log: nil, error: true)
        }
    }
}
