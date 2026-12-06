import XCTest
@testable import BlackTeamKit

final class HimalayaGmailTests: XCTestCase {
    private static let configuration = """
    [accounts.gmail]
    imap.sasl.plain.username = "sender@gmail.com"
    smtp.server = "smtps://smtp.gmail.com:465"
    smtp.sasl.plain.username = "sender@gmail.com"
    smtp.sasl.plain.password.command = ["never-invoked"]
    """

    private let account = HimalayaGmail.Account(executable: "/fixture/himalaya", config: "/fixture/config.toml", sender: "sender@gmail.com")

    private actor Capture {
        var preview = ""
        var submissions: [Data] = []
        func presented(_ preview: String) { self.preview = preview }
        func submitted(_ data: Data) { submissions.append(data) }
    }

    func testOnlyTheFixedMatchingGmailAccountIsRecognized() {
        XCTAssertEqual(HimalayaGmail.sender(in: Self.configuration), "sender@gmail.com")
        XCTAssertNil(HimalayaGmail.sender(in: Self.configuration.replacingOccurrences(of: "smtp.gmail.com", with: "smtp.example.test")))
        XCTAssertNil(HimalayaGmail.sender(in: Self.configuration.replacingOccurrences(of: "imap.sasl.plain.username = \"sender@gmail.com\"", with: "imap.sasl.plain.username = \"other@gmail.com\"")))
        XCTAssertTrue(PersonalTools.requiresApproval("gmail_send"))
        XCTAssertFalse(PersonalTools.readOnlySchemas.contains { $0["function"]?["name"]?.string == "gmail_send" })
    }

    func testADeclinedOrInjectedSendNeverSubmits() async {
        let account = self.account
        let text: JSONValue = ["to": "recipient@example.test", "subject": "Subject", "body": "Message"]
        let denied = await HimalayaGmail.send(text, approval: { _ in "deny" }, account: { account },
                                            submit: { _, _ in XCTFail("Submitted without approval"); return .accepted })
        XCTAssertTrue(denied.error)
        let injected = text.setting("subject", "Subject\r\nBcc: wrong@example.test")
        let rejected = await HimalayaGmail.send(injected, approval: { _ in XCTFail("Offered injected headers"); return "once" }, account: { account },
                                              submit: { _, _ in XCTFail("Submitted injected headers"); return .accepted })
        XCTAssertTrue(rejected.error)
    }

    func testApprovalShowsExactEmailAndSubmitsOneWireMessage() async throws {
        let account = self.account
        let capture = Capture()
        let sent = await HimalayaGmail.send(["to": "recipient@example.test", "cc": "copy@example.test",
                                            "subject": "Café", "body": "Hello 🌿\nSecond line"],
                                           approval: { request in await capture.presented(request.command); return "once" },
                                           account: { account },
                                           submit: { supplied, data in
                                               XCTAssertEqual(supplied, account)
                                               await capture.submitted(data)
                                               return .accepted
                                           })
        XCTAssertFalse(sent.error)
        let preview = await capture.preview
        XCTAssertEqual(preview, "Send Gmail email\nFrom: sender@gmail.com\nTo: recipient@example.test\nCc: copy@example.test\nSubject: Café\nBody:\nHello 🌿\nSecond line")
        let submissions = await capture.submissions
        XCTAssertEqual(submissions.count, 1)
        let wire = String(decoding: try XCTUnwrap(submissions.first), as: UTF8.self)
        XCTAssertTrue(wire.contains("From: sender@gmail.com\r\nTo: recipient@example.test\r\nCc: copy@example.test"))
        let encoded = try XCTUnwrap(wire.components(separatedBy: "\r\n\r\n").last)
        let decoded = try XCTUnwrap(Data(base64Encoded: encoded, options: .ignoreUnknownCharacters))
        XCTAssertEqual(String(decoding: decoded, as: UTF8.self), "Hello 🌿\r\nSecond line")
    }
}
