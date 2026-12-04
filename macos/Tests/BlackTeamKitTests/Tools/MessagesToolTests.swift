import XCTest
@testable import BlackTeamKit

final class MessagesToolTests: XCTestCase {
    private let args: JSONValue = ["to": "+1 (202) 555-0147", "body": .string("He said \"hi\"\nSee you soon.")]

    func testTextRequiresOneTimeApprovalOfExactRecipientAndBody() async {
        let recorder = PersonalToolsTests.Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "Submitted to Messages.", "") }

        let unavailable = await tools.call("messages_send", args)
        XCTAssertTrue(unavailable.output.contains("approval"))

        let denied = await tools.call("messages_send", args, approval: { request in
            XCTAssertEqual(request.command, "Send iMessage\nTo: +12025550147\nBody:\nHe said \"hi\"\nSee you soon.")
            XCTAssertEqual(recorder.count, 0)
            return "deny"
        })
        XCTAssertTrue(denied.error)
        XCTAssertEqual(recorder.count, 0)

        let submitted = await tools.call("messages_send", args, approval: { _ in "once" })
        XCTAssertFalse(submitted.error)
        XCTAssertTrue(submitted.output.hasPrefix("Submitted to Messages."))
        XCTAssertEqual(recorder.count, 1)
        XCTAssertTrue(recorder.last.contains("\"He said \\\"hi\\\"\" & linefeed & \"See you soon.\""))
        XCTAssertTrue(recorder.last.contains("participant (\"+12025550147\")"))
    }

    #if os(macOS)
    func testMessagesConnectionAndSendScriptsCompileWithoutExecution() async {
        func check(_ source: String) {
            var error: NSDictionary?
            XCTAssertTrue(NSAppleScript(source: source)?.compileAndReturnError(&error) == true, "\(String(describing: error))")
        }
        check(PersonalTools.messagesConnectionProbe)
        let recorder = PersonalToolsTests.Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "", "") }
        for service in ["imessage", "sms", "rcs"] {
            let submitted = await tools.call("messages_send", args.setting("via", .string(service)), approval: { _ in "once" })
            XCTAssertFalse(submitted.error)
            check(recorder.last)
        }
    }
    #endif

    func testReadOnlyAndAmbiguousRecipientsNeverReachApprovalOrMessages() async {
        let recorder = PersonalToolsTests.Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "", "") }
        let approval: Tools.Ask = { _ in
            XCTFail("A blocked action must stop before approval.")
            return "once"
        }

        let readOnly = await tools.call("messages_send", args, readOnly: true, approval: approval)
        XCTAssertTrue(readOnly.output.contains("read-only"))
        XCTAssertFalse(PersonalTools.readOnlySchemas.contains { $0["function"]?["name"]?.string == "messages_send" })

        for recipient in ["Someone", "+12025550147, +12025550148", "+12025550147\nOther", "user@example.net+12025550148"] {
            let invalid = await tools.call("messages_send", args.setting("to", .string(recipient)), approval: approval)
            XCTAssertTrue(invalid.output.contains("one phone number or iMessage email address"), recipient)
        }

        let invalidService = await tools.call("messages_send", args.setting("via", "anything"), approval: approval)
        XCTAssertTrue(invalidService.error)
        XCTAssertEqual(recorder.count, 0)
    }

    func testCarrierSendReportsPermissionFailureWithoutRetrying() async {
        let recorder = PersonalToolsTests.Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (1, "", "Not authorized (-1743)") }

        let failed = await tools.call("messages_send", args.setting("via", "sms"), approval: { request in
            XCTAssertTrue(request.command.hasPrefix("Send SMS\n"))
            return "once"
        })
        XCTAssertTrue(failed.error)
        XCTAssertTrue(failed.output.contains("Connect for Messages"))
        XCTAssertEqual(recorder.count, 1)
        XCTAssertTrue(recorder.last.contains("service type is SMS"))
    }
}
