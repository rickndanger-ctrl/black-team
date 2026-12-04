import Foundation

/// Local personal tools. The runner is injectable so callers can exercise scripts without opening apps.
public struct PersonalTools: Sendable {
    public typealias ScriptRunner = @Sendable (String) async -> (exitCode: Int32, stdout: String, stderr: String)
    private let runner: ScriptRunner
    public init(runner: @escaping ScriptRunner = PersonalTools.runScript) { self.runner = runner }

    private static func schema(_ name: String, _ description: String, _ properties: [String: JSONValue], _ required: [String] = []) -> JSONValue {
        ["type": "function", "function": ["name": .string(name), "description": .string(description), "parameters": ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) })]]]
    }
    private static let string: JSONValue = ["type": "string", "minLength": 1]
    public static let schemas: [JSONValue] = [
        schema("mail_list", "List recent Mail messages.", ["mailbox": string, "limit": ["type": "integer"], "unread_only": ["type": "boolean"], "query": string]),
        schema("mail_read", "Read a matching Mail message.", ["subject_or_query": string, "mailbox": string], ["subject_or_query"]),
        schema("mail_draft", "Create an email draft for review; never send it.", ["to": string, "subject": string, "body": string], ["to", "subject", "body"]),
        schema("mail_send", "Send email after explicit user approval.", ["to": string, "subject": string, "body": string], ["to", "subject", "body"]),
        schema("messages_send", "Send one text via Apple Messages after the user approves the exact recipient and body. Enter one phone number or iMessage email address. via defaults to imessage; choose sms or rcs when explicitly requested.", [
            "to": ["type": "string", "minLength": 1, "maxLength": 254],
            "body": ["type": "string", "minLength": 1, "maxLength": 7000],
            "via": ["type": "string", "enum": ["imessage", "sms", "rcs"]]
        ], ["to", "body"]),
        schema("calendar_add", "Create a calendar event after explicit user approval. Dates must be ISO 8601 with a timezone.", ["title": string, "start_iso": string, "end_iso": string, "calendar_name": string, "notes": string], ["title", "start_iso"]),
        schema("calendar_agenda", "List upcoming calendar events.", ["days": ["type": "integer"]]),
        schema("reminders_list", "List open reminders.", [:]),
        schema("reminders_add", "Add a reminder.", ["title": string, "list_name": string], ["title"])
    ]
    public static let readOnlySchemas = schemas.filter { !isMutating($0["function"]?["name"]?.string ?? "") }
    public static func isPersonalTool(_ name: String) -> Bool { schemas.contains { $0["function"]?["name"]?.string == name } }
    public static func isMutating(_ name: String) -> Bool { ["mail_draft", "mail_send", "messages_send", "calendar_add", "reminders_add"].contains(name) }

    /// A literal expressed as quoted chunks and character constants; no user text becomes code.
    public static func appleScriptString(_ value: String) -> String {
        var parts: [String] = [], chunk = ""
        func flush() { if !chunk.isEmpty { parts.append("\"" + chunk + "\""); chunk = "" } }
        for ch in value {
            switch ch {
            case "\\": chunk += "\\\\"
            case "\"": chunk += "\\\""
            case "\n": flush(); parts.append("linefeed")
            case "\r": flush(); parts.append("return")
            default: chunk.append(ch)
            }
        }
        flush()
        return parts.isEmpty ? "\"\"" : "(" + parts.joined(separator: " & ") + ")"
    }

    public func call(_ name: String, _ arguments: JSONValue, readOnly: Bool = false, approval: Tools.Ask? = nil) async -> ToolResult {
        guard Self.isPersonalTool(name) else { return ToolResult(output: "Error: unknown personal tool.", log: nil, error: true) }
        if readOnly && Self.isMutating(name) { return ToolResult(output: "Error: this job is read-only, so \(name) is not available.", log: nil, error: true) }
        if let refusal = ToolArguments.refusal(name, arguments, in: Self.schemas) { return ToolResult(output: refusal, log: nil, error: true) }
        if name == "messages_send" { return await Self.sendMessage(arguments, approval: approval, runner: runner) }
        let mandatoryApproval = name == "mail_send" || name == "calendar_add"
        if mandatoryApproval && approval == nil {
            return ToolResult(output: "Error: explicit user approval is required.", log: nil, error: true)
        }
        if Self.isMutating(name), let approval {
            let command: String
            if name == "mail_send" {
                command = "Send email\nTo: \(arguments["to"]?.string ?? "")\nSubject: \(arguments["subject"]?.string ?? "")\nBody:\n\(arguments["body"]?.string ?? "")"
            } else { command = "\(name) \(arguments.text())" }
            let choice = await approval(ApprovalRequest(command: command, description: name == "mail_send" ? "Approve sending this email?" : name == "calendar_add" ? "Approve adding this calendar event?" : name == "mail_draft" ? "Create this email draft for review?" : "Add this reminder?"))
            if choice != "once" { return ToolResult(output: "Error: not approved.", log: "\(name) declined", error: true) }
        }
        func literal(_ key: String, _ fallback: String = "") -> String { Self.appleScriptString(arguments[key]?.string ?? fallback) }
        let script: String
        switch name {
        case "mail_list", "mail_read":
            let mailbox = literal("mailbox", "INBOX")
            let query = name == "mail_read" ? literal("subject_or_query") : literal("query")
            let limit = name == "mail_read" ? 1 : max(1, min(25, arguments["limit"]?.int ?? 10))
            let unread = arguments["unread_only"]?.bool == true ? "true" : "false"
            let detail = name == "mail_read" ? "set rowText to \"Subject: \" & (subject of m as text) & linefeed & \"From: \" & (sender of m as text) & linefeed & \"Date: \" & (date received of m as text) & linefeed & my clipped(content of m as text, 4000)" : "set rowText to (subject of m as text) & \" | \" & (sender of m as text) & \" | \" & (date received of m as text) & \" | \" & readLabel & \" | \" & my clipped(content of m as text, 180)"
            script = """
            on clipped(t, n)
                if (count characters of t) > n then return text 1 thru n of t
                return t
            end clipped
            if application "Mail" is not running then error "MAIL_NOT_RUNNING"
            set matchesText to \(query)
            set boxName to \(mailbox)
            set outputLines to {}
            tell application "Mail"
                if boxName is "INBOX" then
                    set boxes to {inbox}
                else
                    set boxes to {}
                    repeat with mailAccount in accounts
                        set boxes to boxes & (every mailbox of mailAccount whose name is boxName)
                    end repeat
                end if
                repeat with boxRef in boxes
                    set recentMessages to messages of boxRef
                    repeat with m in recentMessages
                        if (\(unread) is false or read status of m is false) then
                            if matchesText is "" or subject of m contains matchesText or sender of m contains matchesText or content of m contains matchesText then
                                set readLabel to "Unread"
                                if read status of m then set readLabel to "Read"
                                \(detail)
                                set end of outputLines to (((count outputLines) + 1) as text) & ". " & rowText
                                if (count outputLines) ≥ \(limit) then exit repeat
                            end if
                        end if
                    end repeat
                    if (count outputLines) ≥ \(limit) then exit repeat
                end repeat
            end tell
            if outputLines is {} then return "No matching messages."
            set AppleScript's text item delimiters to linefeed
            return outputLines as text
            """
        case "mail_draft":
            script = """
            if application "Mail" is not running then error "MAIL_NOT_RUNNING"
            tell application "Mail"
                set draftMessage to make new outgoing message with properties {subject:\(literal("subject")), content:\(literal("body")), visible:true}
                tell draftMessage to make new to recipient at end of to recipients with properties {address:\(literal("to"))}
                save draftMessage
                activate
            end tell
            return "Draft opened in Mail for review."
            """
        case "mail_send":
            script = """
            if application "Mail" is not running then error "MAIL_NOT_RUNNING"
            tell application "Mail"
                set outgoingMessage to make new outgoing message with properties {subject:\(literal("subject")), content:\(literal("body")), visible:false}
                tell outgoingMessage to make new to recipient at end of to recipients with properties {address:\(literal("to"))}
                send outgoingMessage
            end tell
            return "Message sent."
            """
        case "calendar_add":
            let formatter = ISO8601DateFormatter()
            func parseDate(_ value: String) -> Date? {
                formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let date = formatter.date(from: value) { return date }
                formatter.formatOptions = [.withInternetDateTime]
                return formatter.date(from: value)
            }
            guard let start = parseDate(arguments["start_iso"]?.string ?? "") else { return ToolResult(output: "Error: start_iso must be an ISO 8601 date with timezone.", log: nil, error: true) }
            let end: Date
            if let endText = arguments["end_iso"]?.string {
                guard let parsed = parseDate(endText), parsed > start else { return ToolResult(output: "Error: end_iso must be a valid ISO 8601 date after start_iso.", log: nil, error: true) }
                end = parsed
            } else { end = start.addingTimeInterval(3600) }
            let target = arguments["calendar_name"]?.string == nil ? "first calendar whose writable is true" : "calendar \(literal("calendar_name"))"
            script = """
            set epochNow to (do shell script "date +%s") as integer
            set startDate to (current date) + (\(Int(start.timeIntervalSince1970)) - epochNow)
            set endDate to startDate + \(Int(end.timeIntervalSince(start)))
            tell application "Calendar"
                set targetCalendar to \(target)
                tell targetCalendar to make new event with properties {summary:\(literal("title")), start date:startDate, end date:endDate, description:\(literal("notes"))}
            end tell
            return "Event added."
            """
        case "calendar_agenda":
            let days = max(1, min(30, arguments["days"]?.int ?? 7))
            script = """
            set startDate to current date
            set endDate to startDate + \(days) * days
            set outputLines to {}
            tell application "Calendar"
                repeat with cal in calendars
                    set foundEvents to (every event of cal whose start date ≥ startDate and start date < endDate)
                    repeat with ev in foundEvents
                        set end of outputLines to ((start date of ev as text) & " | " & (summary of ev as text) & " | " & (name of cal as text))
                    end repeat
                end repeat
            end tell
            if outputLines is {} then return "No upcoming events."
            set AppleScript's text item delimiters to linefeed
            return outputLines as text
            """
        case "reminders_list":
            script = """
            set outputLines to {}
            tell application "Reminders"
                repeat with reminderList in lists
                    set openItems to (every reminder of reminderList whose completed is false)
                    repeat with itemRef in openItems
                        set end of outputLines to ((name of reminderList as text) & " | " & (name of itemRef as text))
                    end repeat
                end repeat
            end tell
            if outputLines is {} then return "No open reminders."
            set AppleScript's text item delimiters to linefeed
            return outputLines as text
            """
        default:
            let target = arguments["list_name"]?.string == nil ? "default list" : "list \(literal("list_name"))"
            script = """
            tell application "Reminders"
                tell \(target) to make new reminder with properties {name:\(literal("title"))}
            end tell
            return "Reminder added."
            """
        }
        let result = await runner(script)
        if result.exitCode != 0 {
            let app = name.hasPrefix("mail_") ? "Mail" : (name.hasPrefix("calendar_") ? "Calendar" : "Reminders")
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if detail.contains("MAIL_NOT_RUNNING") || detail.contains("-1743") || detail.localizedCaseInsensitiveContains("not authorized") || detail.localizedCaseInsensitiveContains("not permitted") {
                return ToolResult(output: "Open \(app), then enable Black Team's access to \(app) in System Settings > Privacy & Security > Automation. Try again.", log: nil, error: true)
            }
            return ToolResult(output: "Error accessing \(app): \(detail.isEmpty ? "the request failed or timed out" : detail)", log: nil, error: true)
        }
        return ToolResult(output: result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), log: name, error: false)
    }

    public static func runScript(_ script: String) async -> (exitCode: Int32, stdout: String, stderr: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process(), out = Pipe(), err = Pipe()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", script]
                process.standardOutput = out; process.standardError = err
                do { try process.run() } catch { continuation.resume(returning: (1, "", error.localizedDescription)); return }
                let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timer)
                // Drain both pipes concurrently so large results cannot block the child.
                let group = DispatchGroup()
                final class Buffer: @unchecked Sendable { var data = Data() }
                let stdout = Buffer(), stderr = Buffer()
                group.enter(); DispatchQueue.global().async { stdout.data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                group.enter(); DispatchQueue.global().async { stderr.data = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                process.waitUntilExit(); timer.cancel(); group.wait()
                continuation.resume(returning: (process.terminationStatus, String(data: stdout.data, encoding: .utf8) ?? "", String(data: stderr.data, encoding: .utf8) ?? ""))
            }
        }
    }
}
