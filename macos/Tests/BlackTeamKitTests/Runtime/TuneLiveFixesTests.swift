import XCTest
@testable import BlackTeamKit

private let GiB = 1024 * 1024 * 1024

private let clusterHelp = """
--port N  --threads N  --threads-batch N  --batch-size N  --ubatch-size N  --cache-ram N  --flash-attn  --cache-type-k  --cache-type-v
--jinja  --no-webui  --alias  --n-gpu-layers N  --rpc SERVERS  --tensor-split N
"""
private let peers = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:51021"], tensorSplit: [40, 60], totalPoolGiB: 30, perNodeAllocatedGiB: [8, 12])
private let calmGuest = TuneGuestSample(name: "Guest", totalBytes: 16 * GiB, availableBytes: 10 * GiB, rpcServerRSS: 4 * GiB, leasedBytes: 6 * GiB)

private final class Startups: @unchecked Sendable {
    private let lock = NSLock()
    private var _ms: [Int] = []
    var ms: [Int] { lock.lock(); defer { lock.unlock() }; return _ms }
    func add(_ value: Int) { lock.lock(); _ms.append(value); lock.unlock() }
}

// Fixes from the second live cluster test: tuning never shrinks a context, stores what was used, tries batch sizes on a cluster, and
// a trial launch never takes the managed client port.
final class TuneLiveFixesTests: XCTestCase {
    /// A small host (4 GiB free): the old memory guess alone would have chosen 8,192 tokens of context.
    let small = TuneHardware(cpu: "Test CPU", cores: 6, threads: 12, performanceCores: 4, memoryTotal: 16 * GiB, memoryAvailable: 4 * GiB, appleSilicon: true)

    private func setup(hardware: TuneHardware, options: TuneOptions = TuneOptions(), startups: Startups = Startups(),
                       behave: @escaping @Sendable (ModelConfig, LaunchBatch?) -> TuneRig.Behaviour = { _, _ in .init(prompt: 100, generation: 10) })
        throws -> (tuner: ModelTuner, model: ModelConfig, rig: TuneRig, store: TuningStore) {
        let files = try RuntimeFixture(self)
        let rig = TuneRig()
        rig.behave = { started in behave(started, TunedBatches.shared.batch(for: started.file)) }
        let store = TuningStore(stateDir: files.stateDir)
        let environment = TuneEnvironment(help: { _ in clusterHelp }, hardware: { hardware }, memory: { _ in rig.resident }, uptime: { rig.clock },
                                          guests: { [calmGuest] })
        let trial: @Sendable (ConfigStore, Int) -> BackendRuntime = { scratch, ms in
            startups.add(ms)
            return TrialRuntime(rig, (try? scratch.read().model) ?? ModelConfig())
        }
        let tuner = ModelTuner(main: StubRuntime(), configStore: files.store, store: store, trial: trial, fetch: rig.fetch, environment: environment, options: options)
        return (tuner, files.config.model, rig, store)
    }

    // MARK: The context is never lowered

    func testAClusterModelKeepsThePersonsContextAndAHarnessSizedOneAtLeast() async throws {
        let s = try setup(hardware: small)
        var model = s.model
        model.context = 65536
        defer { TunedBatches.shared.set(nil, for: model.file) }
        let entry = try await s.tuner.optimize(model, cluster: peers)
        XCTAssertEqual(entry.settings?.context, 65536)
        XCTAssertTrue(s.rig.launched.allSatisfy { $0.context >= 65536 }, "\(s.rig.launched.map(\.context))")
        XCTAssertFalse(entry.tried.contains { $0.note?.contains("too small") == true })
    }

    func testNoTunedContextIsEverBelowWhatAHarnessNeedsOrThePersonSet() async throws {
        for (set, expected) in [(4096, tuneHarnessContext), (16384, 16384), (40000, 40000), (65536, 65536)] {
            for cluster in [nil, peers] as [ClusterLaunchPlan?] {
                let s = try setup(hardware: small)
                var model = s.model
                model.context = set
                defer { TunedBatches.shared.set(nil, for: model.file) }
                let entry = try await s.tuner.optimize(model, cluster: cluster)
                XCTAssertGreaterThanOrEqual(try XCTUnwrap(entry.settings?.context), expected, "set \(set), cluster \(cluster != nil)")
                XCTAssertTrue(s.rig.launched.allSatisfy { $0.context >= expected })
            }
        }
        // The steps themselves, whatever the memory.
        XCTAssertEqual(tuneContextSteps(training: nil, modelBytes: 60 * GiB, available: 8 * GiB, minimum: 65536), [65536])
        XCTAssertEqual(tuneContextSteps(training: nil, modelBytes: GiB, available: 64 * GiB, minimum: 65536, cluster: true), [65536])
        XCTAssertEqual(tuneContextSteps(training: nil, modelBytes: GiB, available: 64 * GiB, minimum: 16384), [65536, 32768, 16384])
        XCTAssertEqual(tuneContextSteps(training: nil, modelBytes: GiB, available: 64 * GiB, minimum: 40000), [65536, 40000])
        XCTAssertEqual(tuneContextSteps(training: 4096, modelBytes: GiB, available: 64 * GiB, minimum: 16384), [4096], "never beyond what the model trained for")
    }

    func testStoredSettingsAreWhatTheTestLaunchUsed() async throws {
        let s = try setup(hardware: small)
        defer { TunedBatches.shared.set(nil, for: s.model.file) }
        let entry = try await s.tuner.optimize(s.model, cluster: peers)
        // Apple silicon launches with every layer on the graphics chip: 999 is stored, not 0.
        XCTAssertEqual(entry.settings?.gpuLayers, 999)
        XCTAssertTrue(s.rig.launched.allSatisfy { $0.gpuLayers == 999 })
        let plain = TuneHardware(cpu: "Test CPU", cores: 6, memoryTotal: 16 * GiB)
        let support = supportOf(clusterHelp)
        XCTAssertEqual(tuneBaseline(model: s.model, support: support, hardware: plain, context: 8192).gpuLayers, 0)
        var own = s.model; own.gpuLayers = 20
        XCTAssertEqual(tuneBaseline(model: own, support: support, hardware: small, context: 8192).gpuLayers, 20)
        XCTAssertEqual(tuneBaseline(model: s.model, support: supportOf("--port N"), hardware: small, context: 8192).gpuLayers, 0)
    }

    // MARK: A tuned entry that shrank the context is not used

    func testAStoredResultThatShrankTheContextIsIgnoredAndRemoved() throws {
        let files = try RuntimeFixture(self)
        let store = TuningStore(stateDir: files.stateDir)
        let model = files.config.model
        let bad = TuneEntry(key: keyOf(model), name: model.name, kind: "tuned", settings: TuneSettings(threads: 10, context: 8192, gpuLayers: 0),
                            speed: TuneSpeed(promptTokensPerSecond: 1, generationTokensPerSecond: 1), fingerprint: nil, date: "2026-12-05T00:00:00Z", launches: 1, tried: [])
        try store.save(bad)
        XCTAssertNil(store.entry(keyOf(model)))
        XCTAssertTrue(store.all().isEmpty)
        XCTAssertEqual(store.discardUnusable().map(\.key), [keyOf(model)])
        XCTAssertTrue(store.discardUnusable().isEmpty, "gone from the file")
        var good = bad
        good.settings?.context = 32768
        try store.save(good)
        XCTAssertNotNil(store.entry(keyOf(model)))
    }

    func testTheBackendRaisesAContextThatABadResultHadShrunk() async throws {
        let fixture = try BackendFixture(self)
        let backend = try fixture.make()
        var model = try backend.configStore.read().model
        model.context = 8192
        try backend.savedModels.replace(model)
        try backend.configStore.save(["model": ["context": .number(8192)]])
        let bad = TuneEntry(key: keyOf(model), name: model.name, kind: "tuned", settings: TuneSettings(threads: 10, context: 8192, gpuLayers: 0),
                            speed: TuneSpeed(promptTokensPerSecond: 1, generationTokensPerSecond: 1), fingerprint: nil, date: "2026-12-05T00:00:00Z", launches: 1, tried: [])
        try backend.tuning.save(bad)
        backend.repairShrunkenTuning()
        XCTAssertEqual(backend.savedModels.find(keyOf(model))?.context, tuneRepairedContext)
        XCTAssertEqual(try backend.configStore.read().model.context, tuneRepairedContext)
        XCTAssertNil(backend.tuning.entry(keyOf(model)))
        // A person's own small context, with no bad result behind it, is left alone.
        var mine = try backend.configStore.read().model
        mine.context = 4096
        try backend.savedModels.replace(mine)
        backend.repairShrunkenTuning()
        XCTAssertEqual(backend.savedModels.find(keyOf(mine))?.context, 4096)
    }

    // MARK: A cluster run: batch sizes, no thread trials, time for a lazy load

    func testAClusterRunTriesTheBatchSizesAndNoThreadCounts() async throws {
        let startups = Startups()
        let s = try setup(hardware: small, startups: startups)
        var model = s.model
        model.context = 65536
        defer { TunedBatches.shared.set(nil, for: model.file) }
        let entry = try await s.tuner.optimize(model, cluster: peers)
        XCTAssertTrue(entry.tried.contains { $0.label == "usual batch sizes" })
        XCTAssertEqual(entry.tried.filter { $0.label.hasPrefix("batch ") && $0.label != "batch sizes" }.count, 5)
        XCTAssertFalse(entry.tried.contains { $0.label.contains("threads") && $0.label != s.rig.launched.first.map { "\($0.threads) threads, 65536 context" } })
        XCTAssertEqual(Set(s.rig.launched.map(\.threads)).count, 1, "the host's threads are not varied on a cluster")
        // Every test launch may wait for a slow first load.
        XCTAssertTrue(startups.ms.allSatisfy { $0 == 300_000 }, "\(startups.ms)")
        // Alone, a launch gets the usual two minutes and thread counts are still tried.
        let alone = Startups()
        let t = try setup(hardware: small, options: { var o = TuneOptions(); o.maxLaunches = 4; return o }(), startups: alone)
        _ = try await t.tuner.optimize(t.model)
        XCTAssertTrue(alone.ms.allSatisfy { $0 <= 120_000 })
        XCTAssertGreaterThan(Set(t.rig.launched.map(\.threads)).count, 1)
    }

    // MARK: The manual sweep: which pair the tuner picks

    func testTheTunerPicks1024Over2048WhenTheLastStepIsUnderThreePercent() async throws {
        // Two machines, 40/60, 65,536 context, a 3,336-token prompt: reading speed by pair from the orchestrator's sweep
        // (256/128 was not measured; 220 stands in).
        let reading: [String: Double] = ["128/64": 190, "256/128": 220, "512/256": 246, "1024/512": 276, "2048/512": 278]
        let s = try setup(hardware: small) { _, pair in
            .init(prompt: pair.map { reading[$0.label] ?? 0 } ?? 190, generation: 11)
        }
        var model = s.model
        model.context = 65536
        defer { TunedBatches.shared.set(nil, for: model.file) }
        let entry = try await s.tuner.optimize(model, cluster: peers)
        // A pair must beat the best so far by 3% (`minimumGain`): 278 against 276 is noise, so the smaller pair stays and holds less memory.
        XCTAssertEqual(entry.settings?.launchBatch, LaunchBatch(batch: 1024, ubatch: 512))
        XCTAssertEqual(entry.tried.first { $0.label == "batch 2048/512" }?.note, "Not faster.")
        XCTAssertEqual(entry.settings?.context, 65536)
    }

    // MARK: A trial launch never takes the managed client port

    private func qwen4Fixture() throws -> (files: RuntimeFixture, keyFile: String) {
        let files = try RuntimeFixture(self)
        writeGGUF(files.model, [.string("general.architecture", "qwen4exp")])
        try files.store.save(files.config)
        let keyFile = files.dir + "/client.key"
        FileManager.default.createFile(atPath: keyFile, contents: Data(String(repeating: "k", count: 40).utf8), attributes: [.posixPermissions: 0o600])
        return (files, keyFile)
    }

    #if canImport(Darwin)
    func testATrialLaunchUsesAFreePortWhileTheManagedAddressIsTaken() async throws {
        let (files, keyFile) = try qwen4Fixture()
        // Something (the real launch) already holds the managed port.
        let held = try await reserveLoopbackPort()
        let holder = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(held).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(holder, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        _ = listen(holder, 1)
        defer { close(holder) }
        setenv("BLACK_TEAM_CLUSTER_PORT", String(held), 1)
        setenv("BLACK_TEAM_CLUSTER_KEY_FILE", keyFile, 1)
        defer { unsetenv("BLACK_TEAM_CLUSTER_PORT"); unsetenv("BLACK_TEAM_CLUSTER_KEY_FILE") }
        let qwen = clusterHelp + "  --split-mode --load-mode --lazy-mode --ctx-checkpoints --no-warmup --device --api-key-file"
        func runtime(managed: Bool) -> ModelRuntime {
            let key = RuntimeBox("")
            let made = ModelRuntime(configStore: files.store, spawn: { launch, onExit in
                let file = launch.arguments[launch.arguments.firstIndex(of: "--api-key-file")! + 1]
                key.value = (try! String(contentsOfFile: file, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
                return FakeChild(onExit: onExit)
            }, fetch: { r in
                let url = r.url!
                if url.path == "/health" { return (Data(#"{"status":"ok"}"#.utf8), response(url)) }
                if r.value(forHTTPHeaderField: "Authorization") != "Bearer \(key.value)" { return (Data("{}".utf8), response(url, 401)) }
                return (Data(#"{"model_path":"\#(files.model)","total_slots":1}"#.utf8), response(url))
            },
                                    reservePort: { 45377 }, help: { _ in qwen }, appleSilicon: true, cores: { 4 },
                                    startupTimeoutMs: 3000, pollIntervalMs: 1, stopTimeoutMs: 20, killTimeoutMs: 20, managedClientAddress: managed)
            addTeardownBlock { try? await made.dispose() }
            return made
        }
        // The real launch wants the managed port and cannot have it while it is held.
        let real = runtime(managed: true)
        await real.setClusterPlan(peers)
        do { _ = try await real.start(); XCTFail("expected the port to be unavailable") } catch {
            XCTAssertEqual((error as? BlackTeamError)?.message, "Could not reserve a local model port.")
        }
        // A trial launch takes a free one and starts.
        let trial = runtime(managed: false)
        await trial.setClusterPlan(peers)
        let endpoint = try await trial.start()
        XCTAssertTrue(endpoint.contains("45377"), endpoint)
    }
    #endif

    // MARK: A passing failure is not remembered

    func testAFailureWithAPassingCauseIsNotRememberedAsLasting() throws {
        XCTAssertFalse(autoTuneFailureIsLasting("Could not reserve a local model port."))
        XCTAssertFalse(autoTuneFailureIsLasting("DeadlineExceeded"))
        XCTAssertFalse(autoTuneFailureIsLasting("The model did not start within the time limit."))
        XCTAssertTrue(autoTuneFailureIsLasting("The model did not report its speed. Choose a current llama.cpp release."))
        XCTAssertTrue(autoTuneFailureIsLasting(nil))
        // A record an older version left behind for such a cause no longer blocks a new try.
        let files = try RuntimeFixture(self)
        let model = files.config.model
        let machine = TuneHardware(cpu: "Test CPU", cores: 6, memoryTotal: 16 * GiB)
        let now = tuneFingerprint(model: model, hardware: machine)
        let old = AutoTuneRecord(key: keyOf(model), outcome: "failed", fingerprint: now, date: "2026-12-05T00:00:00Z", reason: "Could not reserve a local model port.")
        XCTAssertEqual(autoTuneDecision(model: model, entry: nil, record: old, now: now), .tune)
        var lasting = old
        lasting.reason = "The model did not report its speed."
        XCTAssertEqual(autoTuneDecision(model: model, entry: nil, record: lasting, now: now), .failed)
    }

    func testABackendRunThatFailedForAPassingCauseLeavesNoRecord() throws {
        let fixture = try BackendFixture(self)
        let backend = try fixture.make()
        let model = try backend.configStore.read().model
        backend.autoTuneFinished(model, auto: true, outcome: .failed("Could not reserve a local model port."))
        XCTAssertNil(backend.autoTuneStore.record(keyOf(model)))
        backend.autoTuneFinished(model, auto: true, outcome: .failed("The model did not report its speed."))
        XCTAssertEqual(backend.autoTuneStore.record(keyOf(model))?.outcome, "failed")
    }
}
