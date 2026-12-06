import Foundation
#if canImport(Darwin)
import Darwin

// Test support for PresetGuardTests: a stand-in model server on 127.0.0.1 that records every request,
// and a runner that starts a harness in a real terminal, in a throwaway home, with only loopback
// network allowed. Nothing here reads or writes the person's own harness settings.

/// Answers model calls with a short streaming "Hello." and keeps every request it gets.
/// Speaks OpenAI chat completions, OpenAI Responses and Anthropic Messages.
final class HarnessCaptureServer {
    struct Request {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
        /// A request that asks the model for an answer, not a model list or a token count.
        var isModelCall: Bool {
            let p = path.split(separator: "?").first.map(String.init) ?? path
            return method == "POST" && !p.hasSuffix("/count_tokens")
                && (p.hasSuffix("/messages") || p.hasSuffix("/chat/completions") || p.hasSuffix("/responses"))
        }
    }

    private(set) var port: UInt16 = 0
    private var listener: Int32 = -1
    private let lock = NSLock()
    private var recorded: [Request] = []

    var requests: [Request] { lock.lock(); defer { lock.unlock() }; return recorded }
    var modelCalls: [Request] { requests.filter(\.isModelCall) }

    init() throws {
        listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw CaptureError("socket failed") }
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, size) }
        }
        guard bound == 0, listen(listener, 32) == 0 else { close(listener); throw CaptureError("bind/listen failed") }
        var length = size
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        port = UInt16(bigEndian: address.sin_port)
        let fd = listener
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                Thread.detachNewThread { self?.serve(client) }
            }
        }
    }

    deinit { stop() }

    func stop() {
        if listener >= 0 { shutdown(listener, SHUT_RDWR); close(listener); listener = -1 }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        let reader = SocketReader(fd)
        guard let head = reader.head() else { return }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ").map(String.init) ?? []
        guard parts.count >= 2 else { return }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        var body = Data()
        if headers["transfer-encoding"]?.lowercased() == "chunked" {
            while let sizeLine = reader.line(), let size = Int(sizeLine.split(separator: ";").first ?? "", radix: 16) {
                if size == 0 { _ = reader.line(); break }
                guard let chunk = reader.exactly(size) else { break }
                body.append(chunk)
                _ = reader.line()
            }
        } else if let length = Int(headers["content-length"] ?? ""), length > 0 {
            body = reader.exactly(length) ?? Data()
        }
        let request = Request(method: parts[0], path: parts[1], headers: headers, body: body)
        lock.lock(); recorded.append(request); lock.unlock()
        respond(fd, request)
    }

    private func respond(_ fd: Int32, _ request: Request) {
        let path = request.path.split(separator: "?").first.map(String.init) ?? request.path
        let json = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        let model = json["model"] as? String ?? "m"
        let stream = json["stream"] as? Bool ?? false
        let reply = "Hello."
        if request.method == "GET" {
            if path.hasSuffix("/models") {
                return send(fd, 200, "application/json", text(["object": "list", "data": [["id": model, "object": "model", "owned_by": "local"]],
                                                               "models": [["name": model, "model": model]]]))
            }
            if path.hasSuffix("/props") { return send(fd, 200, "application/json", text(["default_generation_settings": ["n_ctx": 32768]])) }
            return send(fd, 404, "application/json", "{}")
        }
        if request.method != "POST" { return send(fd, 200, "text/plain", "") }
        if path.hasSuffix("/messages/count_tokens") { return send(fd, 200, "application/json", text(["input_tokens": 10])) }
        if path.hasSuffix("/messages") {
            let id = "msg_" + UUID().uuidString.prefix(12)
            let usage: [String: Any] = ["input_tokens": 10, "output_tokens": 2]
            if !stream {
                return send(fd, 200, "application/json", text(["id": id, "type": "message", "role": "assistant", "model": model,
                    "content": [["type": "text", "text": reply]], "stop_reason": "end_turn", "stop_sequence": NSNull(), "usage": usage]))
            }
            func event(_ type: String, _ data: [String: Any]) -> String { "event: \(type)\ndata: \(text(data.merging(["type": type]) { a, _ in a }))\n\n" }
            return sse(fd, [
                event("message_start", ["message": ["id": id, "type": "message", "role": "assistant", "model": model, "content": [] as [Any],
                                                    "stop_reason": NSNull(), "stop_sequence": NSNull(), "usage": usage]]),
                event("content_block_start", ["index": 0, "content_block": ["type": "text", "text": ""]]),
                event("content_block_delta", ["index": 0, "delta": ["type": "text_delta", "text": reply]]),
                event("content_block_stop", ["index": 0]),
                event("message_delta", ["delta": ["stop_reason": "end_turn", "stop_sequence": NSNull()], "usage": ["output_tokens": 2]]),
                event("message_stop", [:]),
            ])
        }
        if path.hasSuffix("/chat/completions") {
            let id = "chatcmpl-" + UUID().uuidString.prefix(12)
            let now = Int(Date().timeIntervalSince1970)
            let usage: [String: Any] = ["prompt_tokens": 10, "completion_tokens": 2, "total_tokens": 12]
            if !stream {
                return send(fd, 200, "application/json", text(["id": id, "object": "chat.completion", "created": now, "model": model,
                    "choices": [["index": 0, "message": ["role": "assistant", "content": reply], "finish_reason": "stop"]], "usage": usage]))
            }
            func chunk(_ delta: [String: Any], _ finish: String? = nil, _ usage: [String: Any]? = nil) -> String {
                var d: [String: Any] = ["id": id, "object": "chat.completion.chunk", "created": now, "model": model,
                                        "choices": [["index": 0, "delta": delta, "finish_reason": finish.map { $0 as Any } ?? NSNull()]]]
                if let usage { d["usage"] = usage }
                return "data: \(text(d))\n\n"
            }
            return sse(fd, [chunk(["role": "assistant", "content": ""]), chunk(["content": reply]), chunk([:], "stop", usage), "data: [DONE]\n\n"])
        }
        if path.hasSuffix("/responses") {
            let id = "resp_" + UUID().uuidString.prefix(12)
            let itemID = "msg_" + UUID().uuidString.prefix(12)
            let part: [String: Any] = ["type": "output_text", "text": reply, "annotations": [] as [Any]]
            let item: [String: Any] = ["type": "message", "id": itemID, "status": "completed", "role": "assistant", "content": [part]]
            let base: [String: Any] = ["id": id, "object": "response", "created_at": Int(Date().timeIntervalSince1970), "model": model,
                                       "status": "in_progress", "output": [] as [Any]]
            var done = base
            done["status"] = "completed"; done["output"] = [item]
            done["usage"] = ["input_tokens": 10, "input_tokens_details": ["cached_tokens": 0], "output_tokens": 2,
                             "output_tokens_details": ["reasoning_tokens": 0], "total_tokens": 12]
            var started = item
            started["status"] = "in_progress"; started["content"] = [] as [Any]
            func event(_ type: String, _ data: [String: Any]) -> String { "event: \(type)\ndata: \(text(data.merging(["type": type]) { a, _ in a }))\n\n" }
            return sse(fd, [
                event("response.created", ["response": base]),
                event("response.output_item.added", ["output_index": 0, "item": started]),
                event("response.content_part.added", ["item_id": itemID, "output_index": 0, "content_index": 0,
                                                      "part": ["type": "output_text", "text": "", "annotations": [] as [Any]]]),
                event("response.output_text.delta", ["item_id": itemID, "output_index": 0, "content_index": 0, "delta": reply]),
                event("response.output_text.done", ["item_id": itemID, "output_index": 0, "content_index": 0, "text": reply]),
                event("response.content_part.done", ["item_id": itemID, "output_index": 0, "content_index": 0, "part": part]),
                event("response.output_item.done", ["output_index": 0, "item": item]),
                event("response.completed", ["response": done]),
            ])
        }
        send(fd, 404, "application/json", "{}")
    }

    private func text(_ object: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private func send(_ fd: Int32, _ code: Int, _ type: String, _ body: String) {
        let data = Data(body.utf8)
        writeAll(fd, Data("HTTP/1.1 \(code) OK\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nConnection: close\r\n\r\n".utf8) + data)
    }

    private func sse(_ fd: Int32, _ events: [String]) {
        writeAll(fd, Data("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n".utf8))
        for event in events { writeAll(fd, Data(event.utf8)) }
    }

    private func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            guard var pointer = raw.baseAddress else { return }
            var left = raw.count
            while left > 0 {
                let n = write(fd, pointer, left)
                if n <= 0 { return }
                pointer += n; left -= n
            }
        }
    }
}

struct CaptureError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class SocketReader {
    private let fd: Int32
    private var buffer = Data()
    init(_ fd: Int32) { self.fd = fd }

    private func fill() -> Bool {
        var chunk = [UInt8](repeating: 0, count: 65536)
        let n = read(fd, &chunk, chunk.count)
        if n <= 0 { return false }
        buffer.append(contentsOf: chunk[0..<n])
        return true
    }

    private func upTo(_ marker: String) -> String? {
        let separator = Data(marker.utf8)
        while true {
            if let range = buffer.range(of: separator) {
                let text = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
                buffer = Data(buffer[range.upperBound...])
                return text
            }
            if !fill() { return nil }
        }
    }

    func head() -> String? { upTo("\r\n\r\n") }
    func line() -> String? { upTo("\r\n") }

    func exactly(_ count: Int) -> Data? {
        while buffer.count < count { if !fill() { return nil } }
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }
}

/// Starts a harness in a pseudo-terminal (via /usr/bin/script) under sandbox-exec with only loopback
/// network allowed, types nothing but the given keys, and stops it once `done` has held for `settle` seconds.
/// Returns what the terminal showed, for failure messages.
func runHarnessInTerminal(executable: String, args: [String], environment: [String: String], workspace: String,
                          keys: [String] = [], timeout: TimeInterval = 90, settle: TimeInterval = 6,
                          done: () -> Bool) throws -> String {
    let profile = "(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip \"localhost:*\"))"
        + "(allow network-outbound (remote unix-socket))"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/script")
    // `tty` first, so the runner knows which terminal to clear away afterwards.
    process.arguments = ["-q", "/dev/null", "/usr/bin/sandbox-exec", "-p", profile,
                         "/bin/sh", "-c", "tty; stty cols 120 rows 40; exec \"$@\"", "harness", executable] + args
    process.environment = environment
    process.currentDirectoryURL = URL(fileURLWithPath: workspace)
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = output
    let lock = NSLock()
    var screen = Data()
    output.fileHandleForReading.readabilityHandler = { handle in
        let data = handle.availableData
        if data.isEmpty { return }
        lock.lock(); screen.append(data); lock.unlock()
        // Answer a cursor-position query, or some terminal interfaces wait for ever.
        if data.range(of: Data("\u{1b}[6n".utf8)) != nil { try? input.fileHandleForWriting.write(contentsOf: Data("\u{1b}[1;1R".utf8)) }
    }
    try process.run()
    let start = Date()
    var sent = 0
    var seen: Date?
    while Date().timeIntervalSince(start) < timeout {
        Thread.sleep(forTimeInterval: 0.25)
        if sent < keys.count, Date().timeIntervalSince(start) > 3 + Double(sent) * 2 {
            try? input.fileHandleForWriting.write(contentsOf: Data(keys[sent].utf8)); sent += 1
        }
        if seen == nil, done() { seen = Date() }
        if let seen, Date().timeIntervalSince(seen) > settle { break }
        if !process.isRunning, seen == nil { break }
    }
    lock.lock(); let shown = String(decoding: screen, as: UTF8.self); lock.unlock()
    // Stop everything on that terminal, then the wrapper.
    if let tty = shown.range(of: "/dev/(ttys[0-9]+)", options: .regularExpression).map({ String(shown[$0].dropFirst(5)) }) {
        let reaper = Process()
        reaper.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        reaper.arguments = ["-KILL", "-t", tty]
        reaper.standardOutput = FileHandle.nullDevice; reaper.standardError = FileHandle.nullDevice
        try? reaper.run(); reaper.waitUntilExit()
    }
    if process.isRunning { process.terminate() }
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    output.fileHandleForReading.readabilityHandler = nil
    return shown
}

/// The full path of `command` in the usual install places, or nil when it is not installed.
func installedHarness(_ command: String) -> String? {
    let fromEnvironment = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
    let usual = [NSHomeDirectory() + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", NSHomeDirectory() + "/.bun/bin",
                 NSHomeDirectory() + "/.npm-global/bin", NSHomeDirectory() + "/.cargo/bin"]
    for dir in fromEnvironment + usual where FileManager.default.isExecutableFile(atPath: dir + "/" + command) {
        return dir + "/" + command
    }
    return nil
}

#endif
