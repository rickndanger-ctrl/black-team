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
            for flag in ["--bare", "--strict-mcp-config"] { XCTAssertTrue(b.args.contains(flag), "claude lost \(flag)") }
            XCTAssertFalse(b.args.contains("--mcp-config"), "claude: --strict-mcp-config must come without an --mcp-config")
            for name in ["CLAUDE_CODE_DISABLE_CLAUDE_MDS", "CLAUDE_CODE_DISABLE_AUTO_MEMORY", "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL",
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
            for pair in ["web_search=\"disabled\"", "project_doc_max_bytes=0", "skills.include_instructions=false", "skills.bundled.enabled=false",
                         "features.plugins=false", "features.apps=false", "features.multi_agent=false", "features.goals=false",
                         "features.memories=false", "features.hooks=false", "features.view_image=false",
                         "analytics.enabled=false", "feedback.enabled=false", "check_for_update_on_startup=false", "tui.auto_recap=false"] {
                XCTAssertTrue(pairs.contains(pair), "codex lost -c \(pair)")
            }
        },
        "pi": { b in
            for flag in ["--no-context-files", "--no-skills", "--no-extensions", "--no-prompt-templates"] {
                XCTAssertTrue(b.args.contains(flag), "pi lost \(flag)")
            }
            XCTAssertEqual(b.env["PI_CODING_AGENT_DIR"], self.dir, "pi must use its own folder")
            XCTAssertEqual(b.env["PI_OFFLINE"], "1"); XCTAssertEqual(b.env["PI_TELEMETRY"], "0")
        },
        "opencode": { b in
            for name in ["OPENCODE_PURE", "OPENCODE_DISABLE_CLAUDE_CODE", "OPENCODE_DISABLE_EXTERNAL_SKILLS", "OPENCODE_DISABLE_PROJECT_CONFIG",
                         "OPENCODE_DISABLE_AUTOUPDATE", "OPENCODE_DISABLE_MODELS_FETCH", "OPENCODE_DISABLE_LSP_DOWNLOAD", "OPENCODE_DISABLE_DEFAULT_PLUGINS"] {
                XCTAssertEqual(b.env[name], "1", "opencode lost \(name)=1")
            }
            let config = try JSONValue.parse(XCTUnwrap(b.env["OPENCODE_CONFIG_CONTENT"], "opencode config missing"))
            for tool in ["webfetch", "websearch", "skill", "task", "todowrite", "question"] {
                XCTAssertEqual(config["tools"]?[tool], false, "opencode tool \(tool) must be off")
            }
            XCTAssertEqual(config["enabled_providers"], ["black-team"])
            XCTAssertEqual(config["autoupdate"], false); XCTAssertEqual(config["share"], "disabled")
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
            let config = try XCTUnwrap(b.args.firstIndex(of: "--config"), "aider must get its own config file")
            XCTAssertEqual(b.args[safe: config + 1], self.dir + "/aider.conf.yml")
            XCTAssertEqual(b.files.first { $0.name == "aider.conf.yml" }?.content, [:], "aider config must stay empty")
        },
    ]

    func testEveryPresetKeepsItsLeanOptions() throws {
        XCTAssertEqual(Set(PRESETS.map(\.id)), Set(leanChecks.keys), "add a lean check for every preset")
        for item in PRESETS {
            guard let check = leanChecks[item.id] else { continue }
            try check(try built(item.id))
        }
    }

    // MARK: - First-request budget

    /// Largest model request body, in bytes, a preset may send for "hi": about 1.5x the size measured
    /// after the lean change (tokens from the model's tokenizer, bytes from the captured body).
    /// nil: not measured yet; the test reports the size and skips.
    static let budgets: [String: Int?] = [
        "claude": 9_200,     // measured 6,110 B, 1,749 tokens
        "codex": 56_000,     // measured 37,367 B, 8,683 tokens
        "opencode": 36_600,  // measured 24,393 B, 5,562 tokens
        // Measured about 1,461 tokens (6,654 B) with a hand-made approximation of the "minimal" agent preset.
        // The run here can only use the headless profile, which ignores that preset (32,352 B, 25 tools), so it is not judged.
        "dsh": nil,
        "pi": nil,           // not installed when measured
        "aider": nil,        // not installed when measured
    ]

    func testBudgetsCoverEveryPreset() {
        XCTAssertEqual(Set(PRESETS.map(\.id)), Set(Self.budgets.keys))
    }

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
        git(workspace, ["init", "-q"]); git(workspace, ["add", "-A"])
        git(workspace, ["-c", "user.email=guard@example.invalid", "-c", "user.name=guard", "commit", "-qm", "init"])
        // Claude Code keys its trust record by the real path; /var is a link to /private/var.
        let realWorkspace = workspace.hasPrefix("/var/") ? "/private" + workspace : workspace

        let server = try HarnessCaptureServer()
        defer { server.stop() }
        let endpoint = "http://127.0.0.1:\(server.port)/v1"
        let applied = try applyPreset(item.id, PresetValues(endpoint: endpoint, model: "m", key: "k", context: 32768, name: "M"), stateDir: state)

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
            env["CLAUDE_CONFIG_DIR"] = home + "/.claude"
            let trusted: JSONValue = ["hasTrustDialogAccepted": true, "hasCompletedProjectOnboarding": true]
            let settings: JSONValue = ["hasCompletedOnboarding": true, "theme": "dark",
                                       "projects": .object([workspace: trusted, realWorkspace: trusted])]
            try settings.text().write(toFile: home + "/.claude/.claude.json", atomically: true, encoding: .utf8)
            try settings.text().write(toFile: home + "/.claude.json", atomically: true, encoding: .utf8)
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
        if let encoding = largest.headers["content-encoding"], encoding != "identity" {
            XCTFail("\(summary); body is \(encoding)-compressed, so the size is not comparable")
        }
        print(summary)
        guard let budget = Self.budgets[item.id] ?? nil else {
            return print("\(item.id): reported only, no budget (see PresetGuardTests.budgets)")
        }
        XCTAssertLessThanOrEqual(bytes, budget, "\(summary), over its budget of \(budget) bytes. Did a preset lose a lean option, or did the harness grow its prompt?")
    }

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
