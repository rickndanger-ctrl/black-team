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
    func testSendRequiresApprovalAndReadOnlyBlocks() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "sent", "") }
        let args: JSONValue = ["to": "rick@example.com", "subject": "Hello", "body": "Exact body"]
        let missing = await tools.call("mail_send", args)
        XCTAssertTrue(missing.error)
        let denied = await tools.call("mail_send", args, approval: { request in
            XCTAssertTrue(request.command.contains("To: rick@example.com"))
            XCTAssertTrue(request.command.contains("Subject: Hello"))
            XCTAssertTrue(request.command.contains("Exact body"))
            return "deny"
        })
        XCTAssertTrue(denied.error)
        let blocked = await tools.call("mail_send", args, readOnly: true, approval: { _ in "once" })
        XCTAssertTrue(blocked.error)
        XCTAssertEqual(recorder.count, 0)
        let sent = await tools.call("mail_send", args, approval: { _ in "once" })
        XCTAssertFalse(sent.error)
        XCTAssertTrue(recorder.last.contains("send outgoingMessage"))
        XCTAssertTrue(PersonalTools.isMutating("mail_send"))
    }

    func testCalendarAddEscapingAndReadOnly() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "added", "") }
        let args: JSONValue = ["title": .string("Quote \"hi\"\nNext"), "start_iso": "2026-12-04T12:00:00Z", "notes": .string("a\nb")]
        let blocked = await tools.call("calendar_add", args, readOnly: true, approval: { _ in "once" })
        XCTAssertTrue(blocked.error)
        XCTAssertEqual(recorder.count, 0)
        let added = await tools.call("calendar_add", args, approval: { _ in "once" })
        XCTAssertFalse(added.error)
        XCTAssertTrue(recorder.last.contains("linefeed"))
        XCTAssertTrue(recorder.last.contains("3600"))
        XCTAssertTrue(PersonalTools.isMutating("calendar_add"))
    }

    func testMailReadNeedsIdOrQueryAndUsesId() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "ok", "") }
        let empty = await tools.call("mail_read", [:])
        XCTAssertTrue(empty.error)
        XCTAssertEqual(recorder.count, 0)
        let byId = await tools.call("mail_read", ["id": 643])
        XCTAssertFalse(byId.error)
        XCTAssertTrue(recorder.last.contains("my findById(643,"))
        let listed = await tools.call("mail_list", [:])
        XCTAssertFalse(listed.error)
        XCTAssertTrue(recorder.last.contains("\"[id \""))
    }

    func testRecipientsAreCheckedAndCcIsAdded() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "ok", "") }
        let bad = await tools.call("mail_send", ["to": "not an address", "subject": "s", "body": "b"], approval: { _ in XCTFail("asked"); return "once" })
        XCTAssertTrue(bad.error)
        XCTAssertEqual(recorder.count, 0)
        let sent = await tools.call("mail_send", ["to": "a@example.com, b@example.com", "cc": "c@example.com", "subject": "s", "body": "b"], approval: { request in
            XCTAssertTrue(request.command.contains("To: a@example.com, b@example.com"))
            XCTAssertTrue(request.command.contains("Cc: c@example.com"))
            return "once"
        })
        XCTAssertFalse(sent.error)
        XCTAssertEqual(recorder.last.components(separatedBy: "make new to recipient").count - 1, 2)
        XCTAssertEqual(recorder.last.components(separatedBy: "make new cc recipient").count - 1, 1)
    }

    func testReplyLooksUpThenAsksThenSends() async {
        let recorder = Recorder()
        let tools = PersonalTools { script in
            recorder.record(script)
            return script.contains("send outgoingMessage") ? (0, "sent", "") : (0, "ann@example.com\u{1F}Lunch plans\u{1F}bob@example.com\n", "")
        }
        let args: JSONValue = ["id": 7, "body": "See you there", "reply_all": true]
        let missing = await tools.call("mail_reply", args)
        XCTAssertTrue(missing.error)
        let blocked = await tools.call("mail_reply", args, readOnly: true, approval: { _ in "once" })
        XCTAssertTrue(blocked.error)
        XCTAssertEqual(recorder.count, 0)
        let denied = await tools.call("mail_reply", args, approval: { request in
            XCTAssertTrue(request.command.contains("To: ann@example.com"))
            XCTAssertTrue(request.command.contains("Cc: bob@example.com"))
            XCTAssertTrue(request.command.contains("Subject: Re: Lunch plans"))
            XCTAssertTrue(request.command.contains("See you there"))
            return "deny"
        })
        XCTAssertTrue(denied.error)
        XCTAssertEqual(recorder.count, 1)
        XCTAssertFalse(recorder.last.contains("send outgoingMessage"))
        let sent = await tools.call("mail_reply", args, approval: { _ in "once" })
        XCTAssertFalse(sent.error)
        XCTAssertTrue(recorder.last.contains("send outgoingMessage"))
        XCTAssertTrue(recorder.last.contains("\"Re: Lunch plans\""))
        XCTAssertTrue(PersonalTools.requiresApproval("mail_reply"))
    }

    func testReplyToUnknownMessageNeverAsks() async {
        let tools = PersonalTools { _ in (0, "NOT_FOUND", "") }
        let result = await tools.call("mail_reply", ["id": 9, "body": "x"], approval: { _ in XCTFail("asked"); return "once" })
        XCTAssertTrue(result.error)
        XCTAssertTrue(result.output.contains("mail_list"))
    }

    /// Dumps every generated script to BT_SCRIPT_DUMP so they can be syntax-checked with osacompile.
    func testDumpScripts() async throws {
        guard let folder = ProcessInfo.processInfo.environment["BT_SCRIPT_DUMP"] else { throw XCTSkip("set BT_SCRIPT_DUMP to dump scripts") }
        let recorder = Recorder()
        let tools = PersonalTools { script in recorder.record(script); return (0, "ann@example.com\u{1F}Lunch\u{1F}", "") }
        let calls: [(String, JSONValue)] = [
            ("mail_list", ["query": "a", "unread_only": true, "search_body": true]), ("mail_read", ["id": 1, "subject_or_query": "a"]),
            ("mail_draft", ["to": "a@example.com", "cc": "b@example.com", "subject": "s", "body": "b\nc"]),
            ("mail_send", ["to": "a@example.com", "subject": "s", "body": "b"]), ("mail_reply", ["id": 1, "body": "b", "reply_all": true])
        ]
        var index = 0
        for (name, args) in calls {
            let before = recorder.count
            _ = await tools.call(name, args, approval: { _ in "once" })
            XCTAssertGreaterThan(recorder.count, before, name)
            index += 1
            try recorder.last.write(toFile: "\(folder)/\(index)-\(name).applescript", atomically: true, encoding: .utf8)
        }
    }

    /// Reads real mail: runs only when BT_LIVE_MAIL=1, never sends or changes anything.
    func testLiveMailRead() async throws {
        guard ProcessInfo.processInfo.environment["BT_LIVE_MAIL"] == "1" else { throw XCTSkip("set BT_LIVE_MAIL=1 to read real mail") }
        let tools = PersonalTools()
        let listed = await tools.call("mail_list", ["limit": 3])
        XCTAssertFalse(listed.error, listed.output)
        let rows = listed.output.split(separator: "\n").filter { $0.hasPrefix("[id ") }
        XCTAssertFalse(rows.isEmpty)
        let id = Int(rows[0].dropFirst(4).prefix { $0.isNumber }) ?? 0
        XCTAssertGreaterThan(id, 0)
        let read = await tools.call("mail_read", ["id": .number(Double(id))])
        XCTAssertFalse(read.error, read.output)
        XCTAssertTrue(read.output.hasPrefix("ID: \(id)\nSubject: "))
        XCTAssertTrue(read.output.contains("\nFrom: ") && read.output.contains("\nMailbox: "))
        // The reply is looked up for real and then declined, so nothing is sent.
        final class Seen: @unchecked Sendable { var command = "" }
        let seen = Seen()
        let reply = await tools.call("mail_reply", ["id": .number(Double(id)), "body": "test"], approval: { request in seen.command = request.command; return "deny" })
        XCTAssertEqual(reply.output, "Error: not approved.")
        XCTAssertTrue(seen.command.contains("To: ") && seen.command.contains("@") && seen.command.contains("Subject: Re: "))
        let searched = await tools.call("mail_list", ["query": "zzqqxxnotthere", "search_body": true])
        XCTAssertEqual(searched.output, "No matching messages.")
        print("LIVE rows=\(rows.count) readChars=\(read.output.count) replyCardOK=\(seen.command.contains("To: "))")
    }
}
