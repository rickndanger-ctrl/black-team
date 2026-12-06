import XCTest
@testable import BlackTeamKit

/// A host asks a lending guest for its memory over the paired, authenticated channel (macOS: Network.framework).
final class GuestMemoryWireTests: XCTestCase {
    private let report = GuestMemoryReport(totalBytes: 16 << 30, availableBytes: 9 << 30, rpcServerRSS: 3 << 30, leasedBytes: 6 << 30)

    func testRequestAndAnswerRoundTrip() {
        XCTAssertEqual(ClusterControlMessage.parse(ClusterControlMessage.memoryRequest(id: 7).encoded()), .memoryRequest(id: 7))
        XCTAssertEqual(ClusterControlMessage.parse(ClusterControlMessage.memoryReport(id: 9, report).encoded()), .memoryReport(id: 9, report))
    }

    func testAnythingElseIsNotAMessage() {
        XCTAssertNil(ClusterControlMessage.parse(Data()))                                   // a heartbeat
        XCTAssertNil(ClusterControlMessage.parse(Data("not json".utf8)))
        XCTAssertNil(ClusterControlMessage.parse(Data(#"{"bt":"other","id":1}"#.utf8)))
        XCTAssertNil(ClusterControlMessage.parse(Data(#"{"bt":"mem","id":1,"total":0,"available":1,"rss":1,"leased":1}"#.utf8)))
        XCTAssertNil(ClusterControlMessage.parse(Data(#"{"bt":"mem","id":1,"total":5,"available":-1,"rss":1,"leased":1}"#.utf8)))
        XCTAssertNil(ClusterControlMessage.parse(Data(#"{"bt":"mem","id":1,"total":5}"#.utf8)))
        XCTAssertNil(ClusterControlMessage.parse(Data(repeating: 0x20, count: 5000)))
    }
}

#if canImport(Network)
import Network

final class GuestMemoryTunnelTests: XCTestCase {
    private let secret = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
    private let report = GuestMemoryReport(totalBytes: 16 << 30, availableBytes: 9 << 30, rpcServerRSS: 3 << 30, leasedBytes: 6 << 30)

    private func trust(secret: Data) async throws -> ClusterTrustStore {
        let store = try ClusterTrustStore(dataDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        try await store.add(TrustedClusterPeer(nodeId: "host-1", fingerprint: "fp", clusterId: "home", sharedSecretBase64: secret.base64EncodedString()))
        return store
    }

    /// A guest tunnel (answering when `memory` is given) and a host connected to it with `hostSecret`.
    private func pair(memory: (@Sendable () -> GuestMemoryReport?)?, hostSecret: Data? = nil,
                      onDisconnect: @escaping @Sendable (String, String) -> Void = { _, _ in }) async throws -> (guest: GuestRPCTunnel, host: HostRPCTunnel) {
        let backend = try await reserveLoopbackPort()
        let guest = GuestRPCTunnel(port: 0, trustStore: try await trust(secret: secret), backendPort: backend, memoryReport: memory)
        try await guest.start()
        let host = HostRPCTunnel(localProxyPort: try await reserveLoopbackPort(), guestHost: "127.0.0.1", guestPort: await guest.listeningPort,
                                 nodeId: "host-1", peerNodeId: "guest-1", sharedSecret: hostSecret ?? secret, onPeerDisconnected: onDisconnect)
        return (guest, host)
    }

    func testAPairedHostReadsTheGuestsMemory() async throws {
        let answer = report
        let (guest, host) = try await pair(memory: { answer })
        try await host.start()
        defer { Task { await host.stop(); await guest.stop() } }
        let got = try await host.requestGuestMemory()
        XCTAssertEqual(got, report)
        // Asked again, and while the control channel keeps beating.
        let again = try await host.requestGuestMemory()
        XCTAssertEqual(again, report)
    }

    func testAHostThatCannotProveThePairingSecretGetsNothing() async throws {
        let answer = report
        let wrong = Data((0..<32).map { _ in UInt8.random(in: 0...255) })
        let (guest, goodHost) = try await pair(memory: { answer })
        try await goodHost.start()                       // the control channel is only possible with the secret
        defer { Task { await goodHost.stop(); await guest.stop() } }
        let intruder = HostRPCTunnel(localProxyPort: try await reserveLoopbackPort(), guestHost: "127.0.0.1", guestPort: await guest.listeningPort,
                                     nodeId: "host-1", peerNodeId: "guest-1", sharedSecret: wrong)
        // Skip start(): only the memory request, which dials by itself, matters here. It must be refused at the handshake.
        do { _ = try await intruder.requestGuestMemory(); XCTFail("answered without the pairing secret") }
        catch { XCTAssertTrue(error is GuestMemoryReadError, "\(error)") }
    }

    func testAnUnknownNodeGetsNothing() async throws {
        let answer = report
        let (guest, _) = try await pair(memory: { answer })
        defer { Task { await guest.stop() } }
        let stranger = HostRPCTunnel(localProxyPort: try await reserveLoopbackPort(), guestHost: "127.0.0.1", guestPort: await guest.listeningPort,
                                     nodeId: "someone-else", peerNodeId: "guest-1", sharedSecret: secret)
        do { _ = try await stranger.requestGuestMemory(); XCTFail("answered an unpaired node") } catch { XCTAssertTrue(error is GuestMemoryReadError) }
    }

    func testAnOlderGuestThatDoesNotAnswerIsRefusedAndKeepsItsLink() async throws {
        let dropped = expectation(description: "the link dropped"); dropped.isInverted = true
        let (guest, host) = try await pair(memory: nil, onDisconnect: { _, _ in dropped.fulfill() })
        try await host.start()
        defer { Task { await host.stop(); await guest.stop() } }
        do { _ = try await host.requestGuestMemory(); XCTFail("an older guest answered") }
        catch { XCTAssertEqual(error as? GuestMemoryReadError, .refused) }
        await fulfillment(of: [dropped], timeout: 1)       // asking did not disturb the control lease
        // Still connected: another request reaches the same answer, not "not connected".
        do { _ = try await host.requestGuestMemory() } catch { XCTAssertEqual(error as? GuestMemoryReadError, .refused) }
    }

    func testAGuestThatIsTooSlowTimesOut() async throws {
        let answer = report
        let (guest, host) = try await pair(memory: { Thread.sleep(forTimeInterval: 1.5); return answer })
        try await host.start()
        defer { Task { await host.stop(); await guest.stop() } }
        let started = Date()
        do { _ = try await host.requestGuestMemory(timeout: 0.3); XCTFail("answered in time") }
        catch { XCTAssertEqual(error as? GuestMemoryReadError, .timedOut) }
        XCTAssertLessThan(Date().timeIntervalSince(started), 1.4)
    }

    func testAGuestThatHasLeftCannotBeRead() async throws {
        let answer = report
        let (guest, host) = try await pair(memory: { answer })
        try await host.start()
        defer { Task { await host.stop() } }
        await guest.stop()
        do { _ = try await host.requestGuestMemory(timeout: 1); XCTFail("read a guest that left") }
        catch { XCTAssertTrue(error is GuestMemoryReadError, "\(error)") }
    }

    func testAGuestThatAnswersMemoryRequestsStillHoldsTheControlChannel() async throws {
        // A host from before this existed never asks; the guest that can answer still accepts its control channel.
        let answer = report
        let (guest, host) = try await pair(memory: { answer })
        try await host.start()
        defer { Task { await host.stop(); await guest.stop() } }
        let port = await host.listeningPort
        XCTAssertGreaterThan(port, 0)
    }

    // MARK: The Linux guest (scripts/cluster-guest-transport.cjs) speaks the same thing

    /// Starts the Linux guest's transport on loopback in a Node child process, with a fixed memory answer or none, and returns its port.
    private func nodeGuest(answers: Bool) throws -> (port: Int, stop: () -> Void)? {
        guard let node = ["/opt/homebrew/bin/node", "/usr/local/bin/node", "/usr/bin/node"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/cluster-guest-transport.cjs").path
        guard FileManager.default.fileExists(atPath: scripts) else { return nil }
        let program = """
        const {createGuestTransport} = require(process.argv[1]);
        const memoryReport = process.argv[2] === 'yes' ? () => ({totalBytes: 32 * 2 ** 30, availableBytes: 20 * 2 ** 30, rpcServerRSS: 5 * 2 ** 30, leasedBytes: 12 * 2 ** 30}) : undefined;
        createGuestTransport({bindHost: '127.0.0.1', workerPort: 9, hostNodeId: 'host-1', secret: Buffer.from(process.env.SECRET, 'base64'), memoryReport})
          .then(t => { console.log(t.port); setInterval(() => {}, 1000); });
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = ["-e", program, scripts, answers ? "yes" : "no"]
        process.environment = ["SECRET": secret.base64EncodedString()]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let line = out.fileHandleForReading.availableData
        guard let port = Int(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { process.terminate(); return nil }
        return (port, { process.terminate() })
    }

    func testAMacHostReadsALinuxGuestsMemory() async throws {
        guard let guest = try nodeGuest(answers: true) else { throw XCTSkip("no Node.js runtime here") }
        defer { guest.stop() }
        let host = HostRPCTunnel(localProxyPort: try await reserveLoopbackPort(), guestHost: "127.0.0.1", guestPort: guest.port,
                                 nodeId: "host-1", peerNodeId: "linux-1", sharedSecret: secret)
        try await host.start()
        defer { Task { await host.stop() } }
        let got = try await host.requestGuestMemory(timeout: 3)
        XCTAssertEqual(got, GuestMemoryReport(totalBytes: 32 << 30, availableBytes: 20 << 30, rpcServerRSS: 5 << 30, leasedBytes: 12 << 30))
    }

    func testAnOlderLinuxGuestIsRefusedAndStaysConnected() async throws {
        guard let guest = try nodeGuest(answers: false) else { throw XCTSkip("no Node.js runtime here") }
        defer { guest.stop() }
        let dropped = expectation(description: "dropped"); dropped.isInverted = true
        let host = HostRPCTunnel(localProxyPort: try await reserveLoopbackPort(), guestHost: "127.0.0.1", guestPort: guest.port,
                                 nodeId: "host-1", peerNodeId: "linux-1", sharedSecret: secret, onPeerDisconnected: { _, _ in dropped.fulfill() })
        try await host.start()
        defer { Task { await host.stop() } }
        do { _ = try await host.requestGuestMemory(timeout: 3); XCTFail("answered") } catch { XCTAssertEqual(error as? GuestMemoryReadError, .refused) }
        await fulfillment(of: [dropped], timeout: 1)
    }

    // MARK: Through the coordinator, into the tuner's reader

    private func coordinator(peers: [ClusterPeer], tunnels: [String: HostRPCTunnel]) async throws -> ClusterCoordinator {
        let trust = try ClusterTrustStore(dataDirectory: URL(fileURLWithPath: makeTemporaryFolder(self)))
        let coordinator = ClusterCoordinator(trustStore: trust, runtime: FakeClusterRuntime())
        let plan = ClusterLaunchPlan(rpcTargets: peers.indices.map { "127.0.0.1:\(51000 + $0)" }, tensorSplit: [30] + peers.map { _ in 30 },
                                     totalPoolGiB: 40, perNodeAllocatedGiB: [8] + peers.map { _ in 8 })
        await coordinator.installHostForTesting(peers: peers, plan: plan, tunnels: tunnels)
        return coordinator
    }

    private func peer(_ id: String, _ name: String) -> ClusterPeer {
        ClusterPeer(nodeId: id, name: name, chip: "M4", totalMB: 16384, safeLendMB: 7168, linkType: .ethernet, clusterId: "home", state: .ready, host: "127.0.0.1", tlsPort: 1)
    }

    func testTheCoordinatorReadsEveryGuestInPlanOrder() async throws {
        let first = GuestMemoryReport(totalBytes: 16 << 30, availableBytes: 10 << 30, rpcServerRSS: 2 << 30, leasedBytes: 6 << 30)
        let second = GuestMemoryReport(totalBytes: 32 << 30, availableBytes: 20 << 30, rpcServerRSS: 5 << 30, leasedBytes: 12 << 30)
        let a = try await pair(memory: { first }), b = try await pair(memory: { second })
        try await a.host.start(); try await b.host.start()
        defer { Task { for t in [a.host, b.host] { await t.stop() }; for g in [a.guest, b.guest] { await g.stop() } } }
        let c = try await coordinator(peers: [peer("a", "Studio"), peer("b", "Mini")], tunnels: ["a": a.host, "b": b.host])
        let samples = try await c.readGuestMemory()
        XCTAssertEqual(samples, [TuneGuestSample(name: "Studio", totalBytes: 16 << 30, availableBytes: 10 << 30, rpcServerRSS: 2 << 30, leasedBytes: 6 << 30),
                                 TuneGuestSample(name: "Mini", totalBytes: 32 << 30, availableBytes: 20 << 30, rpcServerRSS: 5 << 30, leasedBytes: 12 << 30)])
        let reader = await c.tuneCluster()?.guests
        XCTAssertEqual(reader?.names, ["Studio", "Mini"])
        let viaTuner = try await reader?.read()
        XCTAssertEqual(viaTuner?.count, 2)
    }

    func testAGuestOnZeroPercentTakesNoPartAndIsNeverUnreadable() async throws {
        let answer = report
        let b = try await pair(memory: { answer })
        try await b.host.start()
        defer { Task { await b.host.stop(); await b.guest.stop() } }
        // "a" has no tunnel and holds 0%: it must be skipped, not counted as one that did not answer.
        let trust = try ClusterTrustStore(dataDirectory: URL(fileURLWithPath: makeTemporaryFolder(self)))
        let coordinator = ClusterCoordinator(trustStore: trust, runtime: FakeClusterRuntime())
        let plan = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:51000", "127.0.0.1:51001"], tensorSplit: [0, 40, 60], totalPoolGiB: 40, perNodeAllocatedGiB: [0, 8, 12])
        await coordinator.installHostForTesting(peers: [peer("a", "Idle"), peer("b", "Busy")], plan: plan, tunnels: ["b": b.host])
        let samples = try await coordinator.readGuestMemory()
        XCTAssertEqual(samples.map(\.name), ["Busy"])
        let tuneSource = await coordinator.tuneCluster()
        let reader = try XCTUnwrap(tuneSource?.guests)
        XCTAssertEqual(reader.names, ["Busy"])
        XCTAssertNil(tuneGuestMemoryProblem(.success(samples), names: reader.names, expected: plan.participatingGuestIndices.count))
    }

    func testEveryGuestOnZeroPercentReadsNothingAndIsNotAProblem() async throws {
        let trust = try ClusterTrustStore(dataDirectory: URL(fileURLWithPath: makeTemporaryFolder(self)))
        let coordinator = ClusterCoordinator(trustStore: trust, runtime: FakeClusterRuntime())
        let plan = ClusterLaunchPlan(rpcTargets: ["127.0.0.1:51000"], tensorSplit: [0, 100], totalPoolGiB: 40, perNodeAllocatedGiB: [0, 8])
        await coordinator.installHostForTesting(peers: [peer("a", "Idle")], plan: plan, tunnels: [:])
        let samples = try await coordinator.readGuestMemory()
        XCTAssertEqual(samples, [])
        XCTAssertEqual(plan.participatingGuestIndices.count, 0)
    }

    func testOneGuestThatDoesNotAnswerLeavesTheClusterUnreadableByName() async throws {
        let ok = report
        let a = try await pair(memory: { ok }), old = try await pair(memory: nil)
        try await a.host.start(); try await old.host.start()
        defer { Task { for t in [a.host, old.host] { await t.stop() }; for g in [a.guest, old.guest] { await g.stop() } } }
        let c = try await coordinator(peers: [peer("a", "Studio"), peer("b", "Old Mini")], tunnels: ["a": a.host, "b": old.host])
        do { _ = try await c.readGuestMemory(); XCTFail("read a guest that does not answer") }
        catch let error as TuneGuestUnreadable {
            XCTAssertEqual(error.guest, "Old Mini")
            XCTAssertEqual(error.reason, "it does not report its memory (an older version)")
            XCTAssertEqual(tuneGuestMemoryProblem(.failure(error), names: ["Studio", "Old Mini"], expected: 2),
                           "Guest memory could not be read on Old Mini (it does not report its memory (an older version)); only the default 128/64 was tried.")
        }
    }

    func testAGuestLeavingMidTuneBecomesUnreadable() async throws {
        let ok = report
        let a = try await pair(memory: { ok })
        try await a.host.start()
        defer { Task { await a.host.stop() } }
        let c = try await coordinator(peers: [peer("a", "Studio")], tunnels: ["a": a.host])
        let before = try await c.readGuestMemory()
        XCTAssertEqual(before.count, 1)
        await a.guest.stop()
        do { _ = try await c.readGuestMemory(timeout: 1); XCTFail("read a guest that left") }
        catch let error as TuneGuestUnreadable { XCTAssertEqual(error.guest, "Studio") }
    }

    func testNoTunnelOrNoClusterIsUnreadable() async throws {
        let c = try await coordinator(peers: [peer("a", "Studio")], tunnels: [:])
        do { _ = try await c.readGuestMemory(); XCTFail() } catch let error as TuneGuestUnreadable { XCTAssertEqual(error.reason, "it is not connected") }
        let idle = ClusterCoordinator(trustStore: try ClusterTrustStore(dataDirectory: URL(fileURLWithPath: makeTemporaryFolder(self))), runtime: FakeClusterRuntime())
        do { _ = try await idle.readGuestMemory(); XCTFail() } catch let error as TuneGuestUnreadable { XCTAssertEqual(error.reason, "this Mac is no longer hosting a cluster") }
    }
}
#endif
