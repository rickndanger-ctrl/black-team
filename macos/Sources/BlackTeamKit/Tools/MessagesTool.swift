import Foundation
#if os(macOS)
import AppKit
import CoreServices
#endif

extension PersonalTools {
    private enum MessagesService: String {
        case imessage, sms, rcs

        var title: String { self == .imessage ? "iMessage" : rawValue.uppercased() }

        var scriptAccounts: String {
            // RCS has no named AppleScript term in older versions of Messages.
            let service = self == .rcs ? "«constant stypsrcs»" : title
            return "every account whose service type is \(service) and enabled is true"
        }
    }

    public static let messagesBundleID =
        Bundle(path: "/System/Applications/Messages.app")?.bundleIdentifier ?? "com.apple.iChat"

    public static var messagesConnectionProbe: String {
        """
        with timeout of 15 seconds
            tell application id "\(messagesBundleID)"
                if (count of (\(MessagesService.imessage.scriptAccounts))) is 0 then error "MESSAGES_SIGN_IN_REQUIRED"
            end tell
        end timeout
        """
    }

    #if os(macOS)
    @MainActor public static func connectMessages() async -> (exitCode: Int32, stdout: String, stderr: String) {
        if NSRunningApplication.runningApplications(withBundleIdentifier: messagesBundleID).isEmpty {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            let url = URL(fileURLWithPath: "/System/Applications/Messages.app")
            do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config) }
            catch { return (1, "", "Could not open Messages.") }
        }

        let permission: OSStatus = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var target = AEDesc()
                let status = Data(messagesBundleID.utf8).withUnsafeBytes { bytes in
                    AECreateDesc(DescType(typeApplicationBundleID), bytes.baseAddress, bytes.count, &target)
                }
                guard status == noErr else { continuation.resume(returning: OSStatus(status)); return }
                defer { AEDisposeDesc(&target) }
                continuation.resume(returning: AEDeterminePermissionToAutomateTarget(
                    &target, AEEventClass(typeWildCard), AEEventID(typeWildCard), true
                ))
            }
        }
        guard permission == noErr else { return (1, "", "Messages Automation permission check returned \(permission).") }
        return await runScript(messagesConnectionProbe)
    }
    #endif

    private static func messagesRecipient(_ value: String, service: MessagesService) -> String? {
        let handle = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if service == .imessage,
           handle.range(of: #"^[A-Z0-9.!#$%&'*+/=?^_{}|~-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)+$"#,
                        options: [.regularExpression, .caseInsensitive]) != nil {
            return handle
        }

        guard handle.range(of: #"^\+?[0-9(). -]+$"#, options: .regularExpression) != nil else { return nil }
        let digits = handle.filter { ("0"..."9").contains($0) }
        guard (7...15).contains(digits.count) else { return nil }
        return handle.hasPrefix("+") ? "+" + digits : digits
    }

    static func sendMessage(_ arguments: JSONValue, approval: Tools.Ask?, runner: ScriptRunner) async -> ToolResult {
        func fail(_ message: String) -> ToolResult { ToolResult(output: message, log: nil, error: true) }

        guard let service = MessagesService(rawValue: arguments["via"]?.string ?? "imessage"),
              let address = arguments["to"]?.string,
              let recipient = messagesRecipient(address, service: service) else {
            return fail("Use one phone number or iMessage email address. SMS and RCS require a phone number.")
        }
        guard let body = arguments["body"]?.string,
              !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !body.utf8.contains(0) else {
            return fail("Enter the text to send.")
        }
        guard let approval else { return fail("Error: explicit user approval is required.") }

        let choice = await approval(ApprovalRequest(command: "Send \(service.title)\nTo: \(recipient)\nBody:\n\(body)",
                                                     description: "Approve sending this text?"))
        guard choice == "once" else { return fail("Error: text was declined.") }

        let result = await runner("""
        with timeout of 15 seconds
            tell application id "\(messagesBundleID)"
                set matchingAccounts to \(service.scriptAccounts)
                if (count of matchingAccounts) is 0 then error "MESSAGES_NO_ACCOUNT"
                set activeAccount to first item of matchingAccounts
                set targetParticipant to participant \(appleScriptString(recipient)) of activeAccount
                send \(appleScriptString(body)) to targetParticipant
            end tell
        end timeout
        return "Submitted to Messages."
        """)
        if result.exitCode == 0 {
            return ToolResult(output: "Submitted to Messages. Delivery is tracked in the Messages app.", log: "messages_send", error: false)
        }
        if result.stderr.contains("-1743") {
            return fail("Black Team needs macOS Automation permission. Press Connect for Messages in Settings and allow access. Then start a new send request.")
        }
        if result.stderr.contains("MESSAGES_NO_ACCOUNT") {
            return fail(service == .imessage
                        ? "No enabled iMessage account on this Mac. Sign in to iMessage in Messages, then press Connect for Messages in Settings."
                        : "Messages has no enabled \(service.title) account on this Mac. Check iPhone Text Message Forwarding for this Mac.")
        }
        return fail("Messages could not confirm submission. Check the conversation in Messages before trying again.")
    }
}
