import XCTest
@testable import BlackTeamKit

/// Guard rails for the lean harness launches (see Presets.swift).
///
/// 1. `testEveryPresetKeepsItsLeanOptions` (always runs, no harness needed): each preset still carries the
///    options that keep the person's instruction files, memory, plugins, skills, MCP servers, web search and
///    telemetry out of the first request.
/// 2. `testFirstRequestStaysWithinBudget` (opt-in): starts each installed harness against a stand-in model
///    server on 127.0.0.1, in a throwaway home, sends "hi", and fails if the largest model request it sends
///    is bigger than that preset's budget. Run it with:
///        BLACK_TEAM_HARNESS_BUDGET=1 swift test --filter PresetGuard
final class PresetGuardTests: XCTestCase {
    private let dir = "/tmp/black-team-guard/harness"
    private func built(_ id: String) throws -> PresetBuild {
        let found = try XCTUnwrap(preset(id), "no preset \(id)")
        return found.build(PresetValues(endpoint: "http://127.0.0.1:9/v1", model: "m", key: "k", context: 32768, name: "M", dir: dir))
    }

    /// Every preset must have a lean check here: a new preset fails until one is added.
    private lazy var leanChecks: [String: (PresetBuild) throws -> Void] = [
        "claude": { b in
            XCTAssertTrue(b.args.contains("--strict-mcp-config"), "claude lost --strict-mcp-config")
            XCTAssertFalse(b.args.contains("--mcp-config"), "claude: --strict-mcp-config must come without an --mcp-config")
            let tools = try XCTUnwrap(b.args.firstIndex(of: "--tools"), "claude lost --tools")
            XCTAssertEqual(b.args[safe: tools + 1], "Bash,Edit,Read,Write", "claude must keep only the core tools")
            XCTAssertNotEqual(b.args.last, "Bash,Edit,Read,Write", "--tools takes several values: it must not be the last option")
            XCTAssertEqual(b.env["CLAUDE_CONFIG_DIR"], self.dir, "claude must use its own config folder, not ~/.claude")
            XCTAssertTrue(b.usesDir)
            XCTAssertEqual(b.seedFiles.first { $0.name == ".claude.json" }?.content["hasCompletedOnboarding"], true)
            // The project's own CLAUDE.md must still load.
            XCTAssertFalse(b.args.contains("--bare"), "claude: --bare drops the project's CLAUDE.md")
            XCTAssertNil(b.env["CLAUDE_CODE_DISABLE_CLAUDE_MDS"], "claude: this drops the project's CLAUDE.md")
            for name in ["CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL",
                         "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] {
                XCTAssertEqual(b.env[name], "1", "claude lost \(name)=1")
            }
            XCTAssertEqual(b.env["ENABLE_CLAUDEAI_MCP_SERVERS"], "false", "claude lost ENABLE_CLAUDEAI_MCP_SERVERS=false")
        },
        "codex": { b in
            XCTAssertEqual(b.env["CODEX_HOME"], self.dir, "codex must use its own home folder, not ~/.codex")
            XCTAssertTrue(b.usesDir)
            XCTAssertEqual(Set(stride(from: 0, to: b.args.count, by: 2).map { b.args[$0] }), ["-c"], "codex args must be -c pairs")
            let pairs = Set(stride(from: 1, to: b.args.count, by: 2).map { b.args[$0] })
            XCTAssertFalse(pairs.contains { $0.hasPrefix("project_doc_max_bytes") }, "codex: the project's AGENTS.md must still load")
            for pair in ["web_search=\"disabled\"", "skills.include_instructions=false", "skills.bundled.enabled=false",
                         "features.plugins=false", "features.apps=false", "features.multi_agent=false", "features.goals=false",
                         "features.memories=false", "features.hooks=false", "features.view_image=false",
                         "analytics.enabled=false", "feedback.enabled=false", "check_for_update_on_startup=false", "tui.auto_recap=false"] {
                XCTAssertTrue(pairs.contains(pair), "codex lost -c \(pair)")
            }
        },
        "pi": { b in
            for flag in ["--no-skills", "--no-extensions", "--no-prompt-templates"] {
                XCTAssertTrue(b.args.contains(flag), "pi lost \(flag)")
            }
            // Pi's own AGENTS.md lives in PI_CODING_AGENT_DIR; the project's must still load.
            XCTAssertFalse(b.args.contains("--no-context-files"), "pi: --no-context-files drops the project's AGENTS.md")
            XCTAssertEqual(b.env["PI_CODING_AGENT_DIR"], self.dir, "pi must use its own folder")
            XCTAssertEqual(b.env["PI_OFFLINE"], "1")
            XCTAssertNil(b.env["PI_TELEMETRY"], "pi 1.8 has no PI_TELEMETRY; only documented options")
        },
        "opencode": { b in
            for name in ["OPENCODE_PURE", "OPENCODE_DISABLE_CLAUDE_CODE", "OPENCODE_DISABLE_EXTERNAL_SKILLS",
                         "OPENCODE_DISABLE_AUTOUPDATE", "OPENCODE_DISABLE_MODELS_FETCH", "OPENCODE_DISABLE_LSP_DOWNLOAD", "OPENCODE_DISABLE_DEFAULT_PLUGINS"] {
                XCTAssertEqual(b.env[name], "1", "opencode lost \(name)=1")
            }
            let config = try JSONValue.parse(XCTUnwrap(b.env["OPENCODE_CONFIG_CONTENT"], "opencode config missing"))
            for tool in ["webfetch", "websearch", "skill", "task", "todowrite", "question"] {
                XCTAssertEqual(config["tools"]?[tool], false, "opencode tool \(tool) must be off")
            }
            XCTAssertEqual(config["enabled_providers"], ["black-team"])
            XCTAssertEqual(config["autoupdate"], false); XCTAssertEqual(config["share"], "disabled")
            XCTAssertNil(b.env["OPENCODE_DISABLE_PROJECT_CONFIG"], "opencode: this drops the project's AGENTS.md")
            XCTAssertEqual(b.configHomeWithout, "opencode", "opencode must get a config home without the person's opencode folder")
        },
        "dsh": { b in
            XCTAssertEqual(b.env["DSH_HOME"], self.dir, "dsh must use its own home folder")
            let patch = try XCTUnwrap(b.files.first { $0.name == "black-team.patch.json" }?.content.array, "dsh patch missing")
            let disabled = Set(patch.filter { $0["disabled"] == true }.compactMap { $0["id"]?.string })
            for id in ["web-search-deepseek", "session-telemetry-otel", "session-title-llm", "llm-deepseek", "llm-deepseek-account"] {
                XCTAssertTrue(disabled.contains(id), "dsh patch must disable \(id)")
            }
            XCTAssertEqual(patch.first { $0["id"] == "agent-presets" }?["config"]?["default"], "minimal", "dsh must use the minimal agent preset")
        },
        "aider": { b in
            let mapTokens = try XCTUnwrap(b.args.firstIndex(of: "--map-tokens"), "aider lost --map-tokens")
            XCTAssertEqual(b.args[safe: mapTokens + 1], "0", "aider repo map must stay off")
            for flag in ["--no-detect-urls", "--disable-playwright", "--no-analytics", "--no-check-update", "--no-show-release-notes"] {
                XCTAssertTrue(b.args.contains(flag), "aider lost \(flag)")
            }
            let timeout = try XCTUnwrap(b.args.firstIndex(of: "--timeout"), "aider lost --timeout")
            XCTAssertEqual(b.args[safe: timeout + 1], "21600")
            // A --config file is merged with ~/.aider.conf.yml, not used in its place: don't pretend otherwise.
            XCTAssertFalse(b.args.contains("--config"))
        },
    ]

    func testEveryPresetKeepsItsLeanOptions() throws {
        XCTAssertEqual(Set(PRESETS.map(\.id)), Set(leanChecks.keys), "add a lean check for every preset")
        for item in PRESETS {
            guard let check = leanChecks[item.id] else { continue }
            try check(try built(item.id))
        }
    }

    /// OpenCode's config home leaves the person's opencode folder out and links everything else back,
    /// so git and gh started from the harness keep their settings; links follow the real folder on each launch.
    func testOpenCodeConfigHomeLeavesOnlyItsOwnFolderOut() throws {
        let root = makeTemporaryFolder(self)
        let real = root + "/config", state = root + "/state", fm = FileManager.default
        for folder in ["opencode", "git", "gh"] { try fm.createDirectory(atPath: real + "/" + folder, withIntermediateDirectories: true) }
        try "x".write(toFile: real + "/opencode/AGENTS.md", atomically: true, encoding: .utf8)
        let values = PresetValues(endpoint: "http://127.0.0.1:9/v1", model: "m", key: "k", context: 32768, name: "M")
        let home = try XCTUnwrap(applyPreset("opencode", values, stateDir: state, configHome: real).env["XDG_CONFIG_HOME"])
        XCTAssertEqual(home, state + "/harnesses/opencode/config-home")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: home + "/git"), real + "/git")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: home + "/gh"), real + "/gh")
        XCTAssertFalse(fm.fileExists(atPath: home + "/opencode/AGENTS.md"), "the person's opencode folder must not be reachable")

        // Next launch: a removed entry's link goes, a new one appears, the harness's own folder is kept.
        try fm.removeItem(atPath: real + "/gh")
        try fm.createDirectory(atPath: real + "/helix", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: home + "/opencode", withIntermediateDirectories: true)
        _ = try applyPreset("opencode", values, stateDir: state, configHome: real)
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: home + "/gh"))
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: home + "/helix"), real + "/helix")
        XCTAssertTrue(fm.fileExists(atPath: home + "/opencode"))
        XCTAssertNil(try? fm.destinationOfSymbolicLink(atPath: home + "/opencode"))
    }

    /// Claude Code's settings file is written once: it keeps the folder-trust answers there.
    func testClaudeSettingsAreWrittenOnceAndKept() throws {
        let state = makeTemporaryFolder(self)
        let values = PresetValues(endpoint: "http://127.0.0.1:9/v1", model: "m", key: "k", context: 32768, name: "M")
        let env = try applyPreset("claude", values, stateDir: state, configHome: state + "/none").env
        let file = try XCTUnwrap(env["CLAUDE_CONFIG_DIR"]) + "/.claude.json"
        XCTAssertEqual(try JSONValue.parse(String(contentsOfFile: file, encoding: .utf8))["hasCompletedOnboarding"], true)
        try #"{"hasCompletedOnboarding": true, "projects": {"/w": {"hasTrustDialogAccepted": true}}}"#
            .write(toFile: file, atomically: true, encoding: .utf8)
        _ = try applyPreset("claude", values, stateDir: state, configHome: state + "/none")
        XCTAssertTrue(try String(contentsOfFile: file, encoding: .utf8).contains("hasTrustDialogAccepted"))
    }

    // MARK: - First-request budget

    /// Largest model request body, in bytes, a preset may send for "hi": about 1.5x the size measured
    /// after the lean change (tokens from the model's tokenizer, bytes from the captured body).
    /// nil: not measured yet; the test reports the size and skips.
    static let budgets: [String: Int?] = [
        "claude": 33_000,    // measured 22,007 B with the project's CLAUDE.md kept (6,110 B under --bare, which dropped it)
        "codex": 56_000,     // measured 37,518 B with the project's AGENTS.md (37,367 B, 8,683 tokens without)
        "opencode": 36_600,  // measured 22,207 B with the project's AGENTS.md (24,393 B, 5,562 tokens before)
        // Measured about 1,461 tokens (6,654 B) with a hand-made approximation of the "minimal" agent preset.
        // The run here can only use the headless profile, which ignores that preset (32,352 B, 25 tools), so it is not judged.
        "dsh": nil,
        "pi": 8_400,         // measured 5,619 B (1.8.0, -p), 6,255 B before
        "aider": 4_800,      // measured 3,205 B (0.86.2), 4,045 B before
    ]

    static let projectMarker = "PROJECT_RULES_MARKER", personalMarker = "PERSONAL_RULES_MARKER"
    /// Harnesses that read a project's AGENTS.md or CLAUDE.md on their own (Aider reads none unless told).
    static let readsRules: Set<String> = ["claude", "codex", "opencode", "pi"]

    func testBudgetsCoverEveryPreset() {
        XCTAssertEqual(Set(PRESETS.map(\.id)), Set(Self.budgets.keys))
    }

    // Needs the stand-in server in HarnessCapture.swift, which uses Darwin sockets: Mac only.
    #if canImport(Darwin)
    func testFirstRequestStaysWithinBudget() throws {
        guard ProcessInfo.processInfo.environment["BLACK_TEAM_HARNESS_BUDGET"] == "1" else {
            throw XCTSkip("Starts real harnesses: set BLACK_TEAM_HARNESS_BUDGET=1 to run.")
        }
        var ran: [String] = []
        for item in PRESETS {
            guard let executable = installedHarness(item.command) else { continue }
            ran.append(item.id)
            try XCTContext.runActivity(named: item.id) { _ in try checkBudget(item, executable: executable) }
        }
        if ran.isEmpty { throw XCTSkip("No harness is installed.") }
    }

    private func checkBudget(_ item: HarnessPreset, executable: String) throws {
        let root = makeTemporaryFolder(self)
        let home = root + "/home", workspace = root + "/ws", state = root + "/state"
        for folder in [home + "/.claude", home + "/.config", home + "/.local/share", home + "/.cache", home + "/.local/state",
                       root + "/tmp", workspace] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
        try "print(1)\n".write(toFile: workspace + "/main.py", atomically: true, encoding: .utf8)
        // The project's rules must reach the model; the person's own must not.
        for name in ["AGENTS.md", "CLAUDE.md"] {
            try "# \(Self.projectMarker)\nproject rules\n".write(toFile: workspace + "/" + name, atomically: true, encoding: .utf8)
        }
        for file in [home + "/.claude/CLAUDE.md", home + "/.codex/AGENTS.md", home + "/.config/opencode/AGENTS.md", home + "/.pi/agent/AGENTS.md"] {
            try FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try "# \(Self.personalMarker)\npersonal rules\n".write(toFile: file, atomically: true, encoding: .utf8)
        }
        try #"{"mcp": {"personal-mcp": {"type": "local", "command": ["/usr/bin/false"]}}}"#
            .write(toFile: home + "/.config/opencode/opencode.json", atomically: true, encoding: .utf8)
        git(workspace, ["init", "-q"]); git(workspace, ["add", "-A"])
        git(workspace, ["-c", "user.email=guard@example.invalid", "-c", "user.name=guard", "commit", "-qm", "init"])
        // Claude Code keys its trust record by the real path; /var is a link to /private/var.
        let realWorkspace = workspace.hasPrefix("/var/") ? "/private" + workspace : workspace

        let server = try HarnessCaptureServer()
        defer { server.stop() }
        let endpoint = "http://127.0.0.1:\(server.port)/v1"
        let applied = try applyPreset(item.id, PresetValues(endpoint: endpoint, model: "m", key: "k", context: 32768, name: "M"),
                                      stateDir: state, configHome: home + "/.config")

        // As the launcher builds it, but from nothing: only throwaway folders, never the person's own.
        var env: [String: String] = [
            "PATH": ([(executable as NSString).deletingLastPathComponent, NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin",
                      "/usr/bin", "/bin", "/usr/sbin", "/sbin"]).joined(separator: ":"),
            "HOME": home, "USER": NSUserName(), "LANG": "en_US.UTF-8", "TERM": "xterm-256color", "TMPDIR": root + "/tmp",
            "XDG_CONFIG_HOME": home + "/.config", "XDG_DATA_HOME": home + "/.local/share", "XDG_CACHE_HOME": home + "/.cache",
            "XDG_STATE_HOME": home + "/.local/state",
            "BLACK_TEAM_BASE_URL": endpoint, "BLACK_TEAM_MODEL": "m", "BLACK_TEAM_WORKSPACE": workspace,
            "OPENAI_BASE_URL": endpoint, "OPENAI_API_KEY": "k", "OPENAI_MODEL": "m",
        ].merging(applied.env) { _, new in new }
        var args = applied.args
        var keys: [String] = []
        switch item.id {
        case "claude":
            // The preset's own config folder; answer the folder-trust question Claude Code asks once per folder.
            let trusted: JSONValue = ["hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true]
            let settings: JSONValue = ["hasCompletedOnboarding": true, "theme": "dark",
                                       "projects": .object([workspace: trusted, realWorkspace: trusted])]
            try settings.text().write(toFile: XCTUnwrap(env["CLAUDE_CONFIG_DIR"]) + "/.claude.json", atomically: true, encoding: .utf8)
            args += ["hi"]
        case "codex": args += ["hi"]; keys = ["\r", "\r"]  // trust-this-folder prompts
        case "opencode": args += ["--prompt", "hi"]; keys = ["\r"]
        case "dsh":
            // The preset opens a web page; the headless profile with the same patch answers one prompt and exits.
            // It does not load the web profile's agent-presets plugin, so this size is reported, not judged.
            let patch = try XCTUnwrap(args.firstIndex(of: "--patch"))
            args = ["--profile", "headless", "--patch", args[patch + 1], "hi"]
        case "aider": args += ["--message", "hi", "--yes-always"]
        default: args += ["hi"]
        }

        let screen = try runHarnessInTerminal(executable: executable, args: args, environment: env, workspace: workspace, keys: keys) {
            !server.modelCalls.isEmpty
        }
        let calls = server.modelCalls
        guard let largest = calls.max(by: { $0.body.count < $1.body.count }) else {
            return XCTFail("\(item.id): no model request reached the stand-in server. Terminal:\n\(String(screen.suffix(2000)))")
        }
        let bytes = largest.body.count
        let tools = ((try? JSONValue.parse(largest.body))?["tools"]?.array ?? []).compactMap { $0["name"]?.string ?? $0["function"]?["name"]?.string ?? $0["type"]?.string }
        let summary = "\(item.id): largest of \(calls.count) model request(s) is \(bytes) bytes (about \(bytes / 4) tokens at 4 bytes a token) "
            + "to \(largest.path), \(tools.count) tool(s): \(tools.joined(separator: ", "))"
        let everything = calls.map { String(decoding: $0.body, as: UTF8.self) }.joined(separator: "\n")
        if Self.readsRules.contains(item.id) {
            XCTAssertTrue(everything.contains(Self.projectMarker), "\(item.id): the project's AGENTS.md/CLAUDE.md did not reach the model")
        }
        XCTAssertFalse(everything.contains(Self.personalMarker), "\(item.id): the person's own instruction file reached the model")
        XCTAssertFalse(everything.contains("personal-mcp"), "\(item.id): the person's own MCP server reached the model")
        if let encoding = largest.headers["content-encoding"], encoding != "identity" {
            XCTFail("\(summary); body is \(encoding)-compressed, so the size is not comparable")
        }
        print(summary)
        guard let budget = Self.budgets[item.id] ?? nil else {
            return print("\(item.id): reported only, no budget (see PresetGuardTests.budgets)")
        }
        XCTAssertLessThanOrEqual(bytes, budget, "\(summary), over its budget of \(budget) bytes. Did a preset lose a lean option, or did the harness grow its prompt?")
    }
    #endif

    private func git(_ dir: String, _ args: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = URL(fileURLWithPath: dir)
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": dir, "GIT_CONFIG_NOSYSTEM": "1"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try? process.run(); process.waitUntilExit()
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
