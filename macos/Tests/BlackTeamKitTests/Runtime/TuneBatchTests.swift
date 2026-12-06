import XCTest
@testable import BlackTeamKit

private let GiB = 1024 * 1024 * 1024
private let MiB = 1024 * 1024

/// A llama-server that knows every flag the tuner cares about, batch sizes included.
private let batchHelp = """
--port N  --threads N  --threads-batch N  --batch-size N  --ubatch-size N  --cache-ram N  --flash-attn  --cache-type-k  --cache-type-v
--jinja  --no-webui  --alias  --n-gpu-layers N  --rpc SERVERS  --tensor-split N
"""

private let cluster = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:51021"], tensorSplit: [40, 60], totalPoolGiB: 30, perNodeAllocatedGiB: [8, 12])

/// A 16 GiB guest lending 6 GiB with plenty left: the watchdog is calm and the lending margin (5,632 MiB) is kept.
private let calmGuest = TuneGuestSample(name: "Guest", totalBytes: 16 * GiB, availableBytes: 10 * GiB, rpcServerRSS: 4 * GiB, leasedBytes: 6 * GiB)

/// The prompts the speed test sent, by word count.
private final class PromptLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _words: [Int] = []
    var words: [Int] { lock.lock(); defer { lock.unlock() }; return _words }
    func add(_ count: Int) { lock.lock(); _words.append(count); lock.unlock() }
}

private let droppedNote = "Left Guest with much less free memory than the usual batch sizes did."

final class TuneBatchTests: XCTestCase {
    let machine = TuneHardware(cpu: "Test CPU", cores: 6, threads: 12, memoryTotal: 32 * GiB, memoryAvailable: 24 * GiB)

    // MARK: Saved settings

    func testOldSavedSettingsWithoutBatchSizesDecodeAsNotTuned() throws {
        let old = #"{"threads":6,"context":32768,"gpuLayers":0,"draft":true}"#
        let settings = try JSONDecoder().decode(TuneSettings.self, from: Data(old.utf8))
        XCTAssertEqual(settings, TuneSettings(threads: 6, context: 32768, gpuLayers: 0, draft: true))
        XCTAssertNil(settings.batch)
        XCTAssertNil(settings.ubatch)
        XCTAssertNil(settings.launchBatch)
        // A whole stored entry from before, too.
        let entry = #"{"key":"k","name":"M","kind":"tuned","settings":\#(old),"speed":{"promptTokensPerSecond":50,"generationTokensPerSecond":10,"memoryBytes":0},"date":"2026-01-01T00:00:00Z","launches":3,"tried":[]}"#
        XCTAssertNil(try JSONDecoder().decode(TuneEntry.self, from: Data(entry.utf8)).settings?.launchBatch)
        // Untuned settings are saved without the keys; tuned ones round-trip.
        let text = String(decoding: try JSONEncoder().encode(settings), as: UTF8.self)
        XCTAssertFalse(text.contains("batch"))
        let tuned = TuneSettings(threads: 6, context: 32768, batch: 1024, ubatch: 512)
        XCTAssertEqual(try JSONDecoder().decode(TuneSettings.self, from: JSONEncoder().encode(tuned)), tuned)
        XCTAssertEqual(tuned.launchBatch, LaunchBatch(batch: 1024, ubatch: 512))
    }

    func testAStoredBatchReachesTheLaunchAndAnUntunedOneClearsIt() throws {
        let files = try RuntimeFixture(self)
        let model = files.config.model
        defer { TunedBatches.shared.set(nil, for: model.file) }
        let store = TuningStore(stateDir: files.stateDir)
        let fingerprint = tuneFingerprint(model: model, hardware: machine)
        var entry = TuneEntry(key: keyOf(model), name: model.name, kind: "tuned", settings: TuneSettings(threads: 3, context: 32768, batch: 512, ubatch: 256),
                              speed: TuneSpeed(promptTokensPerSecond: 50, generationTokensPerSecond: 10), fingerprint: fingerprint,
                              date: "2026-01-01T00:00:00Z", launches: 4, tried: [])
        try store.save(entry)
        let hook = tunedLaunch(store: store, hardware: { self.machine })
        let started = hook(model)
        XCTAssertEqual(TunedBatches.shared.batch(for: model.file), LaunchBatch(batch: 512, ubatch: 256))
        let plan = planLaunch(model: started, port: 1, keyFile: "/k", cores: 6, help: batchHelp)
        XCTAssertEqual(plan.args[plan.args.firstIndex(of: "--batch-size")! + 1], "512")
        XCTAssertEqual(plan.args[plan.args.firstIndex(of: "--ubatch-size")! + 1], "256")
        // A result without batch sizes leaves today's defaults.
        entry.settings = TuneSettings(threads: 3, context: 32768)
        try store.save(entry)
        _ = hook(model)
        XCTAssertNil(TunedBatches.shared.batch(for: model.file))
        let untuned = planLaunch(model: model, port: 1, keyFile: "/k", cores: 6, help: batchHelp)
        XCTAssertEqual(untuned.args[untuned.args.firstIndex(of: "--batch-size")! + 1], "256")
    }

    // MARK: Candidates

    func testAClusterLaunchTriesTheFiveBatchPairs() {
        let pairs = tuneBatchCandidates(support: supportOf(batchHelp), cluster: cluster).map { [$0.batch, $0.ubatch] }
        XCTAssertEqual(pairs, [[128, 64], [256, 128], [512, 256], [1024, 512], [2048, 512]])
        // Nothing to try alone, or with a build that has no batch flags.
        XCTAssertEqual(tuneBatchCandidates(support: supportOf(batchHelp), cluster: nil), [])
        XCTAssertEqual(tuneBatchCandidates(support: supportOf(batchHelp), cluster: ClusterLaunchPlan(rpcTargets: [], tensorSplit: [], totalPoolGiB: 0, perNodeAllocatedGiB: [])), [])
        XCTAssertEqual(tuneBatchCandidates(support: supportOf("--port N --threads N --rpc SERVERS"), cluster: cluster), [])
    }

    // MARK: Rejection

    func testBatchPairsThatAreUnsafeOrSlowerAtWritingAreRejectedWithANote() {
        let baseline = TuneSpeed(promptTokensPerSecond: 100, generationTokensPerSecond: 10)
        let faster = TuneSpeed(promptTokensPerSecond: 200, generationTokensPerSecond: 10)
        XCTAssertNil(tuneBatchRejection(speed: faster, failure: nil, guests: [calmGuest], baseline: baseline))
        XCTAssertNil(tuneBatchRejection(speed: TuneSpeed(promptTokensPerSecond: 200, generationTokensPerSecond: 9.1), failure: nil, guests: [], baseline: baseline))

        let failed = tuneBatchRejection(speed: nil, failure: "Out of memory.", guests: [], baseline: baseline)
        XCTAssertEqual(failed, "Did not start: Out of memory.")

        // RPC memory 1 GiB over its lease: the watchdog trips.
        var greedy = calmGuest
        greedy.rpcServerRSS = 7 * GiB
        XCTAssertTrue(tuneBatchRejection(speed: faster, failure: nil, guests: [calmGuest, greedy], baseline: baseline)?.hasPrefix("Memory watchdog on Guest:") == true)
        var starved = calmGuest
        starved.availableBytes = 512 * MiB
        XCTAssertTrue(tuneBatchRejection(speed: faster, failure: nil, guests: [starved], baseline: baseline)?.contains("below 1 GiB") == true)

        // Below the 5,632 MiB lending reserve of a 16 GiB guest: with no baseline reading that is not a reason alone (a 16 GB guest lending
        // its default is always there); against the usual batch sizes' reading, a big drop is.
        var tight = calmGuest
        tight.availableBytes = 5400 * MiB
        XCTAssertNil(tuneBatchRejection(speed: faster, failure: nil, guests: [tight], baseline: baseline))
        XCTAssertEqual(tuneBatchRejection(speed: faster, failure: nil, guests: [tight], baseline: baseline, baselineGuests: [calmGuest]), droppedNote)
        // Worker memory 300 MiB over the lease: refused at the 256 MiB mark, before the watchdog's critical 512 MiB.
        var over = calmGuest
        over.rpcServerRSS = 6 * GiB + 300 * MiB
        XCTAssertEqual(tuneBatchRejection(speed: faster, failure: nil, guests: [over], baseline: baseline), "Memory watchdog on Guest: RPC memory exceeds lease by 256 MiB.")

        XCTAssertEqual(tuneBatchRejection(speed: TuneSpeed(promptTokensPerSecond: 300, generationTokensPerSecond: 8.9), failure: nil, guests: [calmGuest], baseline: baseline),
                       "Writing speed dropped more than 10%.")
    }

    // MARK: The tuner

    private func tuner(behave: @escaping @Sendable (LaunchBatch?) -> (TuneRig.Behaviour, [TuneGuestSample]),
                       options: TuneOptions? = nil, prompts: PromptLog) throws -> (tuner: ModelTuner, model: ModelConfig, rig: TuneRig, store: TuningStore) {
        let files = try RuntimeFixture(self)
        let model = files.config.model
        let rig = TuneRig()
        rig.behave = { started in behave(TunedBatches.shared.batch(for: started.file)).0 }
        let store = TuningStore(stateDir: files.stateDir)
        let hardware = machine
        let environment = TuneEnvironment(help: { _ in batchHelp }, hardware: { hardware }, memory: { _ in rig.resident }, uptime: { rig.clock },
                                          now: { Date(timeIntervalSince1970: 1_800_000_000) },
                                          guests: { behave(TunedBatches.shared.batch(for: model.file)).1 })
        let trial: @Sendable (ConfigStore, Int) -> BackendRuntime = { scratch, _ in TrialRuntime(rig, (try? scratch.read().model) ?? ModelConfig()) }
        let fetch = rig.fetch
        let logged: HTTPFetch = { request in
            if let body = request.httpBody, let prompt = try? JSONValue.parse(body)["prompt"]?.string {
                prompts.add(prompt.split(separator: " ").count)
            }
            return try await fetch(request)
        }
        var settings = options ?? TuneOptions()
        if options == nil { settings.maxLaunches = 1 }
        let tuner = ModelTuner(main: StubRuntime(), configStore: files.store, store: store, trial: trial, fetch: logged, environment: environment, options: settings)
        return (tuner, model, rig, store)
    }

    func testTheClusterTunerKeepsTheFastestSafeBatchPairAndNotesEveryRejection() async throws {
        let prompts = PromptLog()
        var tight = calmGuest
        tight.availableBytes = 5400 * MiB
        var greedy = calmGuest
        greedy.rpcServerRSS = 7 * GiB
        let setup = try tuner(behave: { pair in
            switch pair.map({ [$0.batch, $0.ubatch] }) {
            case nil: return (.init(prompt: 100, generation: 10), [calmGuest])
            case [128, 64]?: return (.init(failure: "Out of memory."), [calmGuest])
            case [256, 128]?: return (.init(prompt: 150, generation: 10), [greedy])
            case [512, 256]?: return (.init(prompt: 200, generation: 10), [tight])
            case [1024, 512]?: return (.init(prompt: 300, generation: 8.5), [calmGuest])
            default: return (.init(prompt: 120, generation: 9.5), [calmGuest])
            }
        }, prompts: prompts)
        defer { TunedBatches.shared.set(nil, for: setup.model.file) }

        let entry = try await setup.tuner.optimize(setup.model, cluster: cluster)
        XCTAssertEqual(entry.settings?.launchBatch, LaunchBatch(batch: 2048, ubatch: 512))
        XCTAssertEqual(setup.store.entry(entry.key)?.settings?.batch, 2048)
        // The first measurement, the usual batch sizes, then the five pairs.
        XCTAssertEqual(entry.launches, 7)
        func note(_ label: String) -> String? { entry.tried.first { $0.label == label }?.note }
        XCTAssertEqual(note("batch 128/64"), "Did not start: Out of memory.")
        XCTAssertTrue(note("batch 256/128")?.hasPrefix("Memory watchdog on Guest:") == true)
        XCTAssertEqual(note("batch 512/256"), droppedNote)
        XCTAssertEqual(note("batch 1024/512"), "Writing speed dropped more than 10%.")
        XCTAssertNil(note("batch 2048/512"))
        XCTAssertEqual(entry.tried.first { $0.label == "usual batch sizes" }?.promptTokensPerSecond, 100)
        // The batch test reads a long text (8-12k tokens at ~1.3 tokens a word); the first measurement a short one.
        // Seven launches, six speed tests: 128/64 never started.
        XCTAssertEqual(prompts.words.count, 6)
        XCTAssertLessThan(prompts.words[0], 1000)
        for words in prompts.words.dropFirst() { XCTAssertTrue((6200...9200).contains(words), "\(words) words") }
        // The pair under test was only lent to the launch: nothing is left behind.
        XCTAssertNil(TunedBatches.shared.batch(for: setup.model.file))
        XCTAssertTrue(entry.summary().contains("batch 2048/512"))
    }

    func testWhenNoPairWinsTheUsualBatchSizesStay() async throws {
        let prompts = PromptLog()
        let setup = try tuner(behave: { pair in
            pair == nil ? (.init(prompt: 100, generation: 10), [calmGuest]) : (.init(prompt: 101, generation: 10), [calmGuest])
        }, prompts: prompts)
        let entry = try await setup.tuner.optimize(setup.model, cluster: cluster)
        XCTAssertNil(entry.settings?.batch)
        XCTAssertNil(entry.settings?.ubatch)
        XCTAssertEqual(entry.tried.filter { $0.note == "Not faster." }.count, 5)
    }

    func testWithoutAClusterNoBatchSizesAreTried() async throws {
        let prompts = PromptLog()
        let setup = try tuner(behave: { _ in (.init(prompt: 100, generation: 10), [calmGuest]) }, prompts: prompts)
        let entry = try await setup.tuner.optimize(setup.model)
        XCTAssertNil(entry.settings?.batch)
        XCTAssertEqual(entry.launches, 1)
        XCTAssertFalse(entry.tried.contains { $0.label.contains("batch") })
    }

    // MARK: Judged against the same guest with the usual batch sizes

    /// A 16 GiB guest lending its default 5 GiB: about 4.4 GiB available (below the 5,632 MiB reserve) and a 1.6 GiB worker, in every trial.
    private let lender = TuneGuestSample(name: "Guest", totalBytes: 16 * GiB, availableBytes: 4506 * MiB, rpcServerRSS: 1638 * MiB, leasedBytes: 5 * GiB)

    func testAGuestAlreadyUnderItsReserveWithTheUsualSizesDoesNotRejectEveryPair() async throws {
        // The third live test: read/write tok/s by pair, the guest steady at 4.4 GiB available throughout.
        let speeds: [String: (Double, Double)] = ["128/64": (294, 23.0), "256/128": (316, 23.0), "512/256": (347, 23.2), "1024/512": (349, 23.3), "2048/512": (348, 22.5)]
        let sample = lender
        let setup = try tuner(behave: { pair in
            guard let pair, let s = speeds["\(pair.batch)/\(pair.ubatch)"] else { return (.init(prompt: 300, generation: 22.5), [sample]) }
            return (.init(prompt: s.0, generation: s.1), [sample])
        }, prompts: PromptLog())
        defer { TunedBatches.shared.set(nil, for: setup.model.file) }
        let entry = try await setup.tuner.optimize(setup.model, cluster: cluster)
        // Each pair must read 3% faster than the best so far: 256/128 (316 vs 300) and 512/256 (347 vs 316) do; 1024/512 (349 vs 347) is
        // inside 1%, so the smaller pair stays and holds less memory. 128/64 (294) was not faster than the usual sizes.
        XCTAssertEqual(entry.settings?.launchBatch, LaunchBatch(batch: 512, ubatch: 256))
        XCTAssertNil(entry.tried.first { $0.label == "batch 256/128" }?.note)
        XCTAssertEqual(entry.tried.first { $0.label == "batch 128/64" }?.note, "Not faster.")
        XCTAssertEqual(entry.tried.first { $0.label == "batch 1024/512" }?.note, "Not faster.")
        XCTAssertFalse(entry.tried.contains { $0.note?.contains("Memory watchdog") == true })
    }

    func testAPairIsStillRefusedWhenItPushesAGuestUnderOneGiBOrPastItsLease() {
        let baseline = TuneSpeed(promptTokensPerSecond: 300, generationTokensPerSecond: 22.5)
        let faster = TuneSpeed(promptTokensPerSecond: 349, generationTokensPerSecond: 23.3)
        func verdict(_ change: (inout TuneGuestSample) -> Void) -> String? {
            var g = lender; change(&g)
            return tuneBatchRejection(speed: faster, failure: nil, guests: [g], baseline: baseline, baselineGuests: [lender])
        }
        XCTAssertNil(verdict { _ in })
        XCTAssertTrue(verdict { $0.availableBytes = 900 * MiB }?.contains("below 1 GiB") == true)
        XCTAssertTrue(verdict { $0.rpcServerRSS = 5 * GiB + 600 * MiB }?.hasPrefix("Memory watchdog on Guest:") == true)
        XCTAssertTrue(verdict { $0.rpcServerRSS = 5 * GiB + 300 * MiB }?.contains("256 MiB") == true)
        // A drop past the margin is refused; one inside it (noise) is not.
        XCTAssertEqual(tuneAvailableDropMargin(baseline: lender.availableBytes), 512 * MiB)
        XCTAssertEqual(verdict { $0.availableBytes = lender.availableBytes - 600 * MiB }, droppedNote)
        XCTAssertNil(verdict { $0.availableBytes = lender.availableBytes - 400 * MiB })
        // On a big guest the margin is a tenth of what it had.
        XCTAssertEqual(tuneAvailableDropMargin(baseline: 20 * GiB), 2 * GiB)
        // A guest with no reading in the baseline is judged by the absolute rules only.
        XCTAssertNil(tuneBatchRejection(speed: faster, failure: nil, guests: [lender], baseline: baseline, baselineGuests: [TuneGuestSample(name: "Other", totalBytes: 16 * GiB, availableBytes: 20 * GiB, rpcServerRSS: 0, leasedBytes: 0)]))
    }

    // MARK: The person's thread count on a cluster

    func testAClusterKeepsThePersonsThreadsAndAMachineAloneUsesItsCores() {
        var model = ModelConfig()
        model.threads = 4
        let support = supportOf(batchHelp)
        XCTAssertEqual(tuneBaseline(model: model, support: support, hardware: machine, context: 65536, cluster: true).threads, 4)
        XCTAssertEqual(tuneBaseline(model: model, support: support, hardware: machine, context: 65536).threads, 6)
    }

    func testTheClusterTunerStoresThePersonsThreads() async throws {
        let setup = try tuner(behave: { _ in (.init(prompt: 100, generation: 10), [self.lender]) }, prompts: PromptLog())
        defer { TunedBatches.shared.set(nil, for: setup.model.file) }
        var model = setup.model
        model.threads = 4
        let entry = try await setup.tuner.optimize(model, cluster: cluster)
        XCTAssertEqual(entry.settings?.threads, 4)
    }

    // MARK: The window's time budget on a cluster

    func testTheProgressBudgetIsTheClusterOneOnAClusterRun() {
        let state = TuneState()
        XCTAssertTrue(state.begin(key: "k", name: "M", server: false, budget: TuneOptions().budgetSeconds))
        XCTAssertEqual(state.json["budgetSeconds"]?.double, 180)
        let options = TuneOptions()
        state.setBudget(options.clusterBudgetSeconds + options.batchBudgetSeconds)
        XCTAssertEqual(state.json["budgetSeconds"]?.double, 2100)
    }
}
