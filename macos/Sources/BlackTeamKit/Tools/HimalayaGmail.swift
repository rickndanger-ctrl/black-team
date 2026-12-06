import Foundation

/// The existing Mini 2 Himalaya v3 account. Its Keychain command is invoked only by Himalaya.
enum HimalayaGmail {
    struct Account: Equatable, Sendable {
        let executable: String
        let config: String
        let sender: String
    }

    enum Submission: Sendable { case accepted, keychainUnavailable, uncertain }
    typealias Submit = @Sendable (Account, Data) async -> Submission

    static func configuredAccount() -> Account? {
        let executable = "/opt/homebrew/bin/himalaya"
        let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/himalaya/config.toml").path
        guard isExecutableFile(executable), let text = try? String(contentsOfFile: config, encoding: .utf8),
              let sender = sender(in: text) else { return nil }
        return Account(executable: executable, config: config, sender: sender)
    }

    /// Read only the known literal headers in the local v3 config. Never expand or return credential commands.
    static func sender(in config: String) -> String? {
        let lines = config.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = lines.firstIndex(of: "[accounts.gmail]") else { return nil }
        let account = lines.dropFirst(start + 1).prefix { !$0.hasPrefix("[") }
        func literal(_ key: String) -> String? {
            let prefix = NSRegularExpression.escapedPattern(for: key)
            let pattern = "^" + prefix + #"\s*=\s*"([^"\\]+)"\s*(?:#.*)?$"#
            guard let expression = try? NSRegularExpression(pattern: pattern) else { return nil }
            let matches = account.compactMap { line -> String? in
                let range = NSRange(line.startIndex..., in: line)
                guard let match = expression.firstMatch(in: line, range: range),
                      let value = Range(match.range(at: 1), in: line) else { return nil }
                return String(line[value])
            }
            return matches.count == 1 ? matches.first : nil
        }
        guard literal("smtp.server") == "smtps://smtp.gmail.com:465",
              let from = literal("smtp.sasl.plain.username"), validMailbox(from),
              from.lowercased().hasSuffix("@gmail.com"), literal("imap.sasl.plain.username") == from else { return nil }
        return from
    }

    private static func validMailbox(_ address: String) -> Bool {
        address.utf8.count <= 254 && address.range(
            of: #"\A[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#,
            options: .regularExpression
        ) != nil
    }

    static func send(_ arguments: JSONValue, approval: Tools.Ask?,
                     account: @Sendable () -> Account? = configuredAccount,
                     submit: Submit = submitMessage) async -> ToolResult {
        func fail(_ text: String) -> ToolResult { ToolResult(output: "Error: \(text)", log: nil, error: true) }
        guard let approval else { return fail("Explicit user approval is required.") }
        guard let configured = account() else { return fail("The Gmail account is unavailable in Himalaya on this Mac.") }
        guard let to = PersonalTools.addresses(arguments["to"]?.string), !to.isEmpty,
              let cc = PersonalTools.addresses(arguments["cc"]?.string), (to + cc).allSatisfy(validMailbox),
              let subject = arguments["subject"]?.string, !subject.isEmpty, subject.utf8.count <= 512,
              subject.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              let body = arguments["body"]?.string, !body.isEmpty else {
            return fail("Use plain email addresses, a subject on one line, and a message body.")
        }
        let copy = cc.isEmpty ? "" : "\nCc: \(cc.joined(separator: ", "))"
        let preview = "Send Gmail email\nFrom: \(configured.sender)\nTo: \(to.joined(separator: ", "))\(copy)\nSubject: \(subject)\nBody:\n\(body)"
        guard preview.utf16.count <= 7600 else { return fail("Shorten the message so it fits in the approval card.") }
        guard await approval(ApprovalRequest(command: preview, description: "Approve sending this email through Gmail?")) == "once" else {
            return ToolResult(output: "Error: not approved.", log: "gmail_send declined", error: true)
        }
        guard account() == configured else { return fail("The Gmail account changed. Ask the user before starting another send.") }
        switch await submit(configured, message(from: configured.sender, to: to, cc: cc, subject: subject, body: body)) {
        case .accepted:
            return ToolResult(output: "Gmail accepted the email for delivery.", log: "gmail_send", error: false)
        case .keychainUnavailable:
            return fail("Himalaya could not unlock the Gmail credential in macOS Keychain. Check the Keychain access prompt and wait for a new send request.")
        case .uncertain:
            return fail("Himalaya could not confirm the send. Check Gmail Sent before requesting another attempt.")
        }
    }

    private static func message(from: String, to: [String], cc: [String], subject: String, body: String) -> Data {
        // RFC 2047 encoded words are limited to 75 characters and may not split a UTF-8 scalar.
        var words: [String] = [], chunk = Data()
        func flush() {
            if !chunk.isEmpty { words.append("=?UTF-8?B?\(chunk.base64EncodedString())?="); chunk.removeAll() }
        }
        for scalar in subject.unicodeScalars {
            let bytes = Data(String(scalar).utf8)
            if chunk.count + bytes.count > 42 { flush() }
            chunk.append(bytes)
        }
        flush()

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var headers = [
            "From: \(from)",
            "To: " + to.joined(separator: ",\r\n "),
            "Subject: " + words.joined(separator: "\r\n "),
            "Date: " + formatter.string(from: Date()),
            "MIME-Version: 1.0",
            "Content-Type: text/plain; charset=UTF-8",
            "Content-Transfer-Encoding: base64"
        ]
        if !cc.isEmpty { headers.insert("Cc: " + cc.joined(separator: ",\r\n "), at: 2) }
        let normalized = body.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        let encoded = Data(normalized.utf8).base64EncodedString(options: [.lineLength64Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return Data((headers.joined(separator: "\r\n") + "\r\n\r\n" + encoded + "\r\n").utf8)
    }

    private static func submitMessage(_ account: Account, _ message: Data) async -> Submission {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: runSubmission(account, message))
            }
        }
    }

    private static func runSubmission(_ account: Account, _ message: Data) -> Submission {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appendingPathComponent("black-team-gmail-" + UUID().uuidString)
        let draft = scratch.appendingPathComponent("message")
        do {
            try files.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: scratch) }
            guard files.createFile(atPath: draft.path, contents: message, attributes: [.posixPermissions: 0o600]) else { return .uncertain }
            let input = try FileHandle(forReadingFrom: draft)
            defer { try? input.close() }

            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: account.executable)
            process.arguments = ["--config", account.config, "--account", "gmail", "--backend", "smtp",
                                 "--log-level", "off", "message", "send", "--no-save"]
            process.environment = localEnvironment()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let timer = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: timer)
            let diagnostic = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            timer.cancel()
            if process.terminationStatus == 0 { return .accepted }
            if diagnostic.contains("Secret command error") || diagnostic.contains("security failed with exit status") { return .keychainUnavailable }
        } catch {}
        return .uncertain
    }
}
