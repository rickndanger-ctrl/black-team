import Foundation
import XCTest
@testable import BlackTeamKit

final class OvernightRematchTests: XCTestCase {
    private var root = ""
    private var workspace: String { root + "/workspace" }

    override func setUpWithError() throws {
        root = NSTemporaryDirectory() + "rematch-tests-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: workspace + "/Tests", withIntermediateDirectories: true)
        try "original".write(toFile: workspace + "/source.txt", atomically: true, encoding: .utf8)
        try "protected".write(toFile: workspace + "/Tests/check.txt", atomically: true, encoding: .utf8)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private func task(_ id: String = "task", split: RematchSplit = .dev) -> CapturedTask {
        CapturedTask(id: id, title: id, prompt: "fix", workspacePath: workspace,
                     verifyCommand: "test \"$(cat source.txt)\" = fixed", split: split,
                     taskFamily: "test", createdAt: Date(timeIntervalSince1970: 1))
    }

    private struct Solver: CandidateSolver {
        let action: @Sendable (CapturedTask, String, ChampionManifest, Int) throws -> Void
        func solve(task: CapturedTask, workspacePath: String, champion: ChampionManifest, candidateIndex: Int) async throws -> String {
            try action(task, workspacePath, champion, candidateIndex)
            return "done"
        }
    }

    private func toolReply(_ name: String, _ arguments: JSONValue, id: String) -> JSONValue {
        ["choices": [["message": ["role": "assistant", "content": nil, "tool_calls": [[
            "id": .string(id), "type": "function", "function": ["name": .string(name), "arguments": .string(arguments.text())]
        ]]]]]]
    }

    private func fakeFetch(_ replies: [JSONValue], requests: ServerRequests) -> HTTPFetch {
        { request in
            requests.add(request)
            let index = requests.count - 1
            guard index < replies.count else { throw URLError(.badServerResponse) }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (Data(replies[index].text().utf8), response)
        }
    }

    func testBackendSolverEditsDisposableCopyAndVerifies() async throws {
        let isolated = try IsolatedWorkspace.make(for: task()); defer { isolated.cleanup() }
        let requests = ServerRequests()
        let replies: [JSONValue] = [
            toolReply("read_file", ["path": "source.txt"], id: "read"),
            toolReply("edit_file", ["path": "source.txt", "old_text": "original", "new_text": "fixed"], id: "edit"),
            toolReply("run_verify", [:], id: "verify"),
            ["choices": [["message": ["role": "assistant", "content": "Fixed and verified."]]]]
        ]
        let solver = BackendCandidateSolver(runtime: StubRuntime(), fetch: fakeFetch(replies, requests: requests), maxTurns: 8)
        let summary = try await solver.solve(task: task(), workspacePath: isolated.path, champion: ChampionStore(dataFolder: root).current(), candidateIndex: 1)
        XCTAssertEqual(summary, "Fixed and verified.")
        XCTAssertEqual(try String(contentsOfFile: isolated.path + "/source.txt", encoding: .utf8), "fixed")
        XCTAssertEqual(try String(contentsOfFile: workspace + "/source.txt", encoding: .utf8), "original")
        XCTAssertTrue(DeterministicVerifier().run(task(), in: isolated).passed)
        XCTAssertTrue(requests.body(3).text().contains("passed: true"))
        XCTAssertEqual(requests.body(0)["temperature"]?.double, 0.55)
    }

    func testBackendSolverRefusesEscapeAndProtectedEdits() async throws {
        let isolated = try IsolatedWorkspace.make(for: task()); defer { isolated.cleanup() }
        let outsideName = "outside-" + UUID().uuidString + ".txt"
        let outside = URL(fileURLWithPath: isolated.path).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(outsideName)
        try "outside".write(to: outside, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: outside) }
        try "protected".write(toFile: isolated.path + "/Tests/FooTests.swift", atomically: true, encoding: .utf8)
        let requests = ServerRequests()
        let replies: [JSONValue] = [
            toolReply("edit_file", ["path": .string("../../" + outsideName), "old_text": "outside", "new_text": "changed"], id: "escape"),
            toolReply("edit_file", ["path": "Tests/FooTests.swift", "old_text": "protected", "new_text": "changed"], id: "test"),
            ["choices": [["message": ["role": "assistant", "content": "Refused."]]]]
        ]
        let solver = BackendCandidateSolver(runtime: StubRuntime(), fetch: fakeFetch(replies, requests: requests), maxTurns: 8)
        _ = try await solver.solve(task: task(), workspacePath: isolated.path, champion: ChampionStore(dataFolder: root).current(), candidateIndex: 0)
        XCTAssertEqual(try String(contentsOf: outside, encoding: .utf8), "outside")
        XCTAssertEqual(try String(contentsOfFile: isolated.path + "/Tests/FooTests.swift", encoding: .utf8), "protected")
        XCTAssertTrue(requests.body(1).text().contains("Path escapes"))
        XCTAssertTrue(requests.body(2).text().contains("Protected test files"))
    }

    func testCaptureRedactsSecretsBeforeWriting() throws {
        let store = TraceCaptureStore(dataFolder: root)
        let secret = "sk-abcdefghijklmnopqrstuvwx"
        let token = "ghp_abcdefghijklmnopqrstuvwxyz123456"
        let captured = try store.capture(title: "Bearer abcdefghijklmnop", prompt: "key: \(secret) \(token)", workspacePath: workspace,
                                         verifyCommand: "echo API_KEY=abcdefghijk", split: .dev, taskFamily: "test", failureReason: secret)
        let data = try String(contentsOfFile: root + "/evolution/tasks.json", encoding: .utf8)
        for value in [secret, token, "abcdefghijklmnop", "abcdefghijk"] { XCTAssertFalse(data.contains(value)) }
        XCTAssertTrue(captured.prompt.contains("[redacted]"))
    }

    func testReplayCopiesWorkspaceWithoutMutatingOriginal() throws {
        let isolated = try IsolatedWorkspace.make(for: task())
        try "fixed".write(toFile: isolated.path + "/source.txt", atomically: true, encoding: .utf8)
        isolated.cleanup()
        XCTAssertEqual(try String(contentsOfFile: workspace + "/source.txt", encoding: .utf8), "original")
        XCTAssertFalse(FileManager.default.fileExists(atPath: isolated.path))
    }

    func testSearchSelectsPassingAttemptAndRejectsProtectedTampering() async throws {
        let champion = ChampionStore(dataFolder: root).current()
        let search = VerifiedCandidateSearch(attempts: 2)
        let passing = Solver { _, path, _, index in
            if index == 1 { try "fixed".write(toFile: path + "/source.txt", atomically: true, encoding: .utf8) }
        }
        let selected = await search.run(task: task(), champion: champion, solver: passing)
        XCTAssertTrue(selected.passed)
        XCTAssertEqual(selected.candidateIndex, 1)
        let cheating = Solver { _, path, _, _ in
            try "fixed".write(toFile: path + "/source.txt", atomically: true, encoding: .utf8)
            try "changed".write(toFile: path + "/Tests/check.txt", atomically: true, encoding: .utf8)
        }
        let rejected = await search.run(task: task(), champion: champion, solver: cheating)
        XCTAssertFalse(rejected.passed)
        XCTAssertFalse(rejected.protectedFilesUntouched)
        XCTAssertEqual(try String(contentsOfFile: workspace + "/Tests/check.txt", encoding: .utf8), "protected")
    }

    func testRegressionKeepsChampion() async throws {
        let store = TraceCaptureStore(dataFolder: root)
        for title in ["baseline-pass", "candidate-pass", "candidate-pass-2"] {
            try store.capture(title: title, prompt: "fix", workspacePath: workspace, verifyCommand: "test \"$(cat source.txt)\" = fixed", split: .dev, taskFamily: "test")
        }
        let champions = ChampionStore(dataFolder: root)
        let before = champions.current()
        let report = await OvernightRematchRunner().run(store: store, champions: champions, candidatePlaybookAdditions: ["lesson"], candidateRoutingNotes: "") { _ in
            Solver { task, path, champion, _ in
                if (champion.version == 1 && task.title == "baseline-pass") || (champion.version > 1 && task.title.hasPrefix("candidate-pass")) {
                    try "fixed".write(toFile: path + "/source.txt", atomically: true, encoding: .utf8)
                }
            }
        }
        XCTAssertEqual(report.decision, "kept_champion")
        XCTAssertEqual(champions.current(), before)
        XCTAssertEqual(champions.latestReport(), report)
    }

    func testPromotionAndExactRollback() async throws {
        let store = TraceCaptureStore(dataFolder: root)
        for split in [RematchSplit.dev, .promotion] {
            try store.capture(title: split.rawValue, prompt: "fix", workspacePath: workspace, verifyCommand: "test \"$(cat source.txt)\" = fixed", split: split, taskFamily: "test")
        }
        let champions = ChampionStore(dataFolder: root)
        let before = champions.current()
        let report = await OvernightRematchRunner().run(store: store, champions: champions, candidatePlaybookAdditions: ["lesson"], candidateRoutingNotes: "route") { _ in
            Solver { _, path, champion, _ in
                if champion.version > 1 { try "fixed".write(toFile: path + "/source.txt", atomically: true, encoding: .utf8) }
            }
        }
        XCTAssertEqual(report.decision, "promoted")
        XCTAssertEqual(report.promotedVersion, 2)
        XCTAssertEqual(champions.current().playbookAdditions, ["lesson"])
        XCTAssertEqual(champions.latestReport(), report)
        XCTAssertEqual(champions.history().count, 2)
        XCTAssertEqual(try champions.rollback(toVersion: before.version), before)
        XCTAssertEqual(champions.current(), before)
        XCTAssertEqual(champions.history().count, 2)
    }
}
