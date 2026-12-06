import XCTest
@testable import BlackTeamKit

final class MailWatchSchedulerTests: XCTestCase {
    func testMatchAddsOneInboxNoteAndNextWindowStartsAtPreviousEnd() async throws {
        let rig = try BackgroundRig(self)
        rig.engine.action = { ref, _ in ref.updateLast { $0["content"] = "\nMAIL_MATCH\nPrivate fixture digest." } }
        let watch = try rig.add("Mail watch", kind: "personal", permission: .readOnly, message: "[mail-watch]\nCheck unread mail.")
        try rig.scheduler.runNow(watch.id)
        await rig.scheduler.tick()
        await rig.finish()
        await rig.scheduler.tick()

        let first = try XCTUnwrap(rig.run(watch.id))
        let thread = try XCTUnwrap(first.threadId)
        let request = rig.backend.history.get(thread)?["messages"]?.array?.first?["content"]?.string
        XCTAssertTrue(request?.hasSuffix("received_after_iso: 2026-10-13T07:30:00Z\nreceived_before_iso: 2026-10-13T08:00:00Z") == true)
        XCTAssertEqual(rig.inbox.waiting().count, 1)
        let note = try XCTUnwrap(rig.inbox.waiting().first)
        XCTAssertEqual(note.kind, "note")
        XCTAssertEqual(note.threadId, thread)
        XCTAssertFalse(note.question.contains("Private fixture digest"))

        rig.engine.action = { ref, _ in ref.updateLast { $0["content"] = "NO_MATCH" } }
        rig.clock.advance(31 * 60)
        await rig.scheduler.tick()
        await rig.finish()

        let next = try XCTUnwrap(rig.run(watch.id))
        let nextThread = try XCTUnwrap(next.threadId)
        let nextRequest = rig.backend.history.get(nextThread)?["messages"]?.array?.first?["content"]?.string
        XCTAssertTrue(nextRequest?.hasSuffix("received_after_iso: 2026-10-13T08:00:00Z\nreceived_before_iso: 2026-10-13T08:31:00Z") == true)
        XCTAssertEqual(next.state, "done")
        XCTAssertEqual(rig.inbox.waiting().count, 1)
    }

    func testNotificationRequiresTagReadOnlyPermissionAndStructuredDigest() async throws {
        let rig = try BackgroundRig(self)
        let watch = try rig.add("Mail watch", kind: "personal", permission: .readOnly, message: "[mail-watch]\nCheck unread mail.")
        let plain = try rig.add("Ordinary Personal", kind: "personal", permission: .readOnly, message: "Check unread mail.")
        let ask = try rig.add("Ask first", kind: "personal", permission: .ask, message: "[mail-watch]\nCheck unread mail.")
        rig.engine.action = { ref, _ in ref.updateLast { $0["content"] = "\nMAIL_MATCH\n  " } }
        try rig.scheduler.runNow(watch.id)
        await rig.scheduler.tick()
        await rig.finish()
        XCTAssertEqual(rig.run(watch.id)?.state, "error")
        XCTAssertTrue(rig.inbox.all().isEmpty)

        rig.engine.action = { ref, _ in ref.updateLast { $0["content"] = "MAIL_MATCH\nFixture digest." } }
        for schedule in [plain, ask] {
            try rig.scheduler.runNow(schedule.id)
            await rig.scheduler.tick()
            await rig.finish()
            XCTAssertEqual(rig.run(schedule.id)?.state, "done")
        }
        XCTAssertTrue(rig.inbox.all().isEmpty)
    }
}
