import Foundation

/// What each known harness needs to talk to the model Black Team is using.
/// A preset only supplies arguments, environment and, for some harnesses, a small settings
/// file or a home folder in Black Team's own data folder. It never edits the harness's own configuration.
///
/// Every preset launches the harness lean: a local model reads the whole first request before it
/// answers, so each one leaves out the person's own (global) instruction files, memory, plugins and skills,
/// MCP servers, web search and telemetry, using only options the harness itself documents.
/// The core coding tools (read and edit files, run commands) and the project's own AGENTS.md / CLAUDE.md stay.

private let hours = 6 * 60 * 60 * 1000

/// The values a preset is built from. `dir` is the preset's own folder under `harnesses/`.
public struct PresetValues: Sendable {
    public var endpoint: String
    public var model: String
    public var key: String
    public var context: Int
    public var name: String
    public var dir: String
    public init(endpoint: String = "", model: String = "", key: String = "", context: Int = 4096, name: String = "", dir: String = "") {
        self.endpoint = endpoint; self.model = model; self.key = key; self.context = context; self.name = name; self.dir = dir
    }
}

public struct PresetBuild: Sendable {
    public var args: [String]
    public var env: [String: String]
    /// Settings files to write privately into `dir`, by file name.
    public var files: [(name: String, content: JSONValue)]
    /// The harness serves a page on this computer and prints its address; the launcher opens it.
    public var opensLocalPage: Bool
    /// `dir` must exist even when no file is written: the harness uses it as its home folder.
    public var usesDir: Bool
    /// Files written into `dir` only when missing: the harness keeps adding to them (its folder-trust records).
    public var seedFiles: [(name: String, content: JSONValue)]
    /// Set for a harness whose personal settings can only be moved with XDG_CONFIG_HOME: the launch gets a
    /// config home of its own in `dir` that links back every entry of the person's real one except this one,
    /// so git, gh and other tools started from the harness still find their own settings.
    public var configHomeWithout: String?
    public init(args: [String] = [], env: [String: String] = [:], files: [(name: String, content: JSONValue)] = [],
                opensLocalPage: Bool = false, usesDir: Bool = false,
                seedFiles: [(name: String, content: JSONValue)] = [], configHomeWithout: String? = nil) {
        self.args = args; self.env = env; self.files = files; self.opensLocalPage = opensLocalPage; self.usesDir = usesDir
        self.seedFiles = seedFiles; self.configHomeWithout = configHomeWithout
    }
}

/// The person's own config home: XDG_CONFIG_HOME when it is set to a full path, else ~/.config.
public func personalConfigHome(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
    if let x = environment["XDG_CONFIG_HOME"], x.hasPrefix("/") { return x }
    return NSHomeDirectory() + "/.config"
}

public struct HarnessPreset: Sendable {
    public let id: String
    public let name: String
    public let command: String
    public let build: @Sendable (PresetValues) -> PresetBuild
}

/// What the launcher adds for one launch.
public struct AppliedPreset: Equatable, Sendable {
    public var args: [String]
    public var env: [String: String]
    public var opensLocalPage: Bool
    public init(args: [String], env: [String: String], opensLocalPage: Bool = false) {
        self.args = args; self.env = env; self.opensLocalPage = opensLocalPage
    }
}

private func maxTokens(_ context: Int) -> JSONValue { .number(Double(min(8192, context / 4))) }

private func stripV1(_ endpoint: String) -> String {
    endpoint.replacingOccurrences(of: "/v1/?$", with: "", options: .regularExpression)
}

/// In the order the interface lists them.
public let PRESETS: [HarnessPreset] = [
    HarnessPreset(id: "claude", name: "Claude Code", command: "claude") { v in
        // Needs a server that also speaks the Anthropic Messages API: llama.cpp, Ollama and LM Studio do.
        // Its own config folder: none of the person's ~/.claude CLAUDE.md, settings, hooks, plugins, skills or
        // sign-in; the project's own CLAUDE.md still loads. --tools keeps the core four; --strict-mcp-config with
        // no --mcp-config: no MCP servers. (--tools takes several values, so it must not be the last option.)
        PresetBuild(args: ["--tools", "Bash,Edit,Read,Write", "--strict-mcp-config"], env: [
            "CLAUDE_CONFIG_DIR": v.dir,
            "ANTHROPIC_BASE_URL": stripV1(v.endpoint), "ANTHROPIC_AUTH_TOKEN": v.key, "ANTHROPIC_MODEL": v.model,
            "ANTHROPIC_DEFAULT_OPUS_MODEL": v.model, "ANTHROPIC_DEFAULT_SONNET_MODEL": v.model, "ANTHROPIC_DEFAULT_HAIKU_MODEL": v.model,
            "ANTHROPIC_SMALL_FAST_MODEL": v.model, "CLAUDE_CODE_SUBAGENT_MODEL": v.model,
            "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1", "DISABLE_PROMPT_CACHING": "1",
            "CLAUDE_CODE_MAX_CONTEXT_TOKENS": String(v.context), "CLAUDE_CODE_MAX_OUTPUT_TOKENS": String(min(8192, v.context / 4)),
            // A local model can take minutes to read a long prompt; the stock deadlines assume a data centre.
            "API_TIMEOUT_MS": String(hours), "CLAUDE_STREAM_FIRST_BYTE_TIMEOUT_MS": String(hours),
            "CLAUDE_ENABLE_BYTE_WATCHDOG": "0", "CLAUDE_ENABLE_STREAM_WATCHDOG": "0", "API_FORCE_IDLE_TIMEOUT": "0",
            "CLAUDE_CODE_DISABLE_AUTO_MEMORY": "1", "ENABLE_CLAUDEAI_MCP_SERVERS": "false",
            "CLAUDE_CODE_DISABLE_OFFICIAL_MARKETPLACE_AUTOINSTALL": "1",
        ], usesDir: true,
        // Skips the first-run theme and sign-in screens. Written once: Claude Code keeps its folder-trust answers here.
        seedFiles: [(".claude.json", ["hasCompletedOnboarding": true])])
    },
    HarnessPreset(id: "codex", name: "Codex", command: "codex") { v in
        let pairs: [(String, JSONValue)] = [
            ("model_provider", "black_team"), ("model_providers.black_team.name", "Black Team"),
            ("model_providers.black_team.base_url", .string(v.endpoint)), ("model_providers.black_team.wire_api", "responses"),
            ("model_providers.black_team.env_key", "OPENAI_API_KEY"), ("model_providers.black_team.stream_idle_timeout_ms", .number(Double(hours))),
            ("model", .string(v.model)), ("model_context_window", .number(Double(v.context))), ("web_search", "disabled"),
            // The project's AGENTS.md stays; no skills list, plugins, connectors, subagent or goal tools, memories, hooks or image viewer;
            // no analytics, feedback, update check or background recaps.
            ("skills.include_instructions", false), ("skills.bundled.enabled", false),
            ("features.plugins", false), ("features.apps", false), ("features.multi_agent", false), ("features.goals", false),
            ("features.memories", false), ("features.hooks", false), ("features.view_image", false),
            ("analytics.enabled", false), ("feedback.enabled", false), ("check_for_update_on_startup", false), ("tui.auto_recap", false),
        ]
        // Its own home folder: none of the person's ~/.codex config, global AGENTS.md, MCP servers, skills or sign-in.
        return PresetBuild(args: pairs.flatMap { ["-c", "\($0.0)=\($0.1.text())"] }, env: ["CODEX_HOME": v.dir], usesDir: true)
    },
    HarnessPreset(id: "pi", name: "Pi", command: "pi") { v in
        let model: JSONValue = ["id": .string(v.model), "name": .string(v.name), "reasoning": false, "input": ["text"],
            "cost": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0],
            "contextWindow": .number(Double(v.context)), "maxTokens": maxTokens(v.context)]
        let provider: JSONValue = ["baseUrl": .string(v.endpoint), "api": "openai-completions", "apiKey": .string(v.key),
            "compat": ["supportsDeveloperRole": false, "maxTokensField": "max_tokens"], "models": [model]]
        return PresetBuild(args: ["--provider", "black-team", "--model", v.model,
                                  "--no-skills", "--no-extensions", "--no-prompt-templates"],
            env: ["PI_CODING_AGENT_DIR": v.dir, "PI_OFFLINE": "1"],
            files: [("models.json", ["providers": ["black-team": provider]])])
    },
    HarnessPreset(id: "opencode", name: "OpenCode", command: "opencode") { v in
        let config: JSONValue = ["$schema": "https://opencode.ai/config.json", "model": .string("black-team/\(v.model)"),
            "small_model": .string("black-team/\(v.model)"), "enabled_providers": ["black-team"],
            "autoupdate": false, "share": "disabled",
            "tools": ["webfetch": false, "websearch": false, "skill": false, "task": false, "todowrite": false, "question": false],
            "provider": ["black-team": ["npm": "@ai-sdk/openai-compatible", "name": "Black Team",
                // OpenCode aborts a request after options.timeout ms; false turns that off, so a slow first read of a
                // long prompt on a local model is never cut short (checked in the 1.17.9 provider code).
                "options": ["baseURL": .string(v.endpoint), "apiKey": .string(v.key), "timeout": false],
                "models": [v.model: ["name": .string(v.name)]]]]]
        return PresetBuild(args: [], env: ["OPENCODE_CONFIG_CONTENT": config.text(),
            "OPENCODE_DISABLE_CLAUDE_CODE": "1", "OPENCODE_DISABLE_EXTERNAL_SKILLS": "1",
            "OPENCODE_DISABLE_AUTOUPDATE": "1", "OPENCODE_DISABLE_MODELS_FETCH": "1", "OPENCODE_DISABLE_LSP_DOWNLOAD": "1",
            "OPENCODE_DISABLE_DEFAULT_PLUGINS": "1", "OPENCODE_PURE": "1"],
            // OpenCode reads the person's AGENTS.md and MCP servers from $XDG_CONFIG_HOME/opencode and has no switch
            // to skip them; its config home becomes one of Black Team's that leaves only that folder out.
            // The project's AGENTS.md and opencode.json still load (inline settings above win over the latter).
            configHomeWithout: "opencode")
    },
    HarnessPreset(id: "dsh", name: "DeepSeek Harness", command: "dsh") { v in
        // The patch switches its hosted providers off, so this launch can only reach the local model.
        let provider: JSONValue = ["apiKeyEnv": "OPENAI_API_KEY", "api": "openai-completions", "baseURL": .string(v.endpoint),
            "models": [["id": .string(v.model), "name": .string(v.name), "contextWindow": .number(Double(v.context)),
                        "maxTokens": maxTokens(v.context), "input": ["text"]]],
            "compat": ["supportsStore": false, "supportsDeveloperRole": false, "maxTokensField": "max_tokens"],
            "timeoutMs": .number(Double(hours)), "streamIdleTimeoutMs": .number(Double(hours))]
        let patch: JSONValue = [
            ["id": "llm-deepseek", "disabled": true], ["id": "llm-deepseek-account", "disabled": true],
            ["id": "llm-pi-ai", "config": ["providers": ["black-team": provider]]],
            ["id": "agent-default-model", "config": ["provider": "black-team", "model": .string(v.model)]],
            ["id": "session-title-llm", "disabled": true],
            // The shipped "minimal" agent preset: a one-line prompt, persistent bash and str_replace_editor only.
            ["id": "agent-presets", "config": ["default": "minimal"]],
            ["id": "web-search-deepseek", "disabled": true], ["id": "session-telemetry-otel", "disabled": true],
        ]
        // "web" is the interface every DeepSeek Harness has. A terminal interface is a separate add-on
        // (it needs pnpm and a matching version), so a profile named for it cannot be counted on.
        return PresetBuild(args: ["--profile", "web", "--patch", v.dir + "/black-team.patch.json", "--port", "0"],
            env: ["DSH_HOME": v.dir], files: [("black-team.patch.json", patch)], opensLocalPage: true)
    },
    HarnessPreset(id: "aider", name: "Aider", command: "aider") { v in
        // No repo map, URL fetching, analytics, update check or release notes. Aider always reads the person's
        // ~/.aider.conf.yml (a --config file is merged with it, not used in its place) and has no switch to skip it;
        // these options win over it.
        PresetBuild(args: ["--openai-api-base", v.endpoint, "--model", "openai/\(v.model)",
                           "--map-tokens", "0", "--no-detect-urls", "--disable-playwright", "--no-analytics", "--no-check-update",
                           "--no-show-release-notes",
                           // A cold read of a long prompt at a slow local speed: the same 6 h as the others (seconds here).
                           "--timeout", String(hours / 1000)],
                    env: [:])
    },
]

public func preset(_ id: String) -> HarnessPreset? { PRESETS.first { $0.id == id } }

/// Turns a preset into what the launcher adds. Files are written privately: one can hold the model's key.
public func applyPreset(_ id: String, _ values: PresetValues, stateDir: String,
                        configHome: String = personalConfigHome()) throws -> AppliedPreset {
    guard let found = preset(id) else {
        throw BlackTeamError("This harness uses a connection Black Team does not know. Remove it and connect it again.")
    }
    let dir = stateDir + "/harnesses/" + id
    var values = values
    values.dir = dir
    let built = found.build(values)
    if !built.files.isEmpty || !built.seedFiles.isEmpty || built.usesDir || built.configHomeWithout != nil {
        try privateDirectory(dir)
        for (name, content) in built.files {
            let file = dir + "/" + name
            let data = Data((content.text(pretty: true) + "\n").utf8)
            try CoreFS.writeAtomic(file, data, temporary: "\(file).\(CoreFS.hex(10)).tmp")
        }
        for (name, content) in built.seedFiles where !FileManager.default.fileExists(atPath: dir + "/" + name) {
            let file = dir + "/" + name
            let data = Data((content.text(pretty: true) + "\n").utf8)
            try CoreFS.writeAtomic(file, data, temporary: "\(file).\(CoreFS.hex(10)).tmp")
        }
    }
    var env = built.env
    if let left = built.configHomeWithout {
        env["XDG_CONFIG_HOME"] = try mirrorConfigHome(from: configHome, into: dir + "/config-home", without: left)
    }
    return AppliedPreset(args: built.args, env: env, opensLocalPage: built.opensLocalPage)
}

/// Builds `into` as a config home that links to every entry of `from` except `without`, and returns its path.
/// Links are refreshed on each launch: new entries are added, entries gone from `from` are removed.
/// Only links are touched; anything else in `into` (the harness's own settings folder) is kept.
func mirrorConfigHome(from real: String, into shadow: String, without left: String) throws -> String {
    let fm = FileManager.default
    try privateDirectory(shadow)
    let realEntries = Set(((try? fm.contentsOfDirectory(atPath: real)) ?? []).filter { $0 != left })
    for name in (try? fm.contentsOfDirectory(atPath: shadow)) ?? [] {
        let path = shadow + "/" + name
        guard (try? fm.destinationOfSymbolicLink(atPath: path)) != nil else { continue }
        if name == left || !realEntries.contains(name) || (try? fm.destinationOfSymbolicLink(atPath: path)) != real + "/" + name {
            try fm.removeItem(atPath: path)
        }
    }
    for name in realEntries where (try? fm.destinationOfSymbolicLink(atPath: shadow + "/" + name)) == nil
        && !fm.fileExists(atPath: shadow + "/" + name) {
        try fm.createSymbolicLink(atPath: shadow + "/" + name, withDestinationPath: real + "/" + name)
    }
    return shadow
}
