import XCTest
@testable import BlackTeamKit

private let GiB = 1024 * 1024 * 1024

/// What llama-server's /slots says, switchable while a test runs.
private final class Slots: @unchecked Sendable {
    private let lock = NSLock()
    private var _processing = false
    var processing: Bool { get { lock.lock(); defer { lock.unlock() }; return _processing } set { lock.lock(); _processing = newValue; lock.unlock() } }
}

// Black Team tuning a model by itself the first time it loads: through the Backend, with the fake runtime, network and clock of the tuner tests.
final class AutoTuneTests: XCTestCase {
    let hardware = TuneHardware(cpu: "Test CPU", cores: 6, threads: 12, memoryTotal: 32 * GiB, memoryAvailable: 24 * GiB)
    let help = "--port N --threads N --threads-batch N"

    private func backend(_ fixture: BackendFixture, _ rig: TuneRig, slots: Slots = Slots()) throws -> Backend {
        let tuneFetch = rig.fetch
        fixture.fetch = { request in
            if request.url?.path == "/slots" {
                let body = slots.processing ? #"[{"id":0,"is_processing":true}]"# : #"[{"id":0,"is_processing":false}]"#
                return (Data(body.utf8), response(request.url!))
            }
            return try await tuneFetch(request)
        }
        let backend = try fixture.make()
        let machine = hardware, text = help
        backend.tuneEnvironment = TuneEnvironment(help: { _ in text }, hardware: { machine }, memory: { _ in rig.resident }, uptime: { rig.clock })
        backend.tuneTrial = { scratch, _ in TrialRuntime(rig, (try? scratch.read().model) ?? ModelConfig()) }
        return backend
    }

    private func tuneAndWait(_ backend: Backend, file: StaticString = #filePath, line: UInt = #line) async {
        let check = await backend.autoTuneCheck()
        XCTAssertEqual(check, .started, file: file, line: line)
        await backend.waitForOptimize()
        XCTAssertEqual(backend.optimizeStatus()["done"]?.bool, true, "\(backend.optimizeStatus())", file: file, line: line)
    }

    func testTheFirstLoadOfAnUntunedModelStartsTuningAndStoresTheResult() async throws {
        let fixture = try BackendFixture(self)
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        let key = keyOf(try backend.configStore.read().model)
        XCTAssertTrue(backend.autoTuneEnabled, "on unless turned off")

        // Not loaded yet: nothing starts, and the safe defaults stay.
        let early = await backend.autoTuneCheck()
        XCTAssertEqual(early, .later("not loaded"))
        XCTAssertNil(backend.tuning.entry(key))

        // Loaded: the short optimization runs, marked as Black Team's own, and its result is stored like a manual one.
        fixture.runtime.state = .ready
        let check = await backend.autoTuneCheck()
        XCTAssertEqual(check, .started)
        XCTAssertEqual(backend.optimizeStatus()["auto"]?.bool, true)
        await backend.waitForOptimize()
        let status = backend.optimizeStatus()
        XCTAssertEqual(status["done"]?.bool, true, "\(status)")
        let entry = try XCTUnwrap(backend.tuning.entry(key))
        XCTAssertEqual(entry.kind, "tuned")
        XCTAssertNotNil(entry.fingerprint)
        XCTAssertEqual(backend.tuningInfo(for: try backend.configStore.read().model)["state"]?.string, "optimized")
        XCTAssertFalse(rig.launched.isEmpty)
        // The model was loaded, so it is loaded again afterwards.
        XCTAssertEqual(fixture.runtime.stops, [false])
        XCTAssertEqual(fixture.runtime.starts, 1)
        XCTAssertNil(backend.autoTuneStore.record(key))
    }

    func testATunedUnchangedModelIsNotTunedAgain() async throws {
        let fixture = try BackendFixture(self)
        fixture.runtime.state = .ready
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        await tuneAndWait(backend)
        let launches = rig.launched.count

        for _ in 0..<3 {
            let again = await backend.autoTuneCheck()
            XCTAssertEqual(again, .nothing("current"))
        }
        XCTAssertEqual(rig.launched.count, launches)
        XCTAssertEqual(fixture.runtime.stops, [false], "the loaded model is left alone")

        // A hand edit wins: Black Team does not tune over the person's own settings.
        fixture.runtime.state = .off
        let before = try backend.configStore.read().model
        _ = try await backend.saveSetup(["model": ["threads": .number(Double(before.threads == 2 ? 3 : 2))]])
        fixture.runtime.state = .ready
        let edited = await backend.autoTuneCheck()
        XCTAssertEqual(edited, .nothing("edited"))
    }

    func testAChangedRuntimeOrModelFileIsTunedAgain() async throws {
        let fixture = try BackendFixture(self)
        fixture.runtime.state = .ready
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        let key = keyOf(try backend.configStore.read().model)
        await tuneAndWait(backend)
        let first = try XCTUnwrap(backend.tuning.entry(key)?.fingerprint)

        // A new llama.cpp program at the same path.
        FileManager.default.createFile(atPath: fixture.files.runtime, contents: Data(nativeProgramHeader() + [9]), attributes: [.posixPermissions: 0o700])
        await tuneAndWait(backend)
        let second = try XCTUnwrap(backend.tuning.entry(key)?.fingerprint)
        XCTAssertNotEqual(first.runtime, second.runtime)
        let settled = await backend.autoTuneCheck()
        XCTAssertEqual(settled, .nothing("current"))

        // A new model file at the same path.
        let handle = try XCTUnwrap(FileHandle(forWritingAtPath: fixture.files.model))
        handle.seekToEndOfFile(); handle.write(Data(repeating: 0, count: 32)); handle.closeFile()
        await tuneAndWait(backend)
        let third = try XCTUnwrap(backend.tuning.entry(key)?.fingerprint)
        XCTAssertNotEqual(second.modelBytes, third.modelBytes)
        let done = await backend.autoTuneCheck()
        XCTAssertEqual(done, .nothing("current"))
    }

    func testSkipStopsItAndIsRememberedUntilTheRuntimeChanges() async throws {
        let fixture = try BackendFixture(self)
        fixture.runtime.state = .ready
        let rig = TuneRig()
        rig.blockFetch(number: 1)
        let backend = try backend(fixture, rig)
        let key = keyOf(try backend.configStore.read().model)

        let check = await backend.autoTuneCheck()
        XCTAssertEqual(check, .started)
        let reached = await waitUntil(5) { rig.fetches >= 1 }
        XCTAssertTrue(reached)
        XCTAssertEqual(backend.optimizeStatus()["running"]?.bool, true)
        XCTAssertEqual(backend.optimizeStatus()["auto"]?.bool, true)

        // Skip is the existing stop, as the Linux window sends it.
        let stopped = try await DesktopControl(backend).handle("optimize-cancel")
        XCTAssertEqual(stopped["stopped"]?.bool, true)
        await backend.waitForOptimize()
        XCTAssertEqual(backend.optimizeStatus()["stopped"]?.bool, true)
        XCTAssertNil(backend.tuning.entry(key), "nothing half-measured is kept")
        XCTAssertEqual(fixture.runtime.starts, 1, "the model is loaded again as it was")
        XCTAssertEqual(backend.autoTuneStore.record(key)?.outcome, "skipped")
        XCTAssertEqual(mode(fixture.stateDir + "/autotune.json"), 0o600)

        // Remembered: no nagging, however often it looks, even after the app opens again.
        let launches = rig.launched.count
        for _ in 0..<3 {
            let again = await backend.autoTuneCheck()
            XCTAssertEqual(again, .nothing("skipped"))
        }
        XCTAssertEqual(AutoTuneStore(stateDir: fixture.stateDir).record(key)?.outcome, "skipped")
        XCTAssertEqual(rig.launched.count, launches)
        // The Optimize button still works whenever the person asks.
        XCTAssertEqual(autoTuneDecision(model: try backend.configStore.read().model, entry: nil, record: backend.autoTuneStore.record(key),
                                        now: tuneFingerprint(model: try backend.configStore.read().model, hardware: hardware)), .skipped)

        // A new llama.cpp program: it is tuned by itself again.
        rig.blockFetch(number: 0)
        FileManager.default.createFile(atPath: fixture.files.runtime, contents: Data(nativeProgramHeader() + [7]), attributes: [.posixPermissions: 0o700])
        await tuneAndWait(backend)
        XCTAssertNil(backend.autoTuneStore.record(key), "a finished run clears the skip")
    }

    func testTuningDoesNotStartWhileARequestIsInFlight() async throws {
        let fixture = try BackendFixture(self)
        fixture.runtime.state = .ready
        let gate = BackendGate()
        fixture.engine.action = { _, _ in await gate.wait() }
        let slots = Slots()
        let rig = TuneRig()
        let backend = try backend(fixture, rig, slots: slots)

        // A chat response being written.
        _ = try backend.submit(message: "hello", requestId: UUID().uuidString.lowercased())
        XCTAssertTrue(backend.isBusy)
        let duringChat = await backend.autoTuneCheck()
        XCTAssertEqual(duringChat, .later("busy"))
        await gate.open()
        await backend.waitForIdle()

        // The runtime marked busy.
        try await fixture.runtime.setBusy(true)
        let whileBusy = await backend.autoTuneCheck()
        XCTAssertEqual(whileBusy, .later("busy"))
        try await fixture.runtime.setBusy(false)

        // A harness request: only llama-server knows of it.
        let loaded = RuntimeStatus(state: .ready, ready: true, busy: false, error: nil, name: "Fixture model", port: 5555, features: [])
        slots.processing = true
        let harnessBusy = await backend.modelRequestsInFlight(loaded)
        XCTAssertTrue(harnessBusy)
        slots.processing = false
        let harnessIdle = await backend.modelRequestsInFlight(loaded)
        XCTAssertFalse(harnessIdle)

        XCTAssertTrue(rig.launched.isEmpty, "nothing was tuned")
        XCTAssertEqual(fixture.runtime.stops, [], "the model was never stopped")
        XCTAssertNil(backend.autoTuneStore.record(keyOf(try backend.configStore.read().model)), "busy is not a skip: it is tried again later")

        // Once it is quiet, it starts.
        await tuneAndWait(backend)
    }

    func testTurnedOffNothingStarts() async throws {
        let fixture = try BackendFixture(self)
        fixture.runtime.state = .ready
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        try backend.setAutoTune(enabled: false)
        XCTAssertFalse(backend.autoTuneEnabled)
        let check = await backend.autoTuneCheck()
        XCTAssertEqual(check, .nothing("off"))
        XCTAssertTrue(rig.launched.isEmpty)
        try backend.setAutoTune(enabled: true)
        await tuneAndWait(backend)
    }
}
