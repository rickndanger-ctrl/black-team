import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Settings for an optional local sidecar model (a small, separate server) that helps the main
/// model when it stumbles: repairing broken tool-call JSON, and spotting durable facts worth
/// filing to memory. Off by default; nothing calls out anywhere unless the user turns it on.
public struct SidecarConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var endpoint: String
    public var model: String
    public var repairToolCalls: Bool
    public var autoLinkMemory: Bool

    public init(enabled: Bool = false, endpoint: String = "http://127.0.0.1:8089/v1", model: String = "qwen3.5-4b",
                repairToolCalls: Bool = true, autoLinkMemory: Bool = true) {
        self.enabled = enabled; self.endpoint = endpoint; self.model = model
        self.repairToolCalls = repairToolCalls; self.autoLinkMemory = autoLinkMemory
    }
}

/// Reads and saves `sidecar.json`, kept private (0600) like the rest of Black Team's local state.
/// Missing or unreadable settings are simply the defaults (sidecar off), never an error.
public final class SidecarConfigStore: @unchecked Sendable {
    public let dataFolder: String
    public let filename: String
    private let lock = NSLock()

    public init(dataFolder: String) {
        self.dataFolder = dataFolder
        self.filename = dataFolder + "/sidecar.json"
    }

    public func load() -> SidecarConfig {
        lock.lock(); defer { lock.unlock() }
        guard let data = FileManager.default.contents(atPath: filename),
              let config = try? JSONDecoder().decode(SidecarConfig.self, from: data) else { return SidecarConfig() }
        return config
    }

    @discardableResult
    public func save(_ config: SidecarConfig) throws -> SidecarConfig {
        lock.lock(); defer { lock.unlock() }
        try FS.makeFolder(dataFolder)
        let data = try JSONEncoder().encode(config)
        try FS.writeText(filename, String(decoding: data, as: UTF8.self))
        return config
    }
}

/// A durable fact the sidecar thinks is worth saving, with an optional `[[Title]]` cross-link
/// to an existing note already woven into its text.
public struct MemorySuggestion: Equatable, Sendable {
    public var title: String
    public var fact: String
    public init(title: String, fact: String) { self.title = title; self.fact = fact }
}

/// Talks to a small local, OpenAI-compatible chat model to do narrow jobs the main model does not
/// need to be bothered with: fixing broken tool-call JSON, and noticing durable facts to remember.
/// Every call is best-effort — a sidecar that is off, unreachable, or replies with nonsense simply
/// yields nothing, and the caller falls back to its own normal behavior.
public final class SidecarAssistant: @unchecked Sendable {
    public let config: SidecarConfig
    private let transport: @Sendable (String, String, Int) async throws -> String

    /// `transport` takes `(endpoint, request body JSON, timeout seconds)` and returns the raw reply body.
    public init(config: SidecarConfig, transport: @escaping @Sendable (String, String, Int) async throws -> String = SidecarAssistant.defaultTransport) {
        self.config = config; self.transport = transport
    }

    public static let defaultTransport: @Sendable (String, String, Int) async throws -> String = { endpoint, body, timeoutSeconds in
        guard let url = URL(string: "\(endpoint)/chat/completions") else { throw BlackTeamError("Invalid sidecar endpoint.") }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        request.timeoutInterval = TimeInterval(timeoutSeconds)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw BlackTeamError("The sidecar did not respond.")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func chatBody(system: String, user: String) -> String {
        let payload: JSONValue = [
            "model": .string(config.model),
            "temperature": 0,
            "messages": [
                ["role": "system", "content": .string(system)],
                ["role": "user", "content": .string(user)],
            ],
        ]
        return payload.text()
    }

    private func extractContent(_ raw: String) -> String? {
        guard let value = try? JSONValue.parse(raw) else { return nil }
        return value["choices"]?[0]?["message"]?["content"]?.string
    }

    /// Strips a ```json ... ``` (or plain ``` ... ```) fence a chat model likes to wrap its JSON in.
    private func stripCodeFences(_ text: String) -> String {
        var result = JS.trim(text)
        if result.hasPrefix("```") {
            if let firstNewline = result.firstIndex(of: "\n") { result = String(result[result.index(after: firstNewline)...]) }
            else { result.removeFirst(3) }
        }
        if result.hasSuffix("```") { result = String(result.dropLast(3)) }
        return JS.trim(result)
    }

    /// Repairs broken or clipped tool-call arguments into a strict JSON object. Returns nil when the
    /// sidecar is off, repair is disabled, the sidecar could not be reached, or the result is not a
    /// valid JSON object — never a guess, and never thrown as an error.
    public func repairToolArguments(toolName: String, rawArguments: String, schemaHint: String? = nil) async -> JSONValue? {
        guard config.enabled, config.repairToolCalls else { return nil }
        let instructions = """
        The arguments below for the tool "\(toolName)" are broken or clipped JSON, not valid as written.
        Reply with ONLY the repaired arguments as a single valid JSON object. No prose, no code fences, no explanation.
        \(schemaHint.map { "Expected shape: \($0)\n" } ?? "")Broken arguments:
        \(rawArguments)
        """
        guard let raw = try? await transport(config.endpoint, chatBody(system: "You repair broken JSON. Reply with JSON only, nothing else.", user: instructions), 8),
              let content = extractContent(raw) else { return nil }
        guard let parsed = try? JSONValue.parse(stripCodeFences(content)), parsed.object != nil else { return nil }
        return parsed
    }

    /// Asks the sidecar for 0 to 2 durable facts from this exchange, each optionally cross-linked
    /// to an existing note by `[[ExactTitle]]`. Never throws; an unreachable or confused sidecar
    /// simply yields no suggestions.
    public func suggestMemoryNotes(userMessage: String, assistantReply: String, existingTitles: [String]) async -> [MemorySuggestion] {
        guard config.enabled, config.autoLinkMemory else { return [] }
        let titles = existingTitles.prefix(50).joined(separator: ", ")
        let instructions = """
        From this exchange, pick 0 to 2 durable facts worth saving to long-term memory for future conversations.
        Skip anything trivial, one-off, or already obvious. Each fact should be one short, standalone sentence.
        When a fact relates to one of the existing notes below, weave a cross-link into the fact text using [[ExactTitle]].
        Existing note titles: \(titles.isEmpty ? "(none yet)" : titles)

        User: \(userMessage)
        Assistant: \(assistantReply)

        Reply with ONLY a JSON object of this shape, nothing else: {"notes": [{"title": "...", "fact": "..."}]}
        Use an empty "notes" array if nothing is durable.
        """
        guard let raw = try? await transport(config.endpoint, chatBody(system: "You extract durable facts. Reply with strict JSON only.", user: instructions), 8),
              let content = extractContent(raw),
              let parsed = try? JSONValue.parse(stripCodeFences(content)),
              let notes = parsed["notes"]?.array else { return [] }
        var suggestions: [MemorySuggestion] = []
        for note in notes {
            guard let rawTitle = note["title"]?.string, let rawFact = note["fact"]?.string else { continue }
            let title = JS.trim(rawTitle), fact = JS.trim(rawFact)
            if title.isEmpty || fact.isEmpty { continue }
            if ["core", "journal"].contains(title.lowercased()) { continue }
            suggestions.append(MemorySuggestion(title: title, fact: fact))
            if suggestions.count >= 2 { break }
        }
        return suggestions
    }

    /// Asks the sidecar for durable facts and files each one into `memory`. A suggestion `remember`
    /// itself rejects (an empty fact, `Core`/`Journal`, an invalid title) is simply skipped.
    @discardableResult
    public func fileMemoryNotes(into memory: Memory, workspace: String?, userMessage: String, assistantReply: String) async -> [String] {
        let existingTitles = memory.notes().map(\.title)
        let suggestions = await suggestMemoryNotes(userMessage: userMessage, assistantReply: assistantReply, existingTitles: existingTitles)
        var filed: [String] = []
        for suggestion in suggestions {
            if let id = try? memory.remember(suggestion.title, suggestion.fact, workspace) { filed.append(id) }
        }
        return filed
    }
}
