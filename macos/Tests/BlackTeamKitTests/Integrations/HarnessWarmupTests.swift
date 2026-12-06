import XCTest
@testable import BlackTeamKit

/// Everything the fakes see, in order: server requests, progress lines and the terminal hand-over.
private final class Timeline: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    private var bodies: [JSONValue] = []
    private var clock: Double = 0
    func add(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    func body(_ value: JSONValue) { lock.lock(); bodies.append(value); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return items }
    var sent: [JSONValue] { lock.lock(); defer { lock.unlock() }; return bodies }
    var progress: [String] { all.filter { $0.hasPrefix("progress: ") }.map { String($0.dropFirst(10)) } }
    func advance(_ seconds: Double) { lock.lock(); clock += seconds; lock.unlock() }
    var now: Double { lock.lock(); defer { lock.unlock() }; return clock }
}

private struct WarmRuntime: HarnessRuntime {
    func start() async throws -> String { "http://127.0.0.1:5555/v1" }
    func requestHeaders() -> [String: String] { ["Authorization": "Bearer fixture-secret"] }
}

private func reply(_ status: Int, _ path: String = "/health") -> HTTPURLResponse {
    HTTPURLResponse(url: URL(string: "http://127.0.0.1:5555" + path)!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
}

private func sse(_ rows: [String]) -> HTTPLines {
    HTTPLines { continuation in
        for row in rows { continuation.yield(row) }
        continuation.finish()
    }
}

/// llama-server as it really answers: `/health` gives 503 "Loading model" for `loadingPolls` polls, then 200; the
/// streamed completion with `return_progress` sends `prompt_progress` events, then one token, its timings and [DONE].
private func fakeWarmup(_ log: Timeline, loadingPolls: Int = 0, readSpeed: Double? = nil,
                        completion: [String]? = nil, completionStatus: Int = 200) -> HarnessWarmup {
    let healthCalls = Timeline()
    var warmup = HarnessWarmup(fetch: { request in
        log.add("GET \(request.url!.path)")
        healthCalls.add("x")
        if healthCalls.all.count <= loadingPolls {
            return (Data(#"{"error":{"code":503,"message":"Loading model","type":"unavailable_error"}}"#.utf8), reply(503))
        }
        return (Data(#"{"status":"ok"}"#.utf8), reply(200))
    }, stream: { request in
        log.add("POST \(request.url!.path) auth=\(request.value(forHTTPHeaderField: "Authorization") ?? "")")
        log.body(try JSONValue.parse(request.httpBody ?? Data()))
        let rows = completion ?? [
            #"data: {"choices":[{"index":0,"delta":{"role":"assistant"}}],"prompt_progress":{"total":12,"cache":0,"processed":0,"time_ms":0}}"#, "",
            #"data: {"choices":[{"index":0,"delta":{}}],"prompt_progress":{"total":12,"cache":0,"processed":12,"time_ms":840}}"#, "",
            #"data: {"choices":[{"index":0,"delta":{"content":"Hello"}}]}"#, "",
            #"data: {"choices":[{"index":0,"delta":{},"finish_reason":"length"}],"timings":{"prompt_n":12,"prompt_ms":840,"prompt_per_second":14.3}}"#, "",
            "data: [DONE]", "",
        ]
        return (reply(completionStatus, "/v1/chat/completions"), sse(rows))
    }, readSpeed: readSpeed, progress: { log.add("progress: " + $0) })
    warmup.uptime = { log.now }
    warmup.sleep = { log.advance($0) }
    return warmup
}

final class HarnessWarmupTests: XCTestCase {
    private func fixture(preset: String? = nil) throws -> (dir: String, store: Integrations, state: String) {
        let dir = makeTemporaryFolder(self)
        let exe = dir + "/runtime"
        FileManager.default.createFile(atPath: exe, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o700])
        let state = dir + "/state"
        let store = Integrations(stateDir: state)
        var entry: [String: JSONValue] = ["id": "test-cli", "name": "Test CLI", "executable": .string(exe), "args": [], "terminal": []]
        if let preset { entry["preset"] = .string(preset) }
        try store.save(["harnesses": [.object(entry)]])
        return (dir, store, state)
    }

    private func config(_ dir: String) -> Config {
        Config(model: ModelConfig(source: "server", id: "user-model", name: "My Model", context: 32768), workspace: dir)
    }

    private func launch(_ log: Timeline, _ warmup: HarnessWarmup, preset: String? = nil) async throws -> LaunchResult {
        let f = try fixture(preset: preset)
        return try await launchHarness(id: "test-cli", store: f.store, config: config(f.dir), runtime: WarmRuntime(), stateDir: f.state,
                                       searchPath: ["/usr/bin"], open: { app, _ in log.add("open \(app)") }, warmup: warmup)
    }

    func testWarmupSendsOneTinyRequestAndOnlyThenHandsOver() async throws {
        let log = Timeline()
        let result = try await launch(log, fakeWarmup(log))
        XCTAssertEqual(result, LaunchResult(launched: true, name: "Test CLI"))
        let calls = log.all.filter { !$0.hasPrefix("progress: ") }
        XCTAssertEqual(calls, ["GET /health", "POST /v1/chat/completions auth=Bearer fixture-secret", "open Terminal"])
        XCTAssertEqual(log.sent.count, 1)
        let body = log.sent[0]
        XCTAssertEqual(body["max_tokens"], 1)
        XCTAssertEqual(body["stream"], true)
        XCTAssertEqual(body["return_progress"], true)
        XCTAssertEqual(body["model"], "user-model")
        // The terminal opens after the ready line, never before the warm-up answered.
        XCTAssertEqual(log.all.last, "open Terminal")
        XCTAssertEqual(log.progress.last, "Model ready. Opening Test CLI…")
    }

    func testProgressLinesComeFromServerLoadingAndReading() async throws {
        let log = Timeline()
        _ = try await launch(log, fakeWarmup(log, loadingPolls: 7))
        XCTAssertEqual(log.all.filter { $0 == "GET /health" }.count, 8)
        XCTAssertEqual(log.progress, [
            "Starting the model…",
            "Loading the model…",
            "Loading the model… 5 s",
            "Warming up the model…",
            "Reading the prompt: 0 of 12 tokens",
            "Reading the prompt: 12 of 12 tokens",
            "Model ready. Opening Test CLI…",
        ])
    }

    func testWarmupRequestAnswered503WaitsAsLoading() async throws {
        // A lazily loaded server can answer the request itself with 503 while the model is still loading.
        let log = Timeline()
        let attempts = Timeline()
        var warmup = fakeWarmup(log)
        let inner = warmup.stream
        warmup.stream = { request in
            attempts.add("x")
            if attempts.all.count == 1 { return (reply(503, "/v1/chat/completions"), sse([#"{"error":{"code":503,"message":"Loading model"}}"#])) }
            return try await inner(request)
        }
        _ = try await launch(log, warmup)
        XCTAssertEqual(attempts.all.count, 2)
        XCTAssertTrue(log.progress.contains("Loading the model…"))
        XCTAssertEqual(log.all.last, "open Terminal")
    }

    func testLongEstimateOnlyWhenMeasuredSpeedMakesItLong() async throws {
        // Claude Code starts with about 20,000 tokens: at 10 tokens/s that is about 33 minutes, said first.
        let slow = Timeline()
        _ = try await launch(slow, fakeWarmup(slow, readSpeed: 10), preset: "claude")
        XCTAssertEqual(slow.progress.first,
                       "Test CLI starts with a long prompt (about 20,000 tokens). At about 10 tokens/s, its first reply may take about 33 minutes.")
        XCTAssertLessThan(slow.all.firstIndex(of: "progress: " + slow.progress.first!)!, slow.all.firstIndex(of: "GET /health")!)

        // Fast enough to read it in under a minute: no estimate.
        let fast = Timeline()
        _ = try await launch(fast, fakeWarmup(fast, readSpeed: 900), preset: "claude")
        XCTAssertFalse(fast.progress.contains { $0.contains("long prompt") })

        // No measured speed (no Tune result): no estimate at all.
        let unknown = Timeline()
        _ = try await launch(unknown, fakeWarmup(unknown, readSpeed: nil), preset: "claude")
        XCTAssertFalse(unknown.progress.contains { $0.contains("long prompt") })

        XCTAssertNil(firstReplyEstimate(harness: "Pi", promptTokens: 2000, readSpeed: 40))
        XCTAssertEqual(firstReplyEstimate(harness: "Pi", promptTokens: 2000, readSpeed: 20),
                       "Pi starts with a long prompt (about 2,000 tokens). At about 20 tokens/s, its first reply may take about 2 minutes.")
    }

    func testServerThatNeverGetsReadyEndsWithClearErrorNotHang() async throws {
        let log = Timeline()
        var warmup = fakeWarmup(log, loadingPolls: .max)
        warmup.loadTimeoutSeconds = 120
        do {
            _ = try await launch(log, warmup)
            XCTFail("expected an error")
        } catch let error as BlackTeamError {
            XCTAssertEqual(error.message, "The model did not finish loading within 2 minutes. Check its size and free memory, then try again.")
        }
        XCTAssertFalse(log.all.contains("open Terminal"))
        XCTAssertFalse(log.all.contains { $0.hasPrefix("POST") })
        // Bounded: about one poll a second for two minutes, never more.
        XCTAssertLessThanOrEqual(log.all.filter { $0 == "GET /health" }.count, 121)
        XCTAssertTrue(log.progress.contains("Loading the model… 1 min"))
    }

    func testRefusedOrFailedWarmupIsAClearErrorAndNoTerminal() async throws {
        let log = Timeline()
        let warmup = fakeWarmup(log, completion: [#"{"error":{"code":500,"message":"failed to load model"}}"#], completionStatus: 500)
        do {
            _ = try await launch(log, warmup)
            XCTFail("expected an error")
        } catch let error as BlackTeamError {
            XCTAssertEqual(error.message, "The model did not answer its first request (failed to load model). Check that it is running, then try again.")
        }
        XCTAssertFalse(log.all.contains("open Terminal"))
    }

    func testServerWithoutHealthSkipsLoadingStep() async throws {
        // Ollama and LM Studio have no /health: a 404 moves straight on to the warm-up.
        let log = Timeline()
        var warmup = fakeWarmup(log)
        warmup.fetch = { request in log.add("GET \(request.url!.path)"); return (Data("404 page not found".utf8), reply(404)) }
        _ = try await launch(log, warmup)
        XCTAssertEqual(log.all.filter { $0 == "GET /health" }.count, 1)
        XCTAssertFalse(log.progress.contains { $0.hasPrefix("Loading") })
        XCTAssertEqual(log.all.last, "open Terminal")
    }

    func testNoWarmupLeavesLaunchAsBefore() async throws {
        let log = Timeline()
        let f = try fixture()
        _ = try await launchHarness(id: "test-cli", store: f.store, config: config(f.dir), runtime: WarmRuntime(), stateDir: f.state,
                                    searchPath: ["/usr/bin"], open: { app, _ in log.add("open \(app)") })
        XCTAssertEqual(log.all, ["open Terminal"])
    }
}

/// Guard rail: the app's own launch path (Backend.launch, used by the window and by DesktopControl) must warm the model up
/// before any harness gets the terminal, with no setting to turn on. If the warm-up is ever dropped from that path, this fails.
final class BackendLaunchWarmupTests: XCTestCase {
    func testAppLaunchAlwaysWarmsUpBeforeTheTerminalAndUsesTheMeasuredSpeed() async throws {
        let fixture = try BackendFixture(self, server: true)
        let log = Timeline()
        let backend = try Backend(
            dataFolder: fixture.stateDir, version: "0.1.0-test", runtime: fixture.runtime, engine: fixture.engine,
            fetch: { request in
                log.add("GET \(request.url!.path)")
                return (Data(#"{"status":"ok"}"#.utf8), reply(200))
            },
            stream: { request in
                log.add("POST \(request.url!.path)")
                log.body(try JSONValue.parse(request.httpBody ?? Data()))
                return (reply(200, "/v1/chat/completions"), sse([
                    #"data: {"choices":[{"index":0,"delta":{}}],"prompt_progress":{"total":12,"cache":0,"processed":12,"time_ms":840}}"#, "",
                    #"data: {"choices":[{"index":0,"delta":{"content":"Hi"}}]}"#, "", "data: [DONE]", "",
                ]))
            },
            discover: { noTools }, terminal: { app, _ in log.add("open \(app)") }, home: fixture.files.dir + "/home")
        addTeardownBlock { await backend.shutdown() }

        let exe = fixture.files.dir + "/fake-claude"
        FileManager.default.createFile(atPath: exe, contents: Data("#!/bin/sh\nexit 0\n".utf8), attributes: [.posixPermissions: 0o700])
        try backend.integrations.save(["harnesses": [["id": "claude", "name": "Claude Code", "executable": .string(exe), "args": [],
                                                      "terminal": [], "preset": "claude"]]])
        // A speed this computer measured for the model: slow enough that Claude Code's first prompt takes minutes to read.
        let model = try backend.configStore.read().model
        try backend.tuning.save(TuneEntry(key: keyOf(model), name: model.name, kind: "measured", settings: nil,
                                          speed: TuneSpeed(promptTokensPerSecond: 10, generationTokensPerSecond: 5), fingerprint: nil,
                                          date: "2026-12-01T00:00:00Z", launches: 0, tried: []))

        // No warm-up argument and no setting: the default path must warm up on its own.
        let result = try await backend.launch(harness: "claude") { log.add("progress: " + $0) }
        XCTAssertEqual(result, LaunchResult(launched: true, name: "Claude Code"))

        let calls = log.all.filter { !$0.hasPrefix("progress: ") }
        XCTAssertEqual(calls, ["GET /health", "POST /v1/chat/completions", "open Terminal"], "the harness got the terminal without a warm-up")
        XCTAssertEqual(log.sent.first?["max_tokens"], 1)
        XCTAssertEqual(log.sent.first?["model"], "a-custom-model")
        XCTAssertEqual(log.progress.first, "Claude Code starts with a long prompt (about 20,000 tokens). "
                       + "At about 10 tokens/s, its first reply may take about 33 minutes.")
        XCTAssertTrue(log.progress.contains("Reading the prompt: 12 of 12 tokens"))
        XCTAssertEqual(log.progress.last, "Model ready. Opening Claude Code…")
        XCTAssertEqual(log.all.last, "open Terminal")

        // DesktopControl and other callers that pass no progress still get the warm-up.
        let quiet = log.all.count
        _ = try await backend.launch(harness: "claude")
        XCTAssertEqual(Array(log.all.dropFirst(quiet)), ["GET /health", "POST /v1/chat/completions", "open Terminal"])
    }
}
