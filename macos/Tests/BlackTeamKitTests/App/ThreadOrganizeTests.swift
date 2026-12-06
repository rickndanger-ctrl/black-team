import XCTest
@testable import BlackTeamKit

// Pinning a conversation and moving it between projects, from the sidebar's menu.
final class ThreadOrganizeTests: XCTestCase {
    func backend() throws -> (BackendFixture, Backend) {
        let fixture = try BackendFixture(self)
        let work = fixture.files.dir + "/work"
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: false)
        try fixture.rewriteConfig { $0.workspace = work }
        return (fixture, try fixture.make())
    }

    func saved(_ backend: Backend, _ title: String) throws -> String {
        let thread = backend.history.create(title)
        try backend.history.save(thread)
        return try XCTUnwrap(thread["id"]?.string)
    }

    func testPinAndUnpinAreSavedAndSurviveARestart() async throws {
        let (fixture, backend) = try backend()
        let id = try saved(backend, "Keep me handy")
        XCTAssertEqual(backend.threads().first { $0.id == id }?.pinned, false)
        try backend.setThreadPinned(id, pinned: true)
        XCTAssertEqual(backend.threads().first { $0.id == id }?.pinned, true)
        await backend.shutdown()
        let restarted = try fixture.make()
        XCTAssertEqual(restarted.threads().first { $0.id == id }?.pinned, true, "a pinned conversation must still load and stay pinned")
        try restarted.setThreadPinned(id, pinned: false)
        XCTAssertEqual(restarted.threads().first { $0.id == id }?.pinned, false)
        XCTAssertNil(restarted.history.get(id)?["pinned"])
        XCTAssertThrowsError(try restarted.setThreadPinned(newID(), pinned: true)) { assertMatch(messageOf($0), "not found") }
    }

    func testMoveIntoAProjectOutAgainAndIntoAnother() async throws {
        let (fixture, backend) = try backend()
        let id = try saved(backend, "Loose thread")
        let a = try backend.createProject(name: "First"), b = try backend.createProject(name: "Second")
        XCTAssertNil(backend.threads().first { $0.id == id }?.project)
        try backend.moveThread(id, toProject: a.id)
        XCTAssertEqual(backend.threads().first { $0.id == id }?.project, a.id)
        try backend.moveThread(id, toProject: b.id)
        XCTAssertEqual(backend.threads().first { $0.id == id }?.project, b.id)
        XCTAssertThrowsError(try backend.moveThread(id, toProject: newID())) { assertMatch(messageOf($0), "no longer exists") }
        XCTAssertEqual(backend.threads().first { $0.id == id }?.project, b.id, "a refused move leaves the conversation where it was")
        await backend.shutdown()
        let restarted = try fixture.make()
        XCTAssertEqual(restarted.threads().first { $0.id == id }?.project, b.id)
        try restarted.moveThread(id, toProject: nil)
        XCTAssertNil(restarted.threads().first { $0.id == id }?.project)
        XCTAssertNil(restarted.history.get(id)?["project"])
    }

    func testACloudConversationDoesNotGoIntoAProjectKeptOnThisMac() throws {
        let (_, backend) = try backend()
        let project = try backend.createProject(name: "Private")
        XCTAssertFalse(project.cloudAllowed)
        var thread = backend.history.create("Sent to a cloud model")
        thread = thread.setting("privacy", "cloud")
        try backend.history.save(thread)
        let id = try XCTUnwrap(thread["id"]?.string)
        XCTAssertThrowsError(try backend.moveThread(id, toProject: project.id)) { assertMatch(messageOf($0), "kept on this Mac only") }
        XCTAssertNil(backend.threads().first { $0.id == id }?.project)
    }
}
