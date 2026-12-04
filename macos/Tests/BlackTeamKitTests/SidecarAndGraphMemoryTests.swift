import XCTest
@testable import BlackTeamKit

final class SidecarAndGraphMemoryTests: XCTestCase {
    private let fm = FileManager.default

    private func tempDir() throws -> String {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("black-team-sidecar-\(UUID().uuidString)")
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(atPath: dir) }
        return dir
    }
    private func mode(_ path: String) throws -> Int {
        ((try fm.attributesOfItem(atPath: path)[.posixPermissions]) as? NSNumber)?.intValue ?? -1
    }

    // MARK: - 1-hop graph-assisted recall

    func testGraphNeighborsAreBidirectionalAndExcludeArchiveCoreAndGhosts() throws {
        let dir = try tempDir()
        let memory = try Memory(vault: dir)
        try memory.write("Notes/A", "# A\n\nLinks to [[Notes/B]] and [[Notes/Ghost]].\n")
        try memory.write("Notes/B", "# B\n\nLinks back to [[Notes/A]].\n")
        try memory.write("Notes/C", "# C\n\nLinks to [[Notes/A]].\n")
        try memory.write("Archive/Old", "# Old\n\nLinks to [[Notes/A]].\n")

        let fromA = memory.graphNeighbors(of: "Notes/A").sorted()
        // B is an outgoing link, C is an incoming link (bidirectional); Ghost is missing; Archive/Old is excluded.
        XCTAssertEqual(fromA, ["Notes/B", "Notes/C"])
        XCTAssertFalse(fromA.contains { $0.hasPrefix("Archive/") })
        XCTAssertFalse(fromA.contains("?Notes/Ghost"))

        let fromB = memory.graphNeighbors(of: "Notes/B")
        XCTAssertEqual(fromB, ["Notes/A"])
    }

    func testRecallRanksDirectHitsFirstThenWalksOneHopWhenRoomRemains() async throws {
        let dir = try tempDir()
        let memory = try Memory(vault: dir)
        try memory.write("Notes/Deploy", "# Deploy\n\nRun the zebra-marker build script before packaging.\nSee [[Notes/Checklist]].\n")
        try memory.write("Notes/Checklist", "# Checklist\n\nDouble-check the signing certificate is current.\n")
        try memory.write("Notes/Unrelated", "# Unrelated\n\nNothing to do with any of this.\n")

        let direct = try await memory.recall("zebra-marker")
        // The direct keyword hit comes first, exactly as search() would already rank it.
        XCTAssertTrue(direct.hasPrefix("[[Notes/Deploy]] line 3: Run the zebra-marker build script before packaging."), direct)
        // With room left in the 8-line budget, the connected Checklist note is pulled in via the 1-hop walk.
        XCTAssertTrue(direct.contains("[[Notes/Checklist]] line 1: Double-check the signing certificate is current."), direct)
        XCTAssertFalse(direct.contains("Unrelated"))
    }

    func testRecallRespectsTheBudgetAndNeverExceedsEightLines() async throws {
        let dir = try tempDir()
        let memory = try Memory(vault: dir)
        var links = ""
        for n in 1...10 {
            try memory.write("Notes/Seed\(n)", "# Seed\(n)\n\nzebra-marker seed line \(n).\n")
            links += "[[Notes/Seed\(n)]] "
        }
        try memory.write("Notes/Hub", "# Hub\n\n\(links)\n")
        let found = try await memory.recall("zebra-marker")
        let lineCount = found.split(separator: "\n").filter { $0.hasPrefix("[[") }.count
        XCTAssertLessThanOrEqual(lineCount, 8)
    }

    func testLookupRanksDirectHitsFirstThenAddsConnectedLinesWithinBudget() async throws {
        let dir = try tempDir()
        let memory = try Memory(vault: dir)
        try memory.remember("Deploy steps", "The release pipeline uses a zebra-marker build tag.")
        try memory.write("Notes/Linked", "# Linked\n\nRelated detail about the zebra-marker tag scheme.\nSee [[Notes/Deploy steps]].\n")

        let hits = try await memory.lookup("What is the zebra-marker build tag for the release pipeline?")
        XCTAssertFalse(hits.isEmpty)
        XCTAssertEqual(hits.first?.id, "Notes/Deploy steps", "the direct keyword hit must be ranked first")
        // The connected note is included only because a slot remained in the default limit of 4.
        XCTAssertTrue(hits.contains { $0.id == "Notes/Linked" })
    }

    // MARK: - SidecarConfigStore

    func testSidecarConfigStoreSavesAndLoadsWithPrivatePermissions() throws {
        let dir = try tempDir()
        let store = SidecarConfigStore(dataFolder: dir)
        XCTAssertEqual(store.load(), SidecarConfig())

        var config = SidecarConfig()
        config.enabled = true
        config.endpoint = "http://127.0.0.1:9999/v1"
        config.model = "my-model"
        config.repairToolCalls = false
        config.autoLinkMemory = false
        try store.save(config)

        XCTAssertEqual(store.load(), config)
        XCTAssertEqual(try mode(store.filename), 0o600)

        // Garbage on disk never throws; it is simply treated as unset.
        try "not json".write(toFile: store.filename, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.load(), SidecarConfig())
    }

    // MARK: - SidecarAssistant

    private func sidecar(_ reply: String, enabled: Bool = true, repairToolCalls: Bool = true, autoLinkMemory: Bool = true) -> SidecarAssistant {
        let config = SidecarConfig(enabled: enabled, repairToolCalls: repairToolCalls, autoLinkMemory: autoLinkMemory)
        return SidecarAssistant(config: config, transport: { _, _, _ in reply })
    }

    private func chatReply(_ content: String) -> String {
        let payload: JSONValue = ["choices": [["message": ["content": .string(content)]]]]
        return payload.text()
    }

    func testRepairToolArgumentsFixesBrokenJSON() async throws {
        let repaired = #"{"path": "a.txt", "content": "hello"}"#
        let assistant = sidecar(chatReply(repaired))
        let fixed = await assistant.repairToolArguments(toolName: "write", rawArguments: "{\"path\": \"a.txt\", \"content\": \"hello")
        XCTAssertEqual(fixed?["path"]?.string, "a.txt")
        XCTAssertEqual(fixed?["content"]?.string, "hello")
    }

    func testRepairToolArgumentsHandlesCodeFencedReplies() async throws {
        let assistant = sidecar(chatReply("```json\n{\"ok\": true}\n```"))
        let fixed = await assistant.repairToolArguments(toolName: "any", rawArguments: "{broken")
        XCTAssertEqual(fixed?["ok"]?.bool, true)
    }

    func testRepairToolArgumentsRejectsNonObjectOrGarbageReplies() async throws {
        let r1 = await sidecar(chatReply("[1, 2, 3]")).repairToolArguments(toolName: "x", rawArguments: "{broken")
        let r2 = await sidecar(chatReply("not json at all")).repairToolArguments(toolName: "x", rawArguments: "{broken")
        let r3 = await sidecar("not even a chat completion").repairToolArguments(toolName: "x", rawArguments: "{broken")
        XCTAssertNil(r1)
        XCTAssertNil(r2)
        XCTAssertNil(r3)
    }

    func testRepairToolArgumentsIsANoOpWhenDisabled() async throws {
        let disabledSidecar = sidecar(chatReply("{\"ok\": true}"), enabled: false)
        let r1 = await disabledSidecar.repairToolArguments(toolName: "x", rawArguments: "{broken")
        XCTAssertNil(r1)
        let repairOff = sidecar(chatReply("{\"ok\": true}"), repairToolCalls: false)
        let r2 = await repairOff.repairToolArguments(toolName: "x", rawArguments: "{broken")
        XCTAssertNil(r2)
    }

    func testFileMemoryNotesExtractsAndLinksExistingNotes() async throws {
        let dir = try tempDir()
        let memory = try Memory(vault: dir)
        try memory.remember("Deploy steps", "Run the build before packaging.")
        let reply = chatReply(#"{"notes": [{"title": "Build tag", "fact": "The release uses a zebra-marker tag, see [[Deploy steps]]."}]}"#)
        let assistant = sidecar(reply)
        let filed = await assistant.fileMemoryNotes(into: memory, workspace: nil, userMessage: "What's the build tag?", assistantReply: "It's zebra-marker.")
        XCTAssertEqual(filed, ["Notes/Build tag"])
        let content = try memory.read("Notes/Build tag").content
        XCTAssertTrue(content.contains("[[Deploy steps]]"))
        XCTAssertTrue(content.contains("zebra-marker"))
    }

    func testFileMemoryNotesRejectsCoreJournalAndEmptyFacts() async throws {
        let dir = try tempDir()
        let memory = try Memory(vault: dir)
        let reply = chatReply(#"{"notes": [{"title": "Core", "fact": "should be rejected"}, {"title": "Journal", "fact": "should be rejected"}, {"title": "Empty", "fact": ""}]}"#)
        let assistant = sidecar(reply)
        let filed = await assistant.fileMemoryNotes(into: memory, workspace: nil, userMessage: "hi", assistantReply: "hello")
        XCTAssertEqual(filed, [])
        XCTAssertEqual(memory.notes().map(\.id), ["Core"])
    }

    func testSuggestMemoryNotesIsANoOpWhenDisabled() async throws {
        let reply = chatReply(#"{"notes": [{"title": "Fact", "fact": "a fact"}]}"#)
        let suggestions = await sidecar(reply, autoLinkMemory: false).suggestMemoryNotes(userMessage: "hi", assistantReply: "hello", existingTitles: [])
        XCTAssertEqual(suggestions, [])
        let disabledSuggestions = await sidecar(reply, enabled: false).suggestMemoryNotes(userMessage: "hi", assistantReply: "hello", existingTitles: [])
        XCTAssertEqual(disabledSuggestions, [])
    }
}
