import XCTest
@testable import BlackTeamKit

final class PersonalMailWindowTests: XCTestCase {
    func testInvalidAndReversedWindowsAreRejectedBeforeAccessingMail() async {
        let recorder = PersonalToolsTests.Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "", "") }
        for args: JSONValue in [
            ["received_after_iso": "after lunch"],
            ["received_after_iso": "2026-12-04T16:00:00Z", "received_before_iso": "2026-12-04T15:30:00Z"],
        ] {
            let outcome = await tools.call("mail_list", args, readOnly: true)
            XCTAssertTrue(outcome.error)
        }
        XCTAssertEqual(recorder.count, 0)
    }

    func testScheduledMailListUsesInclusiveStartAndExclusiveEnd() async {
        let recorder = PersonalToolsTests.Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "No matching messages.", "") }
        let outcome = await tools.call("mail_list", [
            "received_after_iso": "2026-12-04T15:30:00Z", "received_before_iso": "2026-12-04T16:00:00Z",
        ], readOnly: true)
        XCTAssertFalse(outcome.error)
        XCTAssertEqual(recorder.count, 1)
        XCTAssertTrue(recorder.last.contains("date received of m ≥ receivedAfter"))
        XCTAssertTrue(recorder.last.contains("date received of m < receivedBefore"))
        #if os(macOS)
        var error: NSDictionary?
        XCTAssertTrue(NSAppleScript(source: recorder.last)?.compileAndReturnError(&error) == true, "\(String(describing: error))")
        #endif
    }

    func testPersonalPromptDistinguishesSendingFromHistoryAndEnablesApproval() {
        let interactive = Engine.personalPrompt(toolNames: ["messages_send"], summaryOnly: false)
        XCTAssertTrue(interactive.contains("Use messages_send for a text"))
        XCTAssertTrue(interactive.contains("approval card"))
        XCTAssertTrue(interactive.contains("no text history"))

        let scheduled = Engine.personalPrompt(toolNames: ["mail_list", "mail_read"], summaryOnly: true)
        XCTAssertFalse(scheduled.contains("messages_send"))
        XCTAssertTrue(scheduled.contains("Keep mail contents local"))
    }
}
