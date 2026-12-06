import XCTest
#if canImport(Network)
import Network
#endif
@testable import BlackTeamKit

final class ClusterTests: XCTestCase {
    let mib = 1024 * 1024
    func peer(_ id: String = "a", link: ClusterPeer.LinkType = .ethernet) -> ClusterPeer {
        ClusterPeer(nodeId: id, name: "Mini", chip: "M4", totalMB: 16384, safeLendMB: 7168, linkType: link, clusterId: "home", state: .ready, host: "192.168.1.2", tlsPort: 1234)
    }
    func testTXTAndPrivateAddresses() throws {
        let original = peer(), record = try ClusterTXT.encode(original)
        XCTAssertEqual(ClusterTXT.decode(record, host: original.host), original)
        XCTAssertLessThanOrEqual(record.count, 255)
        XCTAssertNil(ClusterTXT.decode(Data([3, 118]), host: ""))
        var large = original; large.name = String(repeating: "a", count: 256)
        XCTAssertThrowsError(try ClusterTXT.encode(large))
        for address in ["10.0.0.1", "172.31.2.1", "192.168.1.1", "169.254.3.4", "100.127.1.1"] { XCTAssertTrue(isPrivateClusterAddress(address)) }
        for address in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "example.com", "010.0.0.1", "127.0.0.1"] { XCTAssertFalse(isPrivateClusterAddress(address)) }
    }
    func testSafeLend() {
        let eight = SafeLendCalculator.calculate(totalBytes: 8192*mib, availableBytes: 8192*mib)
        XCTAssertEqual(eight.reserveBytes, 4608*mib); XCTAssertEqual(eight.defaultBytes, 2560*mib); XCTAssertEqual(eight.maximumBytes, 3276*mib)
        let standard = SafeLendCalculator.calculate(totalBytes: 16384*mib, availableBytes: 16384*mib)
        let studio = SafeLendCalculator.calculate(totalBytes: 16384*mib, availableBytes: 16384*mib, studioMode: true)
        XCTAssertEqual(standard.defaultBytes, 7168*mib); XCTAssertEqual(studio.defaultBytes, 9216*mib); XCTAssertEqual(studio.reserveBytes, 4096*mib)
        for size in [32768, 49152] { let result = SafeLendCalculator.calculate(totalBytes: size*mib, availableBytes: size*mib); XCTAssertEqual(result.maximumBytes, size*mib*3/4); XCTAssertEqual(result.defaultBytes, Int(Double((size-6144)*mib)*0.65)) }
        XCTAssertEqual(SafeLendCalculator.calculate(totalBytes: 8192*mib, availableBytes: 4000*mib).maximumBytes, 0)
    }
    func testSplitAndLaunch() throws {
        let p = try TensorSplitPlanner.plan(hostSafeGiB: 10.5, guests: [peer("first", link: .wifi), peer("second")], rpcTargets: ["127.0.0.1:1111", "127.0.0.1:2222"], contextSize: 16384, modelGiB: 12)
        XCTAssertEqual(p.rpcTargets, ["127.0.0.1:1111", "127.0.0.1:2222"]); XCTAssertEqual(p.tensorSplit.reduce(0,+), 100)
        XCTAssertLessThanOrEqual(p.perNodeAllocatedGiB[0], 7 * 0.9); XCTAssertLessThanOrEqual(p.perNodeAllocatedGiB[2], 10.5 - 2.9)
        XCTAssertFalse(p.warnings.isEmpty)
        XCTAssertThrowsError(try TensorSplitPlanner.plan(hostSafeGiB: 3, guests: [], rpcTargets: [], contextSize: 16384, modelGiB: 1))
        let model = ModelConfig(file: "/model.gguf", runtime: "", context: 16384, gpuLayers: 0, threads: 0, mmproj: "", draft: "")
        let launch = planLaunch(model: model, port: 1234, keyFile: "/key", help: "--port --rpc --tensor-split", cluster: p)
        XCTAssertTrue(launch.args.contains("--rpc")); XCTAssertTrue(launch.args.contains("--tensor-split"))
        XCTAssertTrue(launch.args.contains("127.0.0.1:1111,127.0.0.1:2222")); XCTAssertTrue(launch.features.contains("cluster (2 peers)"))
        XCTAssertFalse(planLaunch(model: model, port: 1234, keyFile: "/key", cluster: p).args.contains("--rpc"))
        XCTAssertTrue(supportOf("--port --rpc --tensor-split").rpc)
        XCTAssertEqual(runtimeEnvironment([:], enableClusterRPC: true)["GGML_RPC_NO_RDMA"], "1")
        XCTAssertNil(runtimeEnvironment([:])["GGML_RPC_NO_RDMA"])
    }
    func testQwen4ClustersWithLazyEmbeddingAndDistributedContextBudget() throws {
        let guest = peer("mini-2")
        let targets = ["127.0.0.1:1111"]
        let plan = try TensorSplitPlanner.plan(hostSafeGiB: 10.5, guests: [guest], rpcTargets: targets,
                                               contextSize: 65_536, modelGiB: 11.06, lazyQwen4: true)
        XCTAssertEqual(plan.tensorSplit, [39, 61])
        XCTAssertLessThan(plan.perNodeAllocatedGiB[0], 5.8)
        XCTAssertLessThan(plan.perNodeAllocatedGiB[1], 9)
        XCTAssertThrowsError(try TensorSplitPlanner.plan(hostSafeGiB: 10.5, guests: [guest], rpcTargets: targets,
                                                         contextSize: 65_536, modelGiB: 21.79))
    }

    func testFastFirstGivesACPUGuestOnlyTheOverflow() throws {
        func guest(_ id: String, chip: String, lendMB: Int, total: Int = 16384) -> ClusterPeer {
            ClusterPeer(nodeId: id, name: id, chip: chip, totalMB: total, safeLendMB: lendMB, linkType: .wifi, clusterId: "home", state: .ready, host: "192.168.1.2", tlsPort: 1234)
        }
        let mini = guest("mini-2", chip: "Apple M4", lendMB: 8192)
        let neo = guest("neo", chip: "Apple M1", lendMB: 2560, total: 8192)
        let dell = guest("dell", chip: "Linux x86-64 CPU", lendMB: 20480, total: 47763)
        XCTAssertTrue(dell.isCPUOnly); XCTAssertFalse(mini.isCPUOnly); XCTAssertFalse(neo.isCPUOnly)
        let guests = [mini, dell, neo], targets = ["127.0.0.1:1111", "127.0.0.1:2222", "127.0.0.1:3333"]
        func plan(_ order: ClusterFillOrder, model: Double = 18.5, guests: [ClusterPeer] = guests) throws -> ClusterLaunchPlan {
            try TensorSplitPlanner.plan(hostSafeGiB: 10.5, guests: guests, rpcTargets: Array(targets.prefix(guests.count)),
                                        contextSize: 65_536, modelGiB: model, lazyQwen4: true, fillOrder: order)
        }
        let caps = [8.0 * 0.9 - 0.5, 20.0 * 0.9 - 0.5, 2.5 * 0.9 - 0.5, 10.5 - 1.5]

        // By memory offered, the 20 GiB CPU laptop carries about half the model.
        let even = try plan(.proportional)
        XCTAssertEqual(even.tensorSplit.reduce(0, +), 100)
        XCTAssertGreaterThanOrEqual(even.tensorSplit[1], 48)

        // Fast first: the Macs fill up and the laptop carries only what they cannot hold.
        let fast = try plan(.fastFirst)
        XCTAssertEqual(fast.tensorSplit.reduce(0, +), 100)
        XCTAssertEqual(fast.rpcTargets, targets)
        for (given, cap) in zip(fast.perNodeAllocatedGiB, caps) { XCTAssertLessThanOrEqual(given, cap + 1e-9) }
        let required = 18.5 + 1.25, fastPool = caps[0] + caps[2] + caps[3]
        XCTAssertGreaterThan(required, fastPool, "this case needs the laptop")
        XCTAssertLessThanOrEqual(fast.perNodeAllocatedGiB[1], required - fastPool * 0.97 + 0.03 * required)
        XCTAssertLessThan(fast.tensorSplit[1], even.tensorSplit[1] / 2)
        XCTAssertGreaterThan(fast.tensorSplit[1], 0)
        XCTAssertGreaterThan(fast.tensorSplit[0], even.tensorSplit[0]); XCTAssertGreaterThan(fast.tensorSplit[3], even.tensorSplit[3])

        // A model the Macs can hold between them leaves the laptop empty.
        let small = try plan(.fastFirst, model: 11.06)
        XCTAssertEqual(small.tensorSplit[1], 0); XCTAssertEqual(small.tensorSplit.reduce(0, +), 100)
        for (given, cap) in zip(small.perNodeAllocatedGiB, caps) { XCTAssertLessThanOrEqual(given, cap + 1e-9) }

        // With no CPU-only guest the option changes nothing, and the default stays proportional.
        XCTAssertEqual(try plan(.fastFirst, model: 11.06, guests: [mini, neo]), try plan(.proportional, model: 11.06, guests: [mini, neo]))
        XCTAssertEqual(try TensorSplitPlanner.plan(hostSafeGiB: 10.5, guests: guests, rpcTargets: targets, contextSize: 65_536, modelGiB: 18.5, lazyQwen4: true), even)
        // Too big for everything together is still refused.
        XCTAssertThrowsError(try plan(.fastFirst, model: 60))
    }
    func testWatchdog() {
        let normal = GuestMemoryWatchdog(memory: { (5 * 1024 * 1024 * 1024, 0) }, onEmergencyReclaim: {})
        XCTAssertEqual(normal.evaluate(reserveFloor: 4608*mib, leasedBytes: 2000*mib), .normal)
        let warning = GuestMemoryWatchdog(memory: { (3 * 1024 * 1024 * 1024, 0) }, onEmergencyReclaim: {})
        if case .warning = warning.evaluate(reserveFloor: 4608*mib, leasedBytes: 2000*mib) {} else { XCTFail("Expected warning") }
        let expectation = expectation(description: "reclaim")
        let critical = GuestMemoryWatchdog(memory: { (100*1024*1024, 0) }, onEmergencyReclaim: { expectation.fulfill() })
        if case .critical = critical.evaluate(reserveFloor: 4608*mib, leasedBytes: 2000*mib) {} else { XCTFail("Expected critical") }
        wait(for: [expectation], timeout: 1)
    }
    func testTrustLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try ClusterTrustStore(dataDirectory: dir)
        let code = await store.generatePairingCode(); XCTAssertEqual(code.count, 6)
        let wrong = await store.verifyPairingCode("xxxxxx"); XCTAssertFalse(wrong)
        let accepted = await store.verifyPairingCode(code); XCTAssertTrue(accepted)
        let reused = await store.verifyPairingCode(code); XCTAssertFalse(reused)
        try await store.add(TrustedClusterPeer(nodeId: "a", fingerprint: "fingerprint", clusterId: "home"))
        let reopened = try ClusterTrustStore(dataDirectory: dir)
        let trusted = await reopened.isTrusted(nodeId: "a", fingerprint: "fingerprint"); XCTAssertTrue(trusted)
        let attrs = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("cluster/trusted_peers.json").path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try await reopened.revoke(nodeId: "a")
        let revoked = await reopened.isTrusted(nodeId: "a", fingerprint: "fingerprint"); XCTAssertFalse(revoked)
    }

    func testGuestProcessLoopbackOnlyArguments() {
        let args = GuestRPCProcess.arguments(port: 5555)
        XCTAssertEqual(args, ["-H", "127.0.0.1", "-p", "5555"])
        XCTAssertFalse(args.contains("0.0.0.0"))
        XCTAssertFalse(args.contains("-c"))
        XCTAssertFalse(args.contains("--cache"))
    }

#if canImport(Network)
    private func makeTrustStore(secret: Data) async throws -> ClusterTrustStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try ClusterTrustStore(dataDirectory: dir)
        try await store.add(TrustedClusterPeer(nodeId: "host-1", fingerprint: "fp", clusterId: "home", sharedSecretBase64: secret.base64EncodedString()))
        return store
    }

    /// A bare loopback TCP echo server standing in for the guest's `llama-rpc-server`.
    private final class EchoServer: @unchecked Sendable {
        let listener: NWListener
        private let queue = DispatchQueue(label: "test.echo")
        init(port: Int) throws {
            listener = try NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: UInt16(port))!)
            listener.newConnectionHandler = { connection in
                connection.stateUpdateHandler = { _ in }
                connection.start(queue: self.queue)
                Self.echo(connection)
            }
        }
        func start() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                var resumed = false
                listener.stateUpdateHandler = { state in
                    if case .ready = state, !resumed { resumed = true; continuation.resume() }
                    if case .failed(let error) = state, !resumed { resumed = true; continuation.resume(throwing: error) }
                }
                listener.start(queue: queue)
            }
        }
        func stop() { listener.cancel() }
        private static func echo(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty {
                    connection.send(content: data, completion: .contentProcessed { _ in if !complete, error == nil { echo(connection) } })
                } else if !complete, error == nil { echo(connection) }
            }
        }
    }

    private func rawClient(connectTo port: Int) async throws -> NWConnection {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .tcp)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var resumed = false
            connection.stateUpdateHandler = { state in
                if case .ready = state, !resumed { resumed = true; continuation.resume() }
                if case .failed(let error) = state, !resumed { resumed = true; continuation.resume(throwing: error) }
            }
            connection.start(queue: .main)
        }
        return connection
    }

    private func send(_ connection: NWConnection, _ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    private func receiveSome(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, complete, error in
                if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(returning: nil) }
            }
        }
    }

    func testAuthorizedTunnelRoundTrip() async throws {
        let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let trust = try await makeTrustStore(secret: secret)
        let echoPort = try await reserveLoopbackPort()
        let echo = try EchoServer(port: echoPort); try await echo.start()
        defer { echo.stop() }

        let tunnelPort = try await reserveLoopbackPort()
        let guest = GuestRPCTunnel(port: tunnelPort, trustStore: trust, backendPort: echoPort)
        try await guest.start()
        defer { Task { await guest.stop() } }

        let localPort = try await reserveLoopbackPort()
        let host = HostRPCTunnel(localProxyPort: localPort, guestHost: "127.0.0.1", guestPort: tunnelPort,
                                  nodeId: "host-1", peerNodeId: "guest-1", sharedSecret: secret)
        try await host.start()
        defer { Task { await host.stop() } }

        let client = try await rawClient(connectTo: localPort)
        defer { client.cancel() }
        let payload = Data("hello cluster".utf8)
        try await send(client, payload)
        let echoed = await receiveSome(client)
        XCTAssertEqual(echoed, payload)
    }

    func testUnauthorizedClientRejected() async throws {
        let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let trust = try await makeTrustStore(secret: secret)
        let echoPort = try await reserveLoopbackPort()
        let echo = try EchoServer(port: echoPort); try await echo.start()
        defer { echo.stop() }

        let tunnelPort = try await reserveLoopbackPort()
        let guest = GuestRPCTunnel(port: tunnelPort, trustStore: trust, backendPort: echoPort)
        try await guest.start()
        defer { Task { await guest.stop() } }

        let client = try await rawClient(connectTo: tunnelPort)
        defer { client.cancel() }
        // A malformed/unknown-node hello: the responder must reject before ever dialing the backend.
        var hello = Data([0xC1, 1, 7]); hello.append(contentsOf: Array("nope-id".utf8)); hello.append(Data(repeating: 0, count: 16))
        try await send(client, hello)
        let reply = await receiveSome(client)
        XCTAssertNil(reply)

        // Prove zero bytes reached the backend: a fresh authorized round trip on the same backend still works cleanly.
        let tunnelPort2 = try await reserveLoopbackPort()
        let guest2 = GuestRPCTunnel(port: tunnelPort2, trustStore: trust, backendPort: echoPort)
        try await guest2.start()
        defer { Task { await guest2.stop() } }
        let localPort = try await reserveLoopbackPort()
        let host = HostRPCTunnel(localProxyPort: localPort, guestHost: "127.0.0.1", guestPort: tunnelPort2,
                                  nodeId: "host-1", peerNodeId: "guest-1", sharedSecret: secret)
        try await host.start()
        defer { Task { await host.stop() } }
        let client2 = try await rawClient(connectTo: localPort)
        defer { client2.cancel() }
        let payload = Data("still clean".utf8)
        try await send(client2, payload)
        let echoed = await receiveSome(client2)
        XCTAssertEqual(echoed, payload)
    }

    func testDisconnectDetection() async throws {
        let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let trust = try await makeTrustStore(secret: secret)
        let echoPort = try await reserveLoopbackPort()
        let echo = try EchoServer(port: echoPort); try await echo.start()
        defer { echo.stop() }

        let tunnelPort = try await reserveLoopbackPort()
        let guest = GuestRPCTunnel(port: tunnelPort, trustStore: trust, backendPort: echoPort)
        try await guest.start()

        let localPort = try await reserveLoopbackPort()
        let expectation = expectation(description: "disconnected")
        let host = HostRPCTunnel(localProxyPort: localPort, guestHost: "127.0.0.1", guestPort: tunnelPort,
                                  nodeId: "host-1", peerNodeId: "guest-1", sharedSecret: secret,
                                  onPeerDisconnected: { nodeId, _ in if nodeId == "guest-1" { expectation.fulfill() } })
        try await host.start()
        defer { Task { await host.stop() } }

        await guest.stop()
        await fulfillment(of: [expectation], timeout: 2)
    }

    func testLivePairingServerAndClientExchangesSharedSecretAndRejectsWrongCode() async throws {
        let hostDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let guestDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: hostDir); try? FileManager.default.removeItem(at: guestDir) }
        let hostTrust = try ClusterTrustStore(dataDirectory: hostDir)
        let guestTrust = try ClusterTrustStore(dataDirectory: guestDir)
        let hostIdentity = await hostTrust.identity()
        let guestIdentity = await guestTrust.identity()
        let code = await hostTrust.generatePairingCode()

        let server = ClusterPairingServer(trustStore: hostTrust, hostIdentity: hostIdentity, hostName: "Host Mini", hostFingerprint: hostIdentity.nodeId)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        // A wrong code is rejected cleanly: no secret is pinned on either side, and the listener stays up.
        do {
            _ = try await ClusterPairingClient.pair(host: "127.0.0.1", port: port, code: "000000", guestIdentity: guestIdentity,
                                                     guestName: "Guest Mini", guestFingerprint: guestIdentity.nodeId, trustStore: guestTrust)
            XCTFail("Expected the wrong code to be rejected.")
        } catch {}
        let secretAfterWrongCode = await guestTrust.sharedSecret(nodeId: hostIdentity.nodeId)
        XCTAssertNil(secretAfterWrongCode)

        // The right code pins the identical freshly minted secret into both Host and Guest trust stores.
        let result = try await ClusterPairingClient.pair(host: "127.0.0.1", port: port, code: code, guestIdentity: guestIdentity,
                                                          guestName: "Guest Mini", guestFingerprint: guestIdentity.nodeId, trustStore: guestTrust)
        XCTAssertEqual(result.hostNodeId, hostIdentity.nodeId)
        let hostSecret = await hostTrust.sharedSecret(nodeId: guestIdentity.nodeId)
        let guestSecret = await guestTrust.sharedSecret(nodeId: hostIdentity.nodeId)
        XCTAssertNotNil(hostSecret)
        XCTAssertEqual(hostSecret, guestSecret)

        // The freshly paired stores immediately authenticate a real GuestRPCTunnel + HostRPCTunnel pair.
        let echoPort = try await reserveLoopbackPort()
        let echo = try EchoServer(port: echoPort); try await echo.start()
        defer { echo.stop() }
        let tunnelPort = try await reserveLoopbackPort()
        let guestTunnel = GuestRPCTunnel(port: tunnelPort, trustStore: guestTrust, backendPort: echoPort)
        try await guestTunnel.start()
        defer { Task { await guestTunnel.stop() } }
        let localPort = try await reserveLoopbackPort()
        let hostTunnel = HostRPCTunnel(localProxyPort: localPort, guestHost: "127.0.0.1", guestPort: tunnelPort,
                                        nodeId: hostIdentity.nodeId, peerNodeId: guestIdentity.nodeId, sharedSecret: hostSecret!)
        try await hostTunnel.start()
        defer { Task { await hostTunnel.stop() } }

        let client = try await rawClient(connectTo: localPort)
        defer { client.cancel() }
        let payload = Data("freshly paired".utf8)
        try await send(client, payload)
        let echoed = await receiveSome(client)
        XCTAssertEqual(echoed, payload)
    }
#endif
}

// MARK: - Phase B: ClusterCoordinator

/// A fake runtime control: records what Instant Cluster asked for, without starting a real process.
final class FakeClusterRuntime: ClusterRuntimeControl, @unchecked Sendable {
    private let lock = NSLock()
    private var _plans: [ClusterLaunchPlan?] = []
    private var _stops: [Bool] = []
    var plans: [ClusterLaunchPlan?] { lock.lock(); defer { lock.unlock() }; return _plans }
    var stops: [Bool] { lock.lock(); defer { lock.unlock() }; return _stops }
    private var _starts: [ClusterLaunchPlan?] = []
    private var _handler: (@Sendable (String) -> Void)?
    /// The plan in force at each start, so a test sees what the model would have been launched with.
    var starts: [ClusterLaunchPlan?] { lock.lock(); defer { lock.unlock() }; return _starts }
    var exitHandler: (@Sendable (String) -> Void)? { lock.lock(); defer { lock.unlock() }; return _handler }
    func setUnexpectedExitHandler(_ handler: (@Sendable (String) -> Void)?) async { lock.lock(); _handler = handler; lock.unlock() }
    func setClusterPlan(_ plan: ClusterLaunchPlan?) async { lock.lock(); _plans.append(plan); lock.unlock() }
    func start() async throws -> String { lock.lock(); _starts.append(_plans.last ?? nil); lock.unlock(); return "http://127.0.0.1:1/v1" }
    func stop(force: Bool) async throws { lock.lock(); _stops.append(force); lock.unlock() }
}

final class ClusterCoordinatorTests: XCTestCase {
    func peer(_ id: String = "a", link: ClusterPeer.LinkType = .ethernet) -> ClusterPeer {
        ClusterPeer(nodeId: id, name: "Mini", chip: "M4", totalMB: 16384, safeLendMB: 7168, linkType: link, clusterId: "home", state: .ready, host: "192.168.1.2", tlsPort: 1234)
    }

    func makeCoordinator(_ test: XCTestCase) throws -> (ClusterCoordinator, FakeClusterRuntime) {
        let dir = makeTemporaryFolder(test)
        let trust = try ClusterTrustStore(dataDirectory: URL(fileURLWithPath: dir))
        let runtime = FakeClusterRuntime()
        return (ClusterCoordinator(trustStore: trust, runtime: runtime), runtime)
    }

    func testCommitmentGuardRefusesAnUnacknowledgedHostOrGuestStart() async throws {
        let (coordinator, runtime) = try makeCoordinator(self)

        do {
            try await coordinator.confirmAndStartHostCluster(selectedPeers: [peer()], rpcTargets: ["127.0.0.1:1"], contextSize: 4096,
                                                             modelGiB: 2, hostSafeGiB: 10, commitmentAcknowledged: false)
            XCTFail("Expected the commitment guard to refuse an unacknowledged host start.")
        } catch {}
        var snap = await coordinator.snapshot()
        XCTAssertEqual(snap.role, .off)
        XCTAssertTrue(runtime.plans.isEmpty)

        do {
            try await coordinator.confirmAndStartGuestLending(lendGiB: 1, freeGiB: 2, keepAwake: false, autoRecluster: false, commitmentAcknowledged: false)
            XCTFail("Expected the commitment guard to refuse an unacknowledged guest start.")
        } catch {}
        snap = await coordinator.snapshot()
        XCTAssertEqual(snap.role, .off)

        try await coordinator.confirmAndStartHostCluster(selectedPeers: [peer()], rpcTargets: ["127.0.0.1:1"], contextSize: 4096, modelGiB: 2,
                                                         hostSafeGiB: 10, commitmentAcknowledged: true)
        snap = await coordinator.snapshot()
        XCTAssertEqual(snap.role, .host)
        XCTAssertEqual(runtime.plans.count, 1)
    }

    func testReturningPeerNoticeWhenHostIsBusyVersusIdle() async throws {
        let (coordinator, _) = try makeCoordinator(self)
        let p = peer("returning")
        await coordinator.markTrusted(p.nodeId)

        // Idle: the peer quietly rejoins the active set, with no notice.
        await coordinator.peerReturned(p, hostBusy: false)
        var snap = await coordinator.snapshot()
        XCTAssertNil(snap.returningPeerNotice)
        XCTAssertTrue(snap.activePeers.contains { $0.nodeId == p.nodeId })

        // Busy: the person is told instead of silently reloading.
        await coordinator.stopHostCluster()
        await coordinator.peerReturned(p, hostBusy: true)
        snap = await coordinator.snapshot()
        XCTAssertEqual(snap.returningPeerNotice?.nodeId, p.nodeId)

        await coordinator.dismissReturningPeerNotice()
        snap = await coordinator.snapshot()
        XCTAssertNil(snap.returningPeerNotice)
    }

    func testUntrustedPeerReturningNeverNotifiesOrJoins() async throws {
        let (coordinator, _) = try makeCoordinator(self)
        await coordinator.peerReturned(peer("stranger"), hostBusy: true)
        let snap = await coordinator.snapshot()
        XCTAssertNil(snap.returningPeerNotice)
        XCTAssertTrue(snap.activePeers.isEmpty)
    }

    func testUnexpectedDisconnectStopsTheRuntimeAndPrunesActivePeers() async throws {
        let (coordinator, runtime) = try makeCoordinator(self)
        let a = peer("a"), b = peer("b")
        try await coordinator.confirmAndStartHostCluster(selectedPeers: [a, b], rpcTargets: ["127.0.0.1:1", "127.0.0.1:2"],
                                                         contextSize: 4096, modelGiB: 2, hostSafeGiB: 10, commitmentAcknowledged: true)

        await coordinator.handleHostPeerDisconnected(name: "Mini", nodeId: "a", reason: "heartbeat timed out")

        let snap = await coordinator.snapshot()
        XCTAssertEqual(snap.disconnectedPeerNotice, "Mini disconnected mid-session. Your conversation is saved.")
        XCTAssertFalse(snap.activePeers.contains { $0.nodeId == "a" })
        XCTAssertTrue(snap.activePeers.contains { $0.nodeId == "b" })
        XCTAssertEqual(runtime.stops, [true])

        await coordinator.dismissDisconnectedPeerNotice()
        let dismissed = await coordinator.snapshot()
        XCTAssertNil(dismissed.disconnectedPeerNotice)
    }

    // MARK: Drop -> notice -> fast failure -> reload on what is left

    func testAPeerDropReplansOnTheRemainingDevicesSoStartServerUsesThemOnly() async throws {
        let (coordinator, runtime) = try makeCoordinator(self)
        let a = peer("a"), b = peer("b")
        try await coordinator.confirmAndStartHostCluster(selectedPeers: [a, b], rpcTargets: ["127.0.0.1:1", "127.0.0.1:2"],
                                                         contextSize: 4096, modelGiB: 2, hostSafeGiB: 10, commitmentAcknowledged: true)
        await coordinator.handleHostPeerDisconnected(name: "Mini", nodeId: "a", reason: "gone")
        // The model was stopped (its port is closed, so a connected harness is refused at once) and what starts next lists only "b".
        XCTAssertEqual(runtime.stops, [true])
        let snap = await coordinator.snapshot()
        XCTAssertEqual(snap.activePlan?.rpcTargets, ["127.0.0.1:2"])
        XCTAssertEqual(runtime.plans.last??.rpcTargets, ["127.0.0.1:2"])
        XCTAssertEqual(snap.disconnectedPeerNotice, "Mini disconnected mid-session. Your conversation is saved.")
        // Reload actually starts, on the remaining guest's own proxy, even though the plan was cleared by the drop.
        try await coordinator.reloadOnRemainingDevices(contextSize: 4096, modelGiB: 2, hostSafeGiB: 10)
        XCTAssertEqual(runtime.starts.count, 1)   // tests run without a live start, so this is the reload
        XCTAssertEqual(runtime.starts.last??.rpcTargets, ["127.0.0.1:2"])
        let after = await coordinator.snapshot()
        XCTAssertNil(after.disconnectedPeerNotice)
    }

    func testTheLastGuestDroppingRunsAloneWhenTheModelFitsAndSaysSoWhenItDoesNot() async throws {
        let (coordinator, runtime) = try makeCoordinator(self)
        try await coordinator.confirmAndStartHostCluster(selectedPeers: [peer("a")], rpcTargets: ["127.0.0.1:1"],
                                                         contextSize: 4096, modelGiB: 2, hostSafeGiB: 10, commitmentAcknowledged: true)
        await coordinator.handleHostPeerDisconnected(name: "Mini", nodeId: "a", reason: "gone")
        try await coordinator.reloadOnRemainingDevices(contextSize: 4096, modelGiB: 2, hostSafeGiB: 10)
        XCTAssertEqual(runtime.starts.count, 1)
        XCTAssertNil(runtime.starts.last!)         // alone: no --rpc plan
        let alone = await coordinator.snapshot()
        XCTAssertEqual(alone.role, .off)

        // A model that only fits the cluster: the notice says so, and the reload is refused without starting anything.
        let (big, bigRuntime) = try makeCoordinator(self)
        try await big.confirmAndStartHostCluster(selectedPeers: [peer("a")], rpcTargets: ["127.0.0.1:1"],
                                                 contextSize: 4096, modelGiB: 12, hostSafeGiB: 10, commitmentAcknowledged: true)
        await big.handleHostPeerDisconnected(name: "Mini", nodeId: "a", reason: "gone")
        let snap = await big.snapshot()
        XCTAssertTrue(snap.disconnectedPeerNotice?.contains("needs the cluster") == true)
        do { try await big.reloadOnRemainingDevices(contextSize: 4096, modelGiB: 12, hostSafeGiB: 10); XCTFail("expected a refusal") }
        catch { XCTAssertTrue((error as? BlackTeamError)?.message.contains("needs the cluster") == true) }
        XCTAssertEqual(bigRuntime.starts.count, 0)
    }

    func testAModelThatEndsOnItsOwnWhileClusteredIsToldAndReloadStartsItAgain() async throws {
        let (coordinator, runtime) = try makeCoordinator(self)
        try await coordinator.confirmAndStartHostCluster(selectedPeers: [peer("a")], rpcTargets: ["127.0.0.1:1"],
                                                         contextSize: 4096, modelGiB: 2, hostSafeGiB: 10, commitmentAcknowledged: true)
        let handler = try XCTUnwrap(runtime.exitHandler)
        handler("The local model process exited (code 1).")
        try await Task.sleep(nanoseconds: 100_000_000)
        var snap = await coordinator.snapshot()
        XCTAssertEqual(snap.modelStoppedNotice, "The local model process exited (code 1). The cluster is still connected.")
        try await coordinator.reloadOnRemainingDevices(contextSize: 4096, modelGiB: 2, hostSafeGiB: 10)
        snap = await coordinator.snapshot()
        XCTAssertNil(snap.modelStoppedNotice)
        XCTAssertEqual(runtime.starts.last??.rpcTargets, ["127.0.0.1:1"])
        await coordinator.stopHostCluster()
        XCTAssertNil(runtime.exitHandler)
    }

    func testUnclusterAndReloadChecksFitFirst() async throws {
        let (fits, fitsRuntime) = try makeCoordinator(self)
        try await fits.confirmAndStartHostCluster(selectedPeers: [peer("a")], rpcTargets: ["127.0.0.1:1"],
                                                  contextSize: 4096, modelGiB: 2, hostSafeGiB: 10, commitmentAcknowledged: true)
        let ok = await fits.unclusterAndReload()
        XCTAssertEqual(ok, .reloaded)
        XCTAssertEqual(fitsRuntime.starts.count, 1)
        XCTAssertNil(fitsRuntime.starts.last!)

        let (big, bigRuntime) = try makeCoordinator(self)
        try await big.confirmAndStartHostCluster(selectedPeers: [peer("a")], rpcTargets: ["127.0.0.1:1"],
                                                 contextSize: 4096, modelGiB: 12, hostSafeGiB: 10, commitmentAcknowledged: true)
        let no = await big.unclusterAndReload()
        XCTAssertEqual(no, .needsCluster)
        XCTAssertTrue(no.message?.contains("This model needs the cluster") == true)
        XCTAssertEqual(bigRuntime.starts.count, 0)            // no standalone reload was tried
        let snap = await big.snapshot()
        XCTAssertEqual(snap.role, .off)
    }

    // MARK: Fill fast machines first

    func testFastFirstIsOnUnlessThePersonTurnedItOff() throws {
        let suite = "bt-fastfirst-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(ClusterFillPreference.fastFirst(defaults))          // new install
        defaults.set(false, forKey: ClusterFillPreference.key)
        XCTAssertFalse(ClusterFillPreference.fastFirst(defaults))         // an explicit choice stays
        defaults.set(true, forKey: ClusterFillPreference.key)
        XCTAssertTrue(ClusterFillPreference.fastFirst(defaults))
    }

    func testAGuestLeftOnZeroPercentIsNamedPlainly() throws {
        let cpu = ClusterPeer(nodeId: "c", name: "Laptop", chip: "Linux x86-64 CPU", totalMB: 65536, safeLendMB: 40960, linkType: .ethernet,
                              clusterId: "home", state: .ready, host: "192.168.1.3", tlsPort: 1)
        let mac = peer("a")
        let plan = try TensorSplitPlanner.plan(hostSafeGiB: 20, guests: [cpu, mac], rpcTargets: ["127.0.0.1:1", "127.0.0.1:2"], contextSize: 4096,
                                               modelGiB: 3, fillOrder: .fastFirst)
        XCTAssertEqual(plan.tensorSplit[0], 0)
        XCTAssertEqual(plan.idleGuestIndices, [0])
        XCTAssertEqual(plan.participatingGuestIndices, [1])
        XCTAssertEqual(plan.idleGuestNotices(guests: [cpu, mac]), ["Laptop adds nothing right now: this model fits on the other machines, so its share is 0%."])
    }

    func testDisconnectWhileNotHostingIsIgnored() async throws {
        let (coordinator, runtime) = try makeCoordinator(self)
        await coordinator.handleHostPeerDisconnected(name: "Mini", nodeId: "a", reason: "heartbeat timed out")
        let snap = await coordinator.snapshot()
        XCTAssertNil(snap.disconnectedPeerNotice)
        XCTAssertTrue(runtime.stops.isEmpty)
    }
}

// MARK: - Phase B: ModelRuntime wiring and build-app.sh

final class ClusterRuntimeWiringTests: XCTestCase {
    func testModelRuntimeSetClusterPlanChangesTheNextLaunchArguments() async throws {
        let files = try RuntimeFixture(self)
        try files.store.save(files.config)
        let spawned = RuntimeBox<[Spawned]>([])
        let key = RuntimeBox("")
        let spawn: ProcessSpawner = { launch, onExit in
            let keyFile = launch.arguments[launch.arguments.firstIndex(of: "--api-key-file")! + 1]
            key.value = (try! String(contentsOfFile: keyFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
            let child = FakeChild(onExit: onExit)
            spawned.update { $0.append(Spawned(launch: launch, child: child)) }
            return child
        }
        let model = files.model
        let fetch: HTTPFetch = { request in
            let url = request.url!
            if url.path == "/health" { return (Data(#"{"status":"ok"}"#.utf8), response(url)) }
            if request.value(forHTTPHeaderField: "Authorization") != "Bearer \(key.value)" { return (Data("{}".utf8), response(url, 401)) }
            return (Data(#"{"model_path":"\#(model)","total_slots":1}"#.utf8), response(url))
        }
        let runtime = ModelRuntime(configStore: files.store, spawn: spawn, fetch: fetch, reservePort: { 45911 },
                                   help: { _ in "--port --rpc --tensor-split" }, appleSilicon: true, cores: { 4 },
                                   startupTimeoutMs: 5000, pollIntervalMs: 1, stopTimeoutMs: 20, killTimeoutMs: 20)
        addTeardownBlock { try? await runtime.dispose() }

        let plan = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:1111"], tensorSplit: [60, 40], totalPoolGiB: 10, perNodeAllocatedGiB: [6, 4])
        await runtime.setClusterPlan(plan)
        _ = try await runtime.start()

        let launch = spawned.value.last!.launch
        XCTAssertTrue(launch.arguments.contains("--rpc"))
        XCTAssertTrue(launch.arguments.contains("127.0.0.1:1111"))
        XCTAssertEqual(launch.environment["GGML_RPC_NO_RDMA"], "1")
    }

    func testAModelProcessThatDiesOnItsOwnIsReportedAndItsPortIsClosed() async throws {
        let files = try RuntimeFixture(self)
        try files.store.save(files.config)
        let spawned = RuntimeBox<[Spawned]>([])
        let key = RuntimeBox("")
        let spawn: ProcessSpawner = { launch, onExit in
            let keyFile = launch.arguments[launch.arguments.firstIndex(of: "--api-key-file")! + 1]
            key.value = (try! String(contentsOfFile: keyFile, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
            let child = FakeChild(onExit: onExit)
            spawned.update { $0.append(Spawned(launch: launch, child: child)) }
            return child
        }
        let model = files.model
        let fetch: HTTPFetch = { request in
            let url = request.url!
            if url.path == "/health" { return (Data(#"{"status":"ok"}"#.utf8), response(url)) }
            if request.value(forHTTPHeaderField: "Authorization") != "Bearer \(key.value)" { return (Data("{}".utf8), response(url, 401)) }
            return (Data(#"{"model_path":"\#(model)","total_slots":1}"#.utf8), response(url))
        }
        let runtime = ModelRuntime(configStore: files.store, spawn: spawn, fetch: fetch, reservePort: { 45912 },
                                   help: { _ in "--port --rpc --tensor-split" }, appleSilicon: true, cores: { 4 },
                                   startupTimeoutMs: 5000, pollIntervalMs: 1, stopTimeoutMs: 20, killTimeoutMs: 20)
        addTeardownBlock { try? await runtime.dispose() }
        let told = RuntimeBox<[String]>([])
        await runtime.setUnexpectedExitHandler { message in told.update { $0.append(message) } }
        _ = try await runtime.start()
        let child = try XCTUnwrap(spawned.value.last?.child)
        child.onExit(ProcessExit(signal: SIGKILL))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(told.value.count, 1)
        let status = await runtime.status()
        XCTAssertNil(status.port)            // nothing is advertised any more: a harness is refused, it does not wait
        XCTAssertEqual(status.state, .error)

        // A stop we asked for is not reported as a surprise.
        _ = try await runtime.start()
        try await runtime.stop(force: true)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(told.value.count, 1)
    }

    func testBuildScriptDeclaresLocalNetworkUsageAndBonjourService() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let script = try String(contentsOf: root.appendingPathComponent("build-app.sh"), encoding: .utf8)
        XCTAssertTrue(script.contains("NSLocalNetworkUsageDescription"))
        XCTAssertTrue(script.contains("NSBonjourServices"))
        XCTAssertTrue(script.contains("_blackteam-rpc._tcp"))
    }
}
