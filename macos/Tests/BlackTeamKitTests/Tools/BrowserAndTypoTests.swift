import XCTest
@testable import BlackTeamKit

/// Covers the read-only policy gate on `browser`, the extended `BrowserCommand` dispatch through a mock
/// `BrowserBridge.shared.handler`, and the fuzzy "Did you mean" typo recovery on `read_file`/`edit_file`.
final class BrowserAndTypoTests: XCTestCase {
    var scratch = ""
    var undoDir: String { scratch + "/state/engine/undo" }

    override func setUpWithError() throws {
        let base = try XCTUnwrap(PathUtil.realpath(NSTemporaryDirectory()))
        scratch = base + "/bt-browser-typo-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    }
    override func tearDown() {
        try? FileManager.default.removeItem(atPath: scratch)
        BrowserBridge.shared.handler = nil
    }

    func folder(_ prefix: String) throws -> String {
        let path = scratch + "/" + prefix + "-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
    func workspace() throws -> (dir: String, artifacts: String) { (try folder("ws"), try folder("art")) }
    func tools(_ dir: String, _ artifacts: String, browserReadOnly: Bool = false) throws -> Tools {
        try Tools(workspace: dir, artifacts: artifacts, undoDir: undoDir, home: scratch, useRtk: false, browserReadOnly: browserReadOnly)
    }
    func put(_ path: String, _ text: String) throws { try text.write(toFile: path, atomically: false, encoding: .utf8) }
    func assertMatch(_ text: String, _ pattern: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(text.range(of: pattern, options: .regularExpression), "\(text) !~ \(pattern)", file: file, line: line)
    }

    // MARK: Read-only policy gate

    func testReadOnlyModeRejectsChangingBrowserActionsAtDispatch() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art, browserReadOnly: true)
        BrowserBridge.shared.handler = { command in "handled:\(command.action)" }

        for action in ["click", "click_ref", "type", "fill_ref", "eval"] {
            var args: [String: JSONValue] = ["action": .string(action)]
            if action == "eval" { args["script"] = "1" }
            if action == "click_ref" || action == "fill_ref" { args["ref"] = 1 }
            let r = await t.callDesktop("browser", .object(args))
            XCTAssertTrue(r.error, "\(action) should be rejected in read-only mode")
            assertMatch(r.output, "read-only")
        }
    }

    func testReadOnlyModeAllowsTheReadOnlyBrowserActions() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art, browserReadOnly: true)
        BrowserBridge.shared.handler = { command in "handled:\(command.action)" }

        for (action, extra) in [("open", ["url": JSONValue.string("https://example.com")]), ("read", [:]), ("snapshot", [:]),
                                 ("search", ["query": .string("cats")]), ("open_many", ["urls": .array([.string("https://example.com")])]),
                                 ("tabs", [:])] {
            var args = extra
            args["action"] = .string(action)
            let r = await t.callDesktop("browser", .object(args))
            XCTAssertFalse(r.error, "\(action) should be allowed in read-only mode, got: \(r.output)")
            assertMatch(r.output, "handled:\(action)")
        }
    }

    func testReadOnlyModeAlsoRejectsComputer() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art, browserReadOnly: true)
        let r = await t.callDesktop("computer", ["action": "list_windows"])
        XCTAssertTrue(r.error)
        assertMatch(r.output, "read-only")
    }

    // MARK: BrowserCommand dispatch through a mock bridge

    func testBrowserCommandDispatchForNewActions() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        var seen: [BrowserCommand] = []
        BrowserBridge.shared.handler = { command in seen.append(command); return "ok:\(command.action)" }

        var r = await t.callDesktop("browser", ["action": "search", "query": "swift concurrency"])
        XCTAssertEqual(r.output, "ok:search")
        XCTAssertEqual(seen.last?.query, "swift concurrency")

        r = await t.callDesktop("browser", ["action": "click_ref", "ref": 3, "snapshot_id": "7", "tab_id": "tab-2"])
        XCTAssertEqual(r.output, "ok:click_ref")
        XCTAssertEqual(seen.last?.ref, 3)
        XCTAssertEqual(seen.last?.snapshotId, "7")
        XCTAssertEqual(seen.last?.tabId, "tab-2")

        r = await t.callDesktop("browser", ["action": "fill_ref", "ref": 1, "text": "hello", "submit": true])
        XCTAssertEqual(r.output, "ok:fill_ref")
        XCTAssertEqual(seen.last?.ref, 1)
        XCTAssertEqual(seen.last?.text, "hello")
        XCTAssertEqual(seen.last?.submit, true)

        r = await t.callDesktop("browser", ["action": "open_many", "urls": ["https://a.example", "https://b.example"]])
        XCTAssertEqual(r.output, "ok:open_many")
        XCTAssertEqual(seen.last?.urls, ["https://a.example", "https://b.example"])

        r = await t.callDesktop("browser", ["action": "tabs"])
        XCTAssertEqual(r.output, "ok:tabs")

        r = await t.callDesktop("browser", ["action": "close", "tab_id": "tab-3"])
        XCTAssertEqual(r.output, "ok:close")
        XCTAssertEqual(seen.last?.tabId, "tab-3")
    }

    // MARK: Fuzzy typo recovery

    func testReadFileSuggestsCloseFilenameOnTypo() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        try put(dir + "/README.md", "hello\n")
        let r = await t.call("read", ["path": "Readem.md"])
        XCTAssertTrue(r.error)
        assertMatch(r.output, "No such file or folder")
        assertMatch(r.output, "Did you mean")
        assertMatch(r.output, "README\\.md")
    }

    func testEditFileSuggestsCloseFilenameOnTypo() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        try put(dir + "/README.md", "hello\n")
        let r = await t.call("edit", ["path": "READEM.md", "old": "hello", "new": "world"])
        XCTAssertTrue(r.error)
        assertMatch(r.output, "Did you mean")
        assertMatch(r.output, "README\\.md")
    }

    func testFuzzyFileCandidatesIgnoresFarMatches() async throws {
        let (dir, _) = try workspace()
        try put(dir + "/README.md", "hello\n")
        try put(dir + "/completely-unrelated-name.txt", "x\n")
        let candidates = Tools.fuzzyFileCandidates(for: "Readme.m", in: dir)
        XCTAssertTrue(candidates.contains("README.md"))
        XCTAssertFalse(candidates.contains("completely-unrelated-name.txt"))
    }
}
