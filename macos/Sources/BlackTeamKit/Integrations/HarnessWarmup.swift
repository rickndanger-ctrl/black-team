import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Gets the model loaded and answering before a harness gets the terminal, so the person never sits in front of
/// a blank harness while the model loads or reads its first prompt. Everything shown comes from what the server
/// reports: llama-server's `/health` answers 503 ("Loading model") until the model is loaded, and a streamed
/// request with `return_progress` reports `prompt_progress` (`total`, `cache`, `processed`, `time_ms`) while it
/// reads. A server without `/health` (Ollama, LM Studio) skips the loading step. The same for every model.
public struct HarnessWarmup: Sendable {
    public var fetch: HTTPFetch
    public var stream: HTTPStreamFetch
    /// Measured prompt reading speed (tokens per second) from the model's Tune result, if it has one.
    public var readSpeed: Double?
    /// The longest the model may take to finish loading before the launch gives up.
    public var loadTimeoutSeconds: Double = 900
    /// The longest the warm-up request may go without any answer (a lazy load is paid here too).
    public var replyTimeoutSeconds: Double = 900
    public var pollSeconds: Double = 1
    public var progress: @Sendable (String) -> Void
    public var uptime: @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }
    public var sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) }

    public init(fetch: @escaping HTTPFetch = LocalHTTP.fetch, stream: @escaping HTTPStreamFetch = LocalHTTP.stream,
                readSpeed: Double? = nil, progress: @escaping @Sendable (String) -> Void = { _ in }) {
        self.fetch = fetch; self.stream = stream; self.readSpeed = readSpeed; self.progress = progress
    }
}

/// About how many tokens a harness sends in its first request (its instructions and tool descriptions).
/// Approximate, for the up-front estimate only; a harness Black Team has no preset for uses the default.
public func harnessStartupPromptTokens(preset: String?) -> Int {
    switch preset {
    case "claude": return 20_000
    case "codex": return 10_000
    case "opencode": return 10_000
    case "dsh": return 10_000
    case "aider": return 4_000
    case "pi": return 2_000
    default: return 8_000
    }
}

/// The up-front warning, only when reading the harness's first prompt at the measured speed takes a minute or more.
public func firstReplyEstimate(harness name: String, promptTokens: Int, readSpeed: Double?) -> String? {
    guard let speed = readSpeed, speed > 0, promptTokens > 0 else { return nil }
    let seconds = Double(promptTokens) / speed
    guard seconds >= 60 else { return nil }
    let minutes = max(1, Int((seconds / 60).rounded()))
    let rounded = promptTokens >= 1000 ? (promptTokens / 1000) * 1000 : promptTokens
    return "\(name) starts with a long prompt (about \(warmupGrouped(rounded)) tokens). At about \(tuneSpeedText(speed)) tokens/s, "
        + "its first reply may take about \(minutes) minute\(minutes == 1 ? "" : "s")."
}

func warmupGrouped(_ value: Int) -> String {
    let digits = String(value)
    var out = ""
    for (index, character) in digits.reversed().enumerated() {
        if index > 0 && index % 3 == 0 { out.append(",") }
        out.append(character)
    }
    return String(out.reversed())
}

private func elapsedText(_ seconds: Double) -> String {
    seconds < 60 ? "\(Int(seconds / 5) * 5) s" : "\(Int(seconds / 60)) min"
}

extension HarnessWarmup {
    /// Waits until the model is loaded, then sends one tiny request (one token out) and reads it to the end.
    /// Throws a plain error when the server never gets ready or refuses the request; it never waits without bound.
    public func run(endpoint: String, model: String, headers: [String: String]) async throws {
        var last = ""
        func say(_ text: String) { if text != last { last = text; progress(text) } }
        let started = uptime()
        let deadline = started + loadTimeoutSeconds
        let root = endpoint.replacingOccurrences(of: "/v1/?$", with: "", options: .regularExpression)
        let loadingFailure = BlackTeamError("The model did not finish loading within \(Int(loadTimeoutSeconds / 60)) minutes. "
                                            + "Check its size and free memory, then try again.")
        func loading() async throws {
            let elapsed = uptime() - started
            say(elapsed < 5 ? "Loading the model…" : "Loading the model… \(elapsedText(elapsed))")
            if uptime() + pollSeconds > deadline { throw loadingFailure }
            try await sleep(pollSeconds)
        }

        // 1. Loaded? Only a 503 means "still loading"; any other answer (a server without /health) moves on.
        if let url = URL(string: root + "/health") {
            while true {
                try Task.checkCancellation()
                var request = URLRequest(url: url, timeoutInterval: 5)
                request.httpMethod = "GET"
                let status: Int
                do { status = try await fetch(request).1.statusCode }
                catch is CancellationError { throw CancellationError() }
                catch { status = 0 }
                // No answer at all: the request below says so plainly instead of waiting here.
                if status == 503 { try await loading(); continue }
                break
            }
        }

        // 2. One tiny request. A lazily loaded model loads here; llama-server then reports its prompt reading.
        guard let url = URL(string: endpoint + "/chat/completions") else { throw BlackTeamError("The model address is not valid.") }
        let body: JSONValue = ["model": .string(model), "messages": [["role": "user", "content": "Hi"]],
                               "max_tokens": 1, "stream": true, "return_progress": true]
        while true {
            try Task.checkCancellation()
            var request = URLRequest(url: url, timeoutInterval: replyTimeoutSeconds)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            request.httpBody = Data(body.text().utf8)
            say("Warming up the model…")
            let response: HTTPURLResponse, lines: HTTPLines
            do { (response, lines) = try await stream(request) }
            catch is CancellationError { throw CancellationError() }
            catch { throw warmupFailure(error) }
            if response.statusCode == 503 {
                // Still loading (llama-server answers requests with 503 until its model is in memory).
                try await loading()
                continue
            }
            guard (200..<300).contains(response.statusCode) else {
                var text = ""
                for try await line in lines { text += line; if text.count > 4000 { break } }
                let detail = (try? JSONValue.parse(Data(text.utf8)))?["error"]?["message"]?.string ?? "HTTP \(response.statusCode)"
                throw BlackTeamError("The model did not answer its first request (\(detail)). Check that it is running, then try again.")
            }
            do {
                for try await line in lines {
                    guard line.hasPrefix("data:") else { continue }
                    let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                    if payload == "[DONE]" { break }
                    guard let event = try? JSONValue.parse(Data(payload.utf8)) else { continue }
                    if let message = event["error"]?["message"]?.string ?? event["error"]?.string {
                        throw BlackTeamError("The model did not answer its first request (\(message)). Check that it is running, then try again.")
                    }
                    if let read = event["prompt_progress"], let total = read["total"]?.double, let done = read["processed"]?.double, total > 0 {
                        say("Reading the prompt: \(warmupGrouped(Int(done))) of \(warmupGrouped(Int(total))) tokens")
                    }
                }
            } catch let error as BlackTeamError { throw error }
            catch is CancellationError { throw CancellationError() }
            catch { throw warmupFailure(error) }
            return
        }
    }

    private func warmupFailure(_ error: Error) -> BlackTeamError {
        if (error as? URLError)?.code == .timedOut {
            return BlackTeamError("The model did not answer its first request within \(Int(replyTimeoutSeconds / 60)) minutes. Check that it is running, then try again.")
        }
        return BlackTeamError("The model did not answer its first request. Check that it is running, then try again.")
    }
}
