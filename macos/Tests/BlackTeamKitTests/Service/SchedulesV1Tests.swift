import XCTest
@testable import BlackTeamKit

final class SchedulesV1Tests: XCTestCase {
    func testScheduleProposalIsOnlyADraft() async throws {
        let rig = try BackgroundRig(self)
        let root = rig.fixture.files.dir
        let tools = try Tools(workspace: root, artifacts: root + "/art", undoDir: root + "/undo", home: root, useRtk: false)
        let result = await tools.call("schedule_task", ["name": "Morning", "message": "Check in", "kind": "chat", "when": "daily at 07:00"])
        XCTAssertFalse(result.error)
        let draft = try XCTUnwrap(ScheduleDraft.extract(from: result.output))
        XCTAssertEqual(draft.when, .daily(hour: 7, minute: 0))
        XCTAssertEqual(draft.permission, .ask)
        XCTAssertTrue(rig.store.list().isEmpty)
        XCTAssertTrue(result.output.contains("Create Schedule"))
        let unattended = try Tools(workspace: root, artifacts: root + "/art", undoDir: root + "/undo", home: root, useRtk: false, unattended: .ask)
        XCTAssertFalse(unattended.schemaList.contains { $0["function"]?["name"]?.string == "schedule_task" })
        let refused = await unattended.call("schedule_task", [:])
        XCTAssertTrue(refused.error)
    }

    func testBackendScheduleAndInbox() async throws {
        let rig = try BackgroundRig(self)
        let schedule = try rig.backend.saveSchedule(name: "Rematch", message: "", kind: "rematch", when: .daily(hour: 7, minute: 0), permission: .ask)
        XCTAssertEqual(schedule.message, "Overnight Rematch")
        XCTAssertEqual(rig.backend.schedulesSnapshot().schedules.count, 1)
        XCTAssertFalse(try rig.backend.setScheduleEnabled(id: schedule.id, enabled: false).enabled)
        try rig.scheduler.runNow(schedule.id)
        await rig.scheduler.tick()
        try await rig.waitFor("rematch") { rig.run(schedule.id)?.finished != nil }
        XCTAssertEqual(rig.run(schedule.id)?.state, "done")
        let note = try XCTUnwrap(rig.backend.schedulesSnapshot().inbox.first { $0.kind == "note" })
        XCTAssertTrue(note.question.contains("Morning Level-Up Diff"))
        try rig.backend.dismissInboxNote(id: note.id)
        XCTAssertEqual(rig.inbox.get(note.id)?.state, "answered")
        try rig.backend.deleteSchedule(id: schedule.id)
        XCTAssertTrue(rig.backend.schedulesSnapshot().schedules.isEmpty)
    }
}
