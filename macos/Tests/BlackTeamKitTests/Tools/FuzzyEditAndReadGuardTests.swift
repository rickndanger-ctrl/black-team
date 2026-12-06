import XCTest
@testable import BlackTeamKit

/// The tolerant `edit` tiers and the opt-in read-before-overwrite / read-dedup guards.
/// Both guards default to off, so the older tool tests keep their exact behaviour.
final class FuzzyEditAndReadGuardTests: XCTestCase {
    var scratch = ""
    var undoDir: String { scratch + "/state/engine/undo" }

    override func setUpWithError() throws {
        let base = try XCTUnwrap(PathUtil.realpath(NSTemporaryDirectory()))
        scratch = base + "/bt-fuzzy-guard-test-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(atPath: scratch) }

    func folder(_ prefix: String) throws -> String {
        let path = scratch + "/" + prefix + "-" + UUID().uuidString.prefix(8)
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        return path
    }
    func workspace() throws -> (dir: String, artifacts: String) { (try folder("ws"), try folder("art")) }
    func tools(_ dir: String, _ artifacts: String, enforceReadBeforeOverwrite: Bool = false, dedupRepeatedReads: Bool = false) throws -> Tools {
        try Tools(workspace: dir, artifacts: artifacts, undoDir: undoDir, home: scratch, useRtk: false,
                  enforceReadBeforeOverwrite: enforceReadBeforeOverwrite, dedupRepeatedReads: dedupRepeatedReads)
    }
    func put(_ path: String, _ text: String) throws { try text.write(toFile: path, atomically: false, encoding: .utf8) }
    func get(_ path: String) throws -> String { try String(contentsOfFile: path, encoding: .utf8) }
    func assertMatch(_ text: String, _ pattern: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(text.range(of: pattern, options: .regularExpression), "\(text) !~ \(pattern)", file: file, line: line)
    }

    // MARK: Fuzzy edit tiers

    func testIdenticalOldAndNewAreRejected() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        try put(dir + "/same.txt", "alpha\nbeta\n")
        let r = await t.call("edit", ["path": "same.txt", "old": "alpha", "new": "alpha"])
        XCTAssertTrue(r.error)
        assertMatch(r.output, "identical")
        XCTAssertEqual(try get(dir + "/same.txt"), "alpha\nbeta\n")
    }

    func testCRLFNormalizationKeepsTheFilesLineEndings() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)

        try put(dir + "/crlf.txt", "one\r\ntwo\r\n")
        var r = await t.call("edit", ["path": "crlf.txt", "old": "one\ntwo", "new": "ONE\nTWO"])
        XCTAssertFalse(r.error, r.output)
        assertMatch(r.output, "matched crlf")
        XCTAssertEqual(try get(dir + "/crlf.txt"), "ONE\r\nTWO\r\n")

        try put(dir + "/lf.txt", "one\ntwo\n")
        r = await t.call("edit", ["path": "lf.txt", "old": "one\r\ntwo", "new": "ONE\r\nTWO"])
        XCTAssertFalse(r.error, r.output)
        assertMatch(r.output, "matched crlf")
        XCTAssertEqual(try get(dir + "/lf.txt"), "ONE\nTWO\n")
    }

    func testIndentationShiftReindentsReplacementAndRejectsAmbiguousWindows() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)

        try put(dir + "/app.py", "class Foo:\n    def bar(self):\n        return 1\n    def baz(self):\n        return 2\n")
        let r = await t.call("edit", ["path": "app.py", "old": "def bar(self):\n    return 1", "new": "def bar(self):\n    return 99"])
        XCTAssertFalse(r.error, r.output)
        assertMatch(r.output, "matched indentation")
        XCTAssertEqual(try get(dir + "/app.py"), "class Foo:\n    def bar(self):\n        return 99\n    def baz(self):\n        return 2\n")

        let twice = "    def bar(self):\n        return 1\n    def bar(self):\n        return 1\n"
        try put(dir + "/dup.txt", twice)
        let ambiguous = await t.call("edit", ["path": "dup.txt", "old": "def bar(self):\n    return 1", "new": "def bar(self):\n    return 2"])
        XCTAssertTrue(ambiguous.error)
        assertMatch(ambiguous.output, "matches 2 places")
        XCTAssertEqual(try get(dir + "/dup.txt"), twice)
    }

    func testSmartQuotesAndEmDashNormalizeCleanly() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        try put(dir + "/typo.txt", "let greeting = \u{201C}hello\u{201D} \u{2014} it\u{2019}s fine\u{2026}\n")
        let r = await t.call("edit", [
            "path": "typo.txt",
            "old": "let greeting = \"hello\" -- it's fine...",
            "new": "let greeting = \"hi\" -- it's great...",
        ])
        XCTAssertFalse(r.error, r.output)
        assertMatch(r.output, "matched unicode")
        XCTAssertEqual(try get(dir + "/typo.txt"), "let greeting = \"hi\" -- it's great...\n")
    }

    func testSecondConsecutiveMissShowsNumberedContext() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        try put(dir + "/notes.txt", "alpha\nbeta\ngamma\ndelta\n")

        let first = await t.call("edit", ["path": "notes.txt", "old": "nothing matches here", "new": "x"])
        XCTAssertTrue(first.error)
        assertMatch(first.output, "not found")
        XCTAssertFalse(first.output.contains("Context around L"))

        let second = await t.call("edit", ["path": "notes.txt", "old": "gamma is gone", "new": "y"])
        XCTAssertTrue(second.error)
        assertMatch(second.output, "not found")
        assertMatch(second.output, "Context around L3:")
        assertMatch(second.output, "1\\|alpha")
        assertMatch(second.output, "4\\|delta")
    }

    // MARK: Opt-in read guards

    func testReadBeforeOverwriteBlocksBlindAndStaleOverwrites() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art, enforceReadBeforeOverwrite: true)
        try put(dir + "/guard.txt", "one\n")

        var r = await t.call("write", ["path": "guard.txt", "content": "two\n"])
        XCTAssertTrue(r.error)
        assertMatch(r.output, "have not read it")
        XCTAssertEqual(try get(dir + "/guard.txt"), "one\n")

        r = await t.call("read", ["path": "guard.txt"])
        XCTAssertFalse(r.error, r.output)
        r = await t.call("write", ["path": "guard.txt", "content": "two\n"])
        XCTAssertFalse(r.error, r.output)
        assertMatch(r.output, "Overwrote")
        XCTAssertEqual(try get(dir + "/guard.txt"), "two\n")

        try put(dir + "/guard.txt", "three\n")  // changed outside this Tools instance
        r = await t.call("write", ["path": "guard.txt", "content": "four\n"])
        XCTAssertTrue(r.error)
        assertMatch(r.output, "modified on disk")
        XCTAssertEqual(try get(dir + "/guard.txt"), "three\n")

        r = await t.call("write", ["path": "fresh.txt", "content": "new\n"])
        XCTAssertFalse(r.error, r.output)
        XCTAssertEqual(try get(dir + "/fresh.txt"), "new\n")
    }

    func testRepeatedReadsAreDedupedAndResetRestoresFullContent() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art, dedupRepeatedReads: true)
        try put(dir + "/lines.txt", "a\nb\nc\n")

        let first = await t.call("read", ["path": "lines.txt"])
        XCTAssertEqual(first.output, "1|a\n2|b\n3|c\n(lines 1-3 of 3.)")
        let secondRead = await t.call("read", ["path": "lines.txt"])
        assertMatch(secondRead.output, "\\[Unchanged since earlier read in this context: lines\\.txt lines 1-3 of 3\\.")
        XCTAssertFalse(secondRead.output.contains("1|a"))

        let otherRange = await t.call("read", ["path": "lines.txt", "start": 2, "lines": 1])
        XCTAssertEqual(otherRange.output, "2|b\n(lines 2-2 of 3. Next: start=3.)")

        t.resetReadDedup()
        let third = await t.call("read", ["path": "lines.txt"])
        XCTAssertEqual(third.output, first.output)
    }

    func testBothGuardsDefaultToOff() async throws {
        let (dir, art) = try workspace()
        let t = try tools(dir, art)
        try put(dir + "/plain.txt", "one\n")

        let blind = await t.call("write", ["path": "plain.txt", "content": "two\n"])
        XCTAssertFalse(blind.error, blind.output)
        let first = await t.call("read", ["path": "plain.txt"])
        let again = await t.call("read", ["path": "plain.txt"])
        XCTAssertEqual(first.output, again.output)
    }
}
