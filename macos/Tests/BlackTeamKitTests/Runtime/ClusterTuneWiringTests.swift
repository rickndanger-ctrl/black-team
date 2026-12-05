import XCTest
@testable import BlackTeamKit

private let GiB = 1024 * 1024 * 1024

/// A llama-server that knows the batch flags, so a cluster launch has batch pairs to try.
private let batchHelp = """
--port N  --threads N  --threads-batch N  --batch-size N  --ubatch-size N  --cache-ram N  --flash-attn  --cache-type-k  --cache-type-v
--jinja  --no-webui  --alias  --n-gpu-layers N  --rpc SERVERS  --tensor-split N
"""

private let onePeer = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:51021"], tensorSplit: [40, 60], totalPoolGiB: 30, perNodeAllocatedGiB: [8, 12])
private let twoPeers = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:51021", "127.0.0.1:51022"], tensorSplit: [30, 30, 40], totalPoolGiB: 40,
                                         perNodeAllocatedGiB: [8, 8, 12])

/// A guest with plenty left: the watchdog is calm and the lending margin is kept.
private func calm(_ name: String) -> TuneGuestSample {
    TuneGuestSample(name: name, totalBytes: 16 * GiB, availableBytes: 10 * GiB, rpcServerRSS: 4 * GiB, leasedBytes: 6 * GiB)
}

/// A fake guest-memory reader: counts its reads and answers as told.
private final class GuestReads: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    var count: Int { lock.lock(); defer { lock.unlock() }; return _count }
    let answer: @Sendable () throws -> [TuneGuestSample]
    init(_ answer: @escaping @Sendable () throws -> [TuneGuestSample]) { self.answer = answer }
    func memory(names: [String]) -> TuneGuestMemory {
        TuneGuestMemory(names: names) { [self] in
            lock.lock(); _count += 1; lock.unlock()
            return try answer()
        }
    }
}

private func batchLabels(_ entry: TuneEntry) -> [String] { entry.tried.map(\.label).filter { $0.hasPrefix("batch ") && $0 != "batch sizes" } }
private let allPairs = ["batch 128/64", "batch 256/128", "batch 512/256", "batch 1024/512", "batch 2048/512"]

// Batch tuning is live: the Backend hands the model's cluster and a guest-memory reader to the tuner, the tuner tries every pair
// only when the guests' memory can be read, and a model running alone tries none.
final class ClusterTuneWiringTests: XCTestCase {
    let machine = TuneHardware(cpu: "Test CPU", cores: 6, threads: 12, memoryTotal: 32 * GiB, memoryAvailable: 24 * GiB)

    // MARK: The tuner

    private func tuner(_ rig: TuneRig = TuneRig()) throws -> (tuner: ModelTuner, model: ModelConfig) {
        let files = try RuntimeFixture(self)
        let hardware = machine
        // The environment's own reader must never be used when the Backend passes one.
        let environment = TuneEnvironment(help: { _ in batchHelp }, hardware: { hardware }, memory: { _ in rig.resident }, uptime: { rig.clock },
                                          guests: { XCTFail("the environment's guest reader was used"); return [] })
        var options = TuneOptions()
        options.maxLaunches = 1
        let trial: @Sendable (ConfigStore, Int) -> BackendRuntime = { scratch, _ in TrialRuntime(rig, (try? scratch.read().model) ?? ModelConfig()) }
        let tuner = ModelTuner(main: StubRuntime(), configStore: files.store, store: TuningStore(stateDir: files.stateDir), trial: trial,
                               fetch: rig.fetch, environment: environment, options: options)
        return (tuner, files.config.model)
    }

    func testWithReadableGuestMemoryAllFivePairsAreTried() async throws {
        let setup = try tuner()
        defer { TunedBatches.shared.set(nil, for: setup.model.file) }
        let reads = GuestReads { [calm("Studio"), calm("Mini")] }
        let entry = try await setup.tuner.optimize(setup.model, cluster: twoPeers, guests: reads.memory(names: ["Studio", "Mini"]))
        XCTAssertEqual(batchLabels(entry), allPairs)
        XCTAssertFalse(entry.tried.contains { $0.note?.contains("could not be read") == true })
        // Read with the first measurement, the usual batch sizes, and each of the five pairs.
        XCTAssertEqual(reads.count, 7)
    }

    func testWhenGuestMemoryCannotBeReadOnlyTheDefaultPairIsTriedAndWhyIsNoted() async throws {
        let cases: [(plan: ClusterLaunchPlan, names: [String], reads: GuestReads, note: String)] = [
            (onePeer, ["Mini"], GuestReads { throw TuneGuestUnreadable(guest: "Mini", reason: "it did not answer") },
             "Guest memory could not be read on Mini (it did not answer); only the default 128/64 was tried."),
            (onePeer, ["Mini"], GuestReads { [] }, "Guest memory could not be read on Mini; only the default 128/64 was tried."),
            (twoPeers, ["Studio", "Mini"], GuestReads { [calm("Studio")] }, "Guest memory could not be read on Mini; only the default 128/64 was tried."),
            (onePeer, ["Mini"], GuestReads { throw URLError(.timedOut) }, ""),
        ]
        for (index, test) in cases.enumerated() {
            let setup = try tuner()
            defer { TunedBatches.shared.set(nil, for: setup.model.file) }
            let entry = try await setup.tuner.optimize(setup.model, cluster: test.plan, guests: test.reads.memory(names: test.names))
            XCTAssertEqual(batchLabels(entry), ["batch 128/64"], "case \(index)")
            let note = entry.tried.first { $0.label == "batch sizes" }?.note
            if test.note.isEmpty {
                XCTAssertTrue(note?.hasPrefix("Guest memory could not be read on Mini (") == true, "case \(index): \(note ?? "nil")")
                XCTAssertTrue(note?.hasSuffix("only the default 128/64 was tried.") == true, "case \(index)")
            } else {
                XCTAssertEqual(note, test.note, "case \(index)")
            }
            // The default pair was measured, not turned away for the unreadable memory.
            XCTAssertNotNil(entry.tried.first { $0.label == "batch 128/64" }?.promptTokensPerSecond, "case \(index)")
        }
        // Without names a guest counts as missing by the plan's target count.
        XCTAssertNil(tuneGuestMemoryProblem(.success([calm("A"), calm("B")]), names: [], expected: 2))
        XCTAssertEqual(tuneGuestMemoryProblem(.success([calm("A")]), names: [], expected: 2),
                       "Guest memory could not be read on a guest; only the default 128/64 was tried.")
    }

    func testMemoryThatStopsBeingReadablePartWayStopsTheLargerPairs() async throws {
        let rig = TuneRig()
        let setup = try tuner(rig)
        defer { TunedBatches.shared.set(nil, for: setup.model.file) }
        let file = setup.model.file
        // Readable with the usual sizes and 128/64; not from 256/128 on.
        let reads = GuestReads {
            if let pair = TunedBatches.shared.batch(for: file), pair.batch >= 256 { throw TuneGuestUnreadable(guest: "Mini", reason: "it did not answer") }
            return [calm("Mini")]
        }
        let entry = try await setup.tuner.optimize(setup.model, cluster: onePeer, guests: reads.memory(names: ["Mini"]))
        XCTAssertEqual(batchLabels(entry), ["batch 128/64", "batch 256/128"])
        XCTAssertEqual(entry.tried.first { $0.label == "batch 256/128" }?.note,
                       "Guest memory could not be read on Mini (it did not answer); only the default 128/64 was tried.")
        XCTAssertNotEqual(entry.settings?.launchBatch, LaunchBatch(batch: 256, ubatch: 128))
    }

    func testAModelRunningAloneTriesNoBatchPairsAndReadsNoGuest() async throws {
        let setup = try tuner()
        let reads = GuestReads { [calm("Mini")] }
        let entry = try await setup.tuner.optimize(setup.model, guests: reads.memory(names: ["Mini"]))
        XCTAssertTrue(batchLabels(entry).isEmpty)
        XCTAssertFalse(entry.tried.contains { $0.label.contains("batch") })
        XCTAssertEqual(reads.count, 0)
    }

    // MARK: Through the Backend

    private func backend(_ fixture: BackendFixture, _ rig: TuneRig) throws -> Backend {
        let tuneFetch = rig.fetch
        fixture.fetch = { request in
            if request.url?.path == "/slots" { return (Data(#"[{"id":0,"is_processing":false}]"#.utf8), response(request.url!)) }
            return try await tuneFetch(request)
        }
        let backend = try fixture.make()
        let hardware = machine
        backend.tuneEnvironment = TuneEnvironment(help: { _ in batchHelp }, hardware: { hardware }, memory: { _ in rig.resident }, uptime: { rig.clock })
        backend.tuneTrial = { scratch, _ in TrialRuntime(rig, (try? scratch.read().model) ?? ModelConfig()) }
        return backend
    }

    /// The cluster source the app wires from Instant Cluster, faked: counts how often the Backend asked.
    private final class Source: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked = 0
        var asked: Int { lock.lock(); defer { lock.unlock() }; return _asked }
        let reads = GuestReads { [calm("Mini")] }
        var cluster: TuneCluster? = TuneCluster(plan: onePeer, guests: TuneGuestMemory(read: { [] }))
        func answer() -> TuneCluster? {
            lock.lock(); _asked += 1; lock.unlock()
            return cluster.map { TuneCluster(plan: $0.plan, guests: reads.memory(names: ["Mini"])) }
        }
    }

    func testTheBackendPassesTheClusterAndItsGuestReaderOnAManualRun() async throws {
        let fixture = try BackendFixture(self)
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        let model = try backend.configStore.read().model
        defer { TunedBatches.shared.set(nil, for: model.file) }
        let source = Source()
        backend.setTuneCluster { source.answer() }

        let started = try await backend.optimize(key: keyOf(model))
        XCTAssertEqual(started, .started)
        await backend.waitForOptimize()
        XCTAssertEqual(backend.optimizeStatus()["done"]?.bool, true, "\(backend.optimizeStatus())")
        let entry = try XCTUnwrap(backend.tuning.entry(keyOf(model)))
        XCTAssertEqual(source.asked, 1)
        XCTAssertEqual(batchLabels(entry), allPairs)
        XCTAssertGreaterThan(source.reads.count, 0, "the guest reader the Backend was given is the one used")
        // Every test launch was a cluster launch: the guests were read on each.
        XCTAssertEqual(source.reads.count, rig.launched.count)
    }

    func testTheBackendPassesTheClusterAndItsGuestReaderOnTheAutomaticRun() async throws {
        let fixture = try BackendFixture(self)
        fixture.runtime.state = .ready
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        let model = try backend.configStore.read().model
        defer { TunedBatches.shared.set(nil, for: model.file) }
        let source = Source()
        backend.setTuneCluster { source.answer() }

        let check = await backend.autoTuneCheck()
        XCTAssertEqual(check, .started)
        XCTAssertEqual(backend.optimizeStatus()["auto"]?.bool, true)
        await backend.waitForOptimize()
        XCTAssertEqual(backend.optimizeStatus()["done"]?.bool, true, "\(backend.optimizeStatus())")
        let entry = try XCTUnwrap(backend.tuning.entry(keyOf(model)))
        XCTAssertEqual(source.asked, 1)
        XCTAssertEqual(batchLabels(entry), allPairs)
        XCTAssertEqual(source.reads.count, rig.launched.count)
    }

    func testTheBackendTunesAModelRunningAloneWithoutBatchPairs() async throws {
        let fixture = try BackendFixture(self)
        let rig = TuneRig()
        let backend = try backend(fixture, rig)
        let model = try backend.configStore.read().model
        // Not hosting a cluster: the source answers nil.
        let source = Source()
        source.cluster = nil
        backend.setTuneCluster { source.answer() }
        _ = try await backend.optimize(key: keyOf(model))
        await backend.waitForOptimize()
        let entry = try XCTUnwrap(backend.tuning.entry(keyOf(model)))
        XCTAssertEqual(source.asked, 1)
        XCTAssertFalse(entry.tried.contains { $0.label.contains("batch") })
        XCTAssertEqual(source.reads.count, 0)

        // No source at all (the command line, tests): the same.
        let alone = try BackendFixture(self)
        let other = try self.backend(alone, TuneRig())
        _ = try await other.optimize(key: keyOf(try other.configStore.read().model))
        await other.waitForOptimize()
        XCTAssertFalse(try XCTUnwrap(other.tuning.entry(keyOf(try other.configStore.read().model))).tried.contains { $0.label.contains("batch") })
    }

    // MARK: Instant Cluster's side

    func testInstantClusterGivesItsPlanAndAReaderThatReportsTheGuestsMemoryAsUnreadable() async throws {
        let trust = try ClusterTrustStore(dataDirectory: URL(fileURLWithPath: makeTemporaryFolder(self)))
        let coordinator = ClusterCoordinator(trustStore: trust, runtime: FakeClusterRuntime())
        let none = await coordinator.tuneCluster()
        XCTAssertNil(none, "not hosting: models are tuned to run alone")

        let peer = ClusterPeer(nodeId: "n1", name: "Mini", chip: "M4", totalMB: 16384, safeLendMB: 7168, linkType: .ethernet, clusterId: "home",
                               state: .ready, host: "192.168.1.2", tlsPort: 1234)
        try await coordinator.confirmAndStartHostCluster(selectedPeers: [peer], rpcTargets: ["127.0.0.1:1"], contextSize: 4096, modelGiB: 2,
                                                         hostSafeGiB: 10, commitmentAcknowledged: true)
        let cluster = try await XCTUnwrapAsync(await coordinator.tuneCluster())
        let active = await coordinator.snapshot().activePlan
        XCTAssertEqual(cluster.plan, active)
        XCTAssertEqual(cluster.guests.names, ["Mini"])
        let read: Result<[TuneGuestSample], Error>
        do { read = .success(try await cluster.guests.read()) } catch { read = .failure(error) }
        XCTAssertEqual(tuneGuestMemoryProblem(read, names: cluster.guests.names, expected: 1),
                       "Guest memory could not be read on Mini (it does not report its free memory to this Mac); only the default 128/64 was tried.")

        await coordinator.stopHostCluster()
        let stopped = await coordinator.tuneCluster()
        XCTAssertNil(stopped)
    }
}

private func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    let unwrapped = try await value()
    return try XCTUnwrap(unwrapped, file: file, line: line)
}
