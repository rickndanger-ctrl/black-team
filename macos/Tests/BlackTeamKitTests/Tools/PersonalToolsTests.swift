import XCTest
@testable import BlackTeamKit

final class PersonalToolsTests: XCTestCase {
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var scripts: [String] = []
        func record(_ script: String) { lock.lock(); scripts.append(script); lock.unlock() }
        var last: String { lock.lock(); defer { lock.unlock() }; return scripts.last ?? "" }
        var count: Int { lock.lock(); defer { lock.unlock() }; return scripts.count }
    }

    func testEscaping() {
        XCTAssertEqual(PersonalTools.appleScriptString("a\"b\\c\nreturn 1\r"), "(\"a\\\"b\\\\c\" & linefeed & \"return 1\" & return)")
        XCTAssertEqual(PersonalTools.appleScriptString(""), "\"\"")
    }

    func testToolsAndReadOnlyDispatch() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "mock result", "") }
        let cases: [(String, JSONValue)] = [
            ("mail_list", ["query": "hello", "limit": 50]),
            ("mail_read", ["subject_or_query": "hello"]),
            ("mail_draft", ["to": "a@example.com", "subject": "Hello", "body": "Draft"]),
            ("calendar_agenda", ["days": 60]),
            ("reminders_list", [:]),
            ("reminders_add", ["title": "Buy tea", "list_name": "Home"])
        ]
        for (name, args) in cases {
            let result = await tools.call(name, args)
            XCTAssertFalse(result.error, name)
            XCTAssertEqual(result.output, "mock result")
            if name == "mail_list" { XCTAssertTrue(recorder.last.contains("≥ 25")) }
            if name == "calendar_agenda" { XCTAssertTrue(recorder.last.contains("30 * days")) }
            if name == "mail_draft" {
                XCTAssertTrue(recorder.last.contains("make new outgoing message"))
                XCTAssertFalse(recorder.last.lowercased().contains("send"))
            }
            let before = recorder.count
            let readonly = await tools.call(name, args, readOnly: true)
            XCTAssertEqual(readonly.error, PersonalTools.isMutating(name), name)
            XCTAssertEqual(recorder.count, before + (PersonalTools.isMutating(name) ? 0 : 1), name)
        }
    }

    func testUntrustedTextStaysInLiteral() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "ok", "") }
        _ = await tools.call("reminders_add", ["title": .string("x\"\nend tell\n\\")])
        XCTAssertTrue(recorder.last.contains("\"x\\\"\" & linefeed & \"end tell\" & linefeed & \"\\\\\""))
    }

    func testApprovalAndPermissionFailure() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (1, "", "Not authorized (-1743)") }
        let blocked = await tools.call("reminders_add", ["title": "Task"], approval: { _ in "deny" })
        XCTAssertTrue(blocked.error)
        XCTAssertEqual(recorder.count, 0)
        let failed = await tools.call("mail_list", [:])
        XCTAssertTrue(failed.error)
        XCTAssertTrue(failed.output.contains("System Settings"))
    }
}
