import XCTest
@testable import BlackTeamKit

final class PowerPackTests: XCTestCase {
    func testSyntaxChecks() throws {
        let dir = makeTemporaryFolder(self)
        func check(_ name: String, _ text: String) throws -> String? {
            let path = dir + "/" + name
            try text.write(toFile: path, atomically: true, encoding: .utf8)
            return SyntaxCheck.check(path: path)
        }
        XCTAssertNil(try check("ok.py", "print('ok')\n"))
        XCTAssertNil(try check("ok.json", "{\"ok\": true}"))
        XCTAssertNotNil(try check("bad.py", "if True print('bad')\n"))
        XCTAssertNotNil(try check("f.py", "f\"{1\\\\2}\"\n"))
        XCTAssertNotNil(try check("bad.json", "{bad}"))
    }

    func testNearbyLines() async throws {
        let dir = makeTemporaryFolder(self)
        try "first\nlet usefulValue = 4\nlast\n".write(toFile: dir + "/a.txt", atomically: true, encoding: .utf8)
        let tools = try Tools(workspace: dir, artifacts: dir + "/artifacts", undoDir: dir + "/undo", home: dir)
        let result = await tools.call("edit", ["path": "a.txt", "old": "let usefulValue = 5", "new": "x"])
        XCTAssertTrue(result.output.contains("L2: let usefulValue = 4"))
    }

    func testSyntaxGateRepairs() async throws {
        let fixture = engineFixture(); try fixture.setUpWithError(); defer { fixture.tearDown() }
        let s = try fixture.setup(); let seen = Seen()
        try await fixture.run(s, fakeModel([
            Step(calls: [("write", ["path": "a.py", "content": "if True print(1)\n"])]),
            Step(text: "Done."),
            Step(calls: [("edit", ["path": "a.py", "old": "if True print(1)", "new": "print(1)"])]),
            Step(text: "Fixed.")
        ], seen: seen))
        XCTAssertEqual(s.reply["content"], "Fixed.")
        XCTAssertTrue(seen[2].text().contains("Syntax verification failed"))
    }

    func testVerifyGateRepairsAndStops() async throws {
        let fixture = engineFixture(); try fixture.setUpWithError(); defer { fixture.tearDown() }
        let s = try fixture.setup(); try fixture.put(s.dir + "/.blackteam.json", "{\"verify_cmd\":\"test -f pass\"}")
        try await fixture.run(s, fakeModel([
            Step(calls: [("write", ["path": "a.txt", "content": "hello"])]), Step(text: "Done."),
            Step(calls: [("write", ["path": "pass", "content": "yes"])]), Step(text: "Verified.")
        ]))
        XCTAssertEqual(s.reply["content"], "Verified.")
        let t = try fixture.setup(); try fixture.put(t.dir + "/.blackteam.json", "{\"verify_cmd\":\"false\"}")
        try await fixture.run(t, fakeModel([
            Step(calls: [("write", ["path": "a.txt", "content": "hello"])]),
            Step(text: "Done."), Step(text: "Done again."), Step(text: "All good.")
        ]))
        XCTAssertTrue((t.reply["content"]?.string ?? "").contains("Verification failed (unverified)"))
        XCTAssertFalse((t.reply["content"]?.string ?? "").contains("All good"))
    }
}

/// An EngineTests used as a helper: Linux's XCTest has no plain XCTestCase() initializer.
private func engineFixture() -> EngineTests {
    #if os(Linux)
    EngineTests(name: "fixture", testClosure: { _ in })
    #else
    EngineTests()
    #endif
}
