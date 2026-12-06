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
    private static let integer: JSONValue = ["type": "integer"]
    private static let boolean: JSONValue = ["type": "boolean"]
    public static let schemas: [JSONValue] = [
        schema("mail_list", "List recent Mail messages, newest first. Each row starts with [id N]; pass that id to mail_read or mail_reply. query matches subject and sender; set search_body to also match message text (slower).", [
            "mailbox": string, "limit": integer, "unread_only": boolean, "query": string, "search_body": boolean,
            "received_after_iso": ["type": "string", "description": "Include mail received at or after this ISO 8601 time with timezone."],
            "received_before_iso": ["type": "string", "description": "Include mail received before this ISO 8601 time with timezone."]
        ]),
        schema("mail_read", "Read one Mail message in full. Prefer id from mail_list; otherwise give subject_or_query to read the newest match.", ["id": integer, "subject_or_query": string, "mailbox": string]),
        schema("mail_draft", "Create an email draft for review; never send it. to and cc take one address or several separated by commas.", ["to": string, "cc": string, "subject": string, "body": string], ["to", "subject", "body"]),
        schema("mail_send", "Send a new email after explicit user approval. to and cc take one address or several separated by commas.", ["to": string, "cc": string, "subject": string, "body": string], ["to", "subject", "body"]),
        schema("gmail_send", "Send a new email from the connected Gmail account through Himalaya after the user approves the exact sender, recipients, subject and body. Use plain email addresses separated by commas.", ["to": string, "cc": string, "subject": string, "body": string], ["to", "subject", "body"]),
        schema("mail_reply", "Reply to a Mail message after explicit user approval. id comes from mail_list or mail_read. body is only your new text; the original is quoted for you.", ["id": integer, "body": string, "reply_all": boolean, "mailbox": string], ["id", "body"]),
        schema("messages_send", "Send one text via Apple Messages after the user approves the exact recipient and body. Enter one phone number or iMessage email address. via defaults to imessage; choose sms or rcs when explicitly requested.", [
            "to": ["type": "string", "minLength": 1, "maxLength": 254],
            "body": ["type": "string", "minLength": 1, "maxLength": 7000],
            "via": ["type": "string", "enum": ["imessage", "sms", "rcs"]]
        ], ["to", "body"]),
        schema("calendar_add", "Create a calendar event after explicit user approval. Dates must be ISO 8601 with a timezone.", ["title": string, "start_iso": string, "end_iso": string, "calendar_name": string, "notes": string], ["title", "start_iso"]),
        schema("calendar_agenda", "List upcoming calendar events.", ["days": integer]),
        schema("reminders_list", "List open reminders.", [:]),
        schema("reminders_add", "Add a reminder.", ["title": string, "list_name": string], ["title"])
    ]
    public static let readOnlySchemas = schemas.filter { !isMutating($0["function"]?["name"]?.string ?? "") }
    public static func isPersonalTool(_ name: String) -> Bool { schemas.contains { $0["function"]?["name"]?.string == name } }
    public static func isMutating(_ name: String) -> Bool { ["mail_draft", "mail_send", "mail_reply", "gmail_send", "messages_send", "calendar_add", "reminders_add"].contains(name) }
    /// Tools that never run without the user saying yes to this exact action.
    public static func requiresApproval(_ name: String) -> Bool { ["mail_send", "mail_reply", "gmail_send", "messages_send", "calendar_add"].contains(name) }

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

    /// Addresses from "a@x.com, b@y.com"; nil when any piece is not an address.
    static func addresses(_ value: String?) -> [String]? {
        let pieces = (value ?? "").split(whereSeparator: { $0 == "," || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        for piece in pieces where !piece.contains("@") || piece.contains(" ") || piece.hasPrefix("@") || piece.hasSuffix("@") { return nil }
        return pieces
    }

    /// Opens Mail in the background when it is closed, so a mail tool never fails only because the app was not running.
    private static let mailStart = """
    if application "Mail" is not running then
        tell application "Mail" to launch
        repeat 40 times
            if application "Mail" is running then exit repeat
            delay 0.25
        end repeat
        delay 2
    end if
    """

    /// Handlers shared by the tools that look messages up. Only the newest messages of a mailbox are scanned, so a large mailbox stays fast.
    private static let mailLookup = """
    on clipped(t, n)
        if (count characters of t) > n then return text 1 thru n of t
        return t
    end clipped
    on bodyOf(m)
        try
            tell application "Mail" to return (content of m as text)
        end try
        return ""
    end bodyOf
    on subjectOf(m)
        try
            tell application "Mail" to return (subject of m as text)
        end try
        return "(no subject)"
    end subjectOf
    on boxesFor(boxName)
        tell application "Mail"
            if boxName is "INBOX" or boxName is "" then return {inbox}
            set found to {}
            repeat with mailAccount in accounts
                set found to found & (every mailbox of mailAccount whose name is boxName)
            end repeat
            return found
        end tell
    end boxesFor
    on newestOf(boxRef, n)
        tell application "Mail"
            set total to count of messages of boxRef
            if total is 0 then return {}
            if total < n then set n to total
            return messages 1 thru n of boxRef
        end tell
    end newestOf
    on findById(n, boxName)
        tell application "Mail"
            set candidates to my boxesFor(boxName)
            if boxName is "INBOX" or boxName is "" then
                repeat with mailAccount in accounts
                    set candidates to candidates & (every mailbox of mailAccount)
                end repeat
            end if
            repeat with boxRef in candidates
                try
                    set hits to (messages of boxRef whose id is n)
                    if (count of hits) > 0 then return item 1 of hits
                end try
            end repeat
        end tell
        return missing value
    end findById
    on findByQuery(q, boxName)
        tell application "Mail"
            repeat with boxRef in my boxesFor(boxName)
                set recent to my newestOf(boxRef, \(scanDepth))
                repeat with m in recent
                    if my subjectOf(m) contains q or (sender of m as text) contains q then return contents of m
                end repeat
                set scanned to 0
                repeat with m in recent
                    if my bodyOf(m) contains q then return contents of m
                    set scanned to scanned + 1
                    if scanned ≥ 120 then exit repeat
                end repeat
            end repeat
        end tell
        return missing value
    end findByQuery
    on joined(parts, separator)
        set AppleScript's text item delimiters to separator
        set t to parts as text
        set AppleScript's text item delimiters to ""
        return t
    end joined
    """
    private static let scanDepth = 400
    /// Separates the fields a lookup script hands back; it cannot occur in an address or a subject line.
    private static let fieldBreak = "\u{1F}"

    public func call(_ name: String, _ arguments: JSONValue, readOnly: Bool = false, approval: Tools.Ask? = nil) async -> ToolResult {
        guard Self.isPersonalTool(name) else { return ToolResult(output: "Error: unknown personal tool.", log: nil, error: true) }
        if readOnly && Self.isMutating(name) { return ToolResult(output: "Error: this job is read-only, so \(name) is not available.", log: nil, error: true) }
        if let refusal = ToolArguments.refusal(name, arguments, in: Self.schemas) { return ToolResult(output: refusal, log: nil, error: true) }
        if name == "messages_send" { return await Self.sendMessage(arguments, approval: approval, runner: runner) }
        if name == "gmail_send" { return await HimalayaGmail.send(arguments, approval: approval) }
        if Self.requiresApproval(name) && approval == nil {
            return ToolResult(output: "Error: explicit user approval is required.", log: nil, error: true)
        }
        func literal(_ key: String, _ fallback: String = "") -> String { Self.appleScriptString(arguments[key]?.string ?? fallback) }
        func fail(_ text: String) -> ToolResult { ToolResult(output: "Error: \(text)", log: nil, error: true) }

        // New mail: the addresses are checked before the user is asked, so the approval card never shows something that cannot be sent.
        var to: [String] = [], cc: [String] = []
        if name == "mail_draft" || name == "mail_send" {
            guard let parsedTo = Self.addresses(arguments["to"]?.string), !parsedTo.isEmpty else { return fail("`to` must be one or more email addresses separated by commas.") }
            guard let parsedCc = Self.addresses(arguments["cc"]?.string) else { return fail("`cc` must be one or more email addresses separated by commas.") }
            to = parsedTo; cc = parsedCc
        }
        // A reply: the message is looked up first, so the approval card names the real recipients and subject.
        var replySubject = ""
        if name == "mail_reply" {
            guard let id = arguments["id"]?.int, id > 0 else { return fail("`id` must be a message id from mail_list.") }
            let all = arguments["reply_all"]?.bool == true ? "true" : "false"
            let lookup = await runner("""
            \(Self.mailLookup)
            \(Self.mailStart)
            set m to my findById(\(id), \(literal("mailbox", "INBOX")))
            if m is missing value then return "NOT_FOUND"
            tell application "Mail"
                set fromAddress to ""
                try
                    set fromAddress to (reply to of m as text)
                end try
                if fromAddress is "" or fromAddress is "missing value" then set fromAddress to (sender of m as text)
                set fromAddress to extract address from fromAddress
                set others to {}
                if \(all) then
                    set mine to {}
                    repeat with mailAccount in accounts
                        set mine to mine & (email addresses of mailAccount)
                    end repeat
                    repeat with r in ((to recipients of m) & (cc recipients of m))
                        set a to (address of r as text)
                        if a is not fromAddress and a is not in mine and a is not in others then set end of others to a
                    end repeat
                end if
            end tell
            return fromAddress & (character id 31) & my subjectOf(m) & (character id 31) & my joined(others, ",")
            """)
            if lookup.exitCode != 0 { return Self.failure(name, lookup) }
            let fields = lookup.stdout.trimmingCharacters(in: .newlines).components(separatedBy: Self.fieldBreak)
            guard fields.count == 3, let sender = Self.addresses(fields[0]), sender.count == 1, let others = Self.addresses(fields[2]) else {
                return fail("no message with id \(id) was found. Call mail_list to get current ids.")
            }
            to = sender; cc = others
            let subject = fields[1].trimmingCharacters(in: .whitespaces)
            replySubject = subject.lowercased().hasPrefix("re:") ? subject : "Re: \(subject)"
        }

        if Self.isMutating(name), let approval {
            let command: String, question: String
            switch name {
            case "mail_send", "mail_draft", "mail_reply":
                let subject = name == "mail_reply" ? replySubject : (arguments["subject"]?.string ?? "")
                command = "\(name == "mail_draft" ? "Draft email" : name == "mail_reply" ? "Send reply" : "Send email")\nTo: \(to.joined(separator: ", "))\(cc.isEmpty ? "" : "\nCc: \(cc.joined(separator: ", "))")\nSubject: \(subject)\nBody:\n\(arguments["body"]?.string ?? "")"
                question = name == "mail_send" ? "Approve sending this email?" : name == "mail_reply" ? "Approve sending this reply?" : "Create this email draft for review?"
            case "calendar_add": command = "\(name) \(arguments.text())"; question = "Approve adding this calendar event?"
            default: command = "\(name) \(arguments.text())"; question = "Add this reminder?"
            }
            let choice = await approval(ApprovalRequest(command: command, description: question))
            if choice != "once" { return ToolResult(output: "Error: not approved.", log: "\(name) declined", error: true) }
        }
        func recipients(_ message: String) -> String {
            (to.map { "tell \(message) to make new to recipient at end of to recipients with properties {address:\(Self.appleScriptString($0))}" }
             + cc.map { "tell \(message) to make new cc recipient at end of cc recipients with properties {address:\(Self.appleScriptString($0))}" }).joined(separator: "\n    ")
        }
        let script: String
        switch name {
        case "mail_list":
            let iso = ISO8601DateFormatter()
            let afterValue = arguments["received_after_iso"]?.string
            let beforeValue = arguments["received_before_iso"]?.string
            let after = afterValue.flatMap { iso.date(from: $0) }
            let before = beforeValue.flatMap { iso.date(from: $0) }
            if (afterValue != nil && after == nil) || (beforeValue != nil && before == nil) {
                return fail("Mail dates must be ISO 8601 times with a timezone.")
            }
            if let after, let before, after >= before {
                return fail("received_before_iso must be later than received_after_iso.")
            }
            var dateSetup: [String] = []
            var dateChecks: [String] = []
            if after != nil || before != nil {
                dateSetup = ["set epochNow to (do shell script \"/bin/date +%s\") as integer", "set mailNow to current date"]
            }
            if let after {
                dateSetup.append("set receivedAfter to mailNow + (\(Int(after.timeIntervalSince1970)) - epochNow)")
                dateChecks.append("date received of m ≥ receivedAfter")
            }
            if let before {
                dateSetup.append("set receivedBefore to mailNow + (\(Int(before.timeIntervalSince1970)) - epochNow)")
                dateChecks.append("date received of m < receivedBefore")
            }
            let dates = dateChecks.isEmpty ? "" : " and (" + dateChecks.joined(separator: " and ") + ")"
            let limit = max(1, min(25, arguments["limit"]?.int ?? 10))
            let unread = arguments["unread_only"]?.bool == true ? "true" : "false"
            let body = arguments["search_body"]?.bool == true ? "true" : "false"
            script = """
            \(Self.mailLookup)
            \(Self.mailStart)
            \(dateSetup.joined(separator: "\n"))
            set matchesText to \(literal("query"))
            set outputLines to {}
            tell application "Mail"
                repeat with boxRef in my boxesFor(\(literal("mailbox", "INBOX")))
                    repeat with m in my newestOf(boxRef, \(Self.scanDepth))
                        if (\(unread) is false or read status of m is false)\(dates) then
                            set subjectText to my subjectOf(m)
                            set fromText to (sender of m as text)
                            set hit to (matchesText is "" or subjectText contains matchesText or fromText contains matchesText)
                            if not hit and \(body) then set hit to (my bodyOf(m) contains matchesText)
                            if hit then
                                set readLabel to "Unread"
                                if read status of m then set readLabel to "Read"
                                set end of outputLines to "[id " & (id of m as text) & "] " & subjectText & " | " & fromText & " | " & (date received of m as text) & " | " & readLabel & " | " & my clipped(my bodyOf(m), 180)
                                if (count outputLines) ≥ \(limit) then exit repeat
                            end if
                        end if
                    end repeat
                    if (count outputLines) ≥ \(limit) then exit repeat
                end repeat
            end tell
            if outputLines is {} then return "No matching messages."
            return my joined(outputLines, linefeed)
            """
        case "mail_read":
            let id = arguments["id"]?.int ?? 0
            let query = arguments["subject_or_query"]?.string ?? ""
            guard id > 0 || !query.isEmpty else { return fail("give `id` (from mail_list) or `subject_or_query`.") }
            script = """
            \(Self.mailLookup)
            \(Self.mailStart)
            set boxName to \(literal("mailbox", "INBOX"))
            set q to \(Self.appleScriptString(query))
            set m to missing value
            if \(id) > 0 then set m to my findById(\(id), boxName)
            if m is missing value and q is not "" then set m to my findByQuery(q, boxName)
            if m is missing value then return "No matching message."
            tell application "Mail"
                set toText to ""
                try
                    set toText to my joined(address of every to recipient of m, ", ")
                end try
                set ccText to ""
                try
                    set ccText to my joined(address of every cc recipient of m, ", ")
                end try
                set headerText to "ID: " & (id of m as text) & linefeed & "Subject: " & my subjectOf(m) & linefeed & "From: " & (sender of m as text) & linefeed & "To: " & toText
                if ccText is not "" then set headerText to headerText & linefeed & "Cc: " & ccText
                set headerText to headerText & linefeed & "Date: " & (date received of m as text) & linefeed & "Mailbox: " & (name of mailbox of m as text)
            end tell
            return headerText & linefeed & linefeed & my clipped(my bodyOf(m), 8000)
            """
        case "mail_draft":
            script = """
            \(Self.mailStart)
            tell application "Mail"
                set draftMessage to make new outgoing message with properties {subject:\(literal("subject")), content:\(literal("body")), visible:true}
                \(recipients("draftMessage"))
                save draftMessage
                activate
            end tell
            return "Draft opened in Mail for review."
            """
        case "mail_send":
            script = """
            \(Self.mailStart)
            tell application "Mail"
                set outgoingMessage to make new outgoing message with properties {subject:\(literal("subject")), content:\(literal("body")), visible:false}
                \(recipients("outgoingMessage"))
                send outgoingMessage
            end tell
            return "Message sent to \(to.joined(separator: ", "))."
            """
        case "mail_reply":
            script = """
            \(Self.mailLookup)
            \(Self.mailStart)
            set m to my findById(\(arguments["id"]?.int ?? 0), \(literal("mailbox", "INBOX")))
            if m is missing value then error "The message is no longer available."
            set quotedLines to {}
            repeat with p in paragraphs of my clipped(my bodyOf(m), 6000)
                set end of quotedLines to "> " & p
            end repeat
            tell application "Mail"
                set fullBody to \(literal("body")) & linefeed & linefeed & "On " & (date received of m as text) & ", " & (sender of m as text) & " wrote:" & linefeed & my joined(quotedLines, linefeed)
                set outgoingMessage to make new outgoing message with properties {subject:\(Self.appleScriptString(replySubject)), content:fullBody, visible:false}
                \(recipients("outgoingMessage"))
                send outgoingMessage
            end tell
            return "Reply sent to \(to.joined(separator: ", "))."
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
        if result.exitCode != 0 { return Self.failure(name, result) }
        return ToolResult(output: result.stdout.trimmingCharacters(in: .whitespacesAndNewlines), log: name, error: false)
    }

    /// What the model is told when a script fails: a missing permission is named as one, anything else is shown as it is.
    private static func failure(_ name: String, _ result: (exitCode: Int32, stdout: String, stderr: String)) -> ToolResult {
        let app = name.hasPrefix("mail_") ? "Mail" : (name.hasPrefix("calendar_") ? "Calendar" : "Reminders")
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.contains("-1743") || detail.localizedCaseInsensitiveContains("not authorized") || detail.localizedCaseInsensitiveContains("not permitted") || detail.localizedCaseInsensitiveContains("not allowed to send") {
            return ToolResult(output: "Black Team is not allowed to control \(app) yet. Tell the user to press Connect for \(app) in Black Team's Tools & workspace page, or to turn on \(app) under Black Team Agent in System Settings > Privacy & Security > Automation. Then try again.", log: nil, error: true)
        }
        return ToolResult(output: "Error accessing \(app): \(detail.isEmpty ? "the request timed out" : detail)", log: nil, error: true)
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
                DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: timer)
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
