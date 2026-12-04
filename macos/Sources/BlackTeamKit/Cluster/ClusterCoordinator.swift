import Foundation
#if canImport(IOKit)
import IOKit.pwr_mgt
#endif

/// Whether this Mac is lending memory, borrowing it, or out of a cluster entirely.
public enum ClusterRole: String, Codable, Equatable, Sendable { case off, host, guest }

/// Everything the UI needs to draw Instant Cluster, published after every state change.
public struct ClusterSessionSnapshot: Codable, Equatable, Sendable {
    public var role: ClusterRole = .off
    public var activePeers: [ClusterPeer] = []
    public var discoveredPeers: [ClusterPeer] = []
    public var trustedNodeIds: [String] = []
    public var activePlan: ClusterLaunchPlan?
    public var guestLendGiB: Double = 0
    public var guestFreeGiB: Double = 0
    public var guestHealth: GuestMemoryHealth = .normal
    public var keepAwake: Bool = false
    public var autoRecluster: Bool = false
    public var pairingCode: String?
    public var localNetworkDenied: Bool = false
    /// A paired peer that just came back while a model was already running; the UI offers a one-click rebalance.
    public var returningPeerNotice: ClusterPeer?
    /// A peer that dropped mid-session; the runtime has already been stopped, and the UI offers a one-click reload.
    public var disconnectedPeerNotice: String?
    public var lastError: String?
    public init() {}
}

/// The slice of `ModelRuntime` Instant Cluster needs: setting the plan the next start launches with, and
/// forcing a stop when a peer drops. A small protocol, rather than the concrete actor, keeps the coordinator
/// testable with a lightweight fake.
public protocol ClusterRuntimeControl: Sendable {
    func setClusterPlan(_ plan: ClusterLaunchPlan?) async
    func start() async throws -> String
    func stop(force: Bool) async throws
}

extension ModelRuntime: ClusterRuntimeControl {}

/// Ties `ClusterTrustStore`, `ClusterDiscovery`, `SafeLendCalculator`, `TensorSplitPlanner`, `GuestMemoryWatchdog`
/// and the RPC tunnels to `ModelRuntime`'s lifecycle, and enforces the pre-join commitment: nothing joins or
/// lends until the person has explicitly acknowledged the reload, the stay-connected rule and the zero-disk-write
/// guarantee the UI shows first.
public actor ClusterCoordinator {
    private let trustStore: ClusterTrustStore
    private let discovery: ClusterDiscovery
    private let runtime: ClusterRuntimeControl
    private var snap = ClusterSessionSnapshot()
    private var continuations: [UUID: AsyncStream<ClusterSessionSnapshot>.Continuation] = [:]
    #if canImport(IOKit)
    private var sleepAssertion: IOPMAssertionID?
    #endif

    public init(trustStore: ClusterTrustStore, discovery: ClusterDiscovery = ClusterDiscovery(), runtime: ClusterRuntimeControl) {
        self.trustStore = trustStore; self.discovery = discovery; self.runtime = runtime
    }

    public func snapshot() -> ClusterSessionSnapshot { snap }

    /// A live feed of every state change, starting with the current one.
    public func changes() -> AsyncStream<ClusterSessionSnapshot> {
        AsyncStream { continuation in
            let id = UUID()
            continuations[id] = continuation
            continuation.yield(snap)
            continuation.onTermination = { [weak self] _ in Task { await self?.removeContinuation(id) } }
        }
    }

    private func removeContinuation(_ id: UUID) { continuations[id] = nil }
    private func publish() { for continuation in continuations.values { continuation.yield(snap) } }

    // MARK: Commitment guard

    /// Locks in a host cluster: plans the tensor split across `selectedPeers`, hands it to `ModelRuntime`, and
    /// records the active plan. The caller still has to stop and start the runtime to actually reload the model;
    /// that ~10 second reload is exactly what the pre-join commitment sheet warns about.
    public func confirmAndStartHostCluster(selectedPeers: [ClusterPeer], rpcTargets: [String], contextSize: Int, modelGiB: Double,
                                            hostSafeGiB: Double, commitmentAcknowledged: Bool) async throws {
        guard commitmentAcknowledged else {
            throw BlackTeamError("Review the reload and stay-connected commitment before clustering.")
        }
        let plan = try TensorSplitPlanner.plan(hostSafeGiB: hostSafeGiB, guests: selectedPeers, rpcTargets: rpcTargets,
                                               contextSize: contextSize, modelGiB: modelGiB)
        await runtime.setClusterPlan(plan)
        snap.role = .host
        snap.activePeers = selectedPeers
        snap.activePlan = plan
        snap.disconnectedPeerNotice = nil
        snap.returningPeerNotice = nil
        snap.lastError = nil
        publish()
    }

    /// Locks in guest lending: nothing is sent anywhere by this call alone; it only records the lease the person
    /// chose and, if asked, keeps this Mac from sleeping while it is lending.
    public func confirmAndStartGuestLending(lendGiB: Double, freeGiB: Double, keepAwake: Bool, autoRecluster: Bool,
                                             commitmentAcknowledged: Bool) throws {
        guard commitmentAcknowledged else {
            throw BlackTeamError("Review the reload and stay-connected commitment before lending.")
        }
        snap.role = .guest
        snap.guestLendGiB = lendGiB
        snap.guestFreeGiB = freeGiB
        snap.keepAwake = keepAwake
        snap.autoRecluster = autoRecluster
        snap.guestHealth = .normal
        snap.lastError = nil
        if keepAwake { applyKeepAwake() } else { releaseKeepAwake() }
        publish()
    }

    public func stopHostCluster() async {
        await runtime.setClusterPlan(nil)
        snap.role = .off
        snap.activePeers = []
        snap.activePlan = nil
        snap.disconnectedPeerNotice = nil
        snap.returningPeerNotice = nil
        publish()
    }

    public func stopGuestLending() {
        snap.role = .off
        snap.guestLendGiB = 0
        snap.guestFreeGiB = 0
        snap.keepAwake = false
        snap.guestHealth = .normal
        releaseKeepAwake()
        publish()
    }

    // MARK: Discovery

    public func updateDiscoveredPeers(_ peers: [ClusterPeer], localNetworkDenied: Bool) {
        snap.discoveredPeers = peers
        snap.localNetworkDenied = localNetworkDenied
        publish()
    }

    /// Call once pairing (trust pinning) succeeds for a node, so a later reappearance is recognised as "returning".
    public func markTrusted(_ nodeId: String) {
        guard !snap.trustedNodeIds.contains(nodeId) else { return }
        snap.trustedNodeIds.append(nodeId)
        publish()
    }

    public func generatePairingCode() async {
        snap.pairingCode = await trustStore.generatePairingCode()
        publish()
    }

    public func clearPairingCode() {
        snap.pairingCode = nil
        publish()
    }

    /// A previously paired peer has come back on the network. Busy (a model is running): the person is told and
    /// chooses to rebalance. Idle: it quietly rejoins the active set, ready for the next start.
    public func peerReturned(_ peer: ClusterPeer, hostBusy: Bool) {
        guard snap.trustedNodeIds.contains(peer.nodeId) else { return }
        if hostBusy {
            snap.returningPeerNotice = peer
        } else {
            if !snap.activePeers.contains(where: { $0.nodeId == peer.nodeId }) { snap.activePeers.append(peer) }
            snap.returningPeerNotice = nil
        }
        publish()
    }

    public func dismissReturningPeerNotice() {
        snap.returningPeerNotice = nil
        publish()
    }

    // MARK: Unexpected disconnect recovery

    /// Wired as a `HostRPCTunnel`'s `onPeerDisconnected`. Stops the runtime immediately (it can no longer reach
    /// every tensor-split target) and leaves a one-click recovery notice instead of hanging silently.
    public func handleHostPeerDisconnected(name: String, nodeId: String, reason: String) async {
        guard snap.role == .host else { return }
        snap.activePeers.removeAll { $0.nodeId == nodeId }
        snap.disconnectedPeerNotice = "\(name) disconnected mid-session. Your conversation is saved."
        publish()
        try? await runtime.stop(force: true)
    }

    public func dismissDisconnectedPeerNotice() {
        snap.disconnectedPeerNotice = nil
        publish()
    }

    /// "Reload on Remaining Devices": re-plans across whatever peers are still active and restarts the model.
    public func reloadOnRemainingDevices(contextSize: Int, modelGiB: Double, hostSafeGiB: Double) async throws {
        snap.disconnectedPeerNotice = nil
        guard !snap.activePeers.isEmpty else { await stopHostCluster(); return }
        let rpcTargets = Array((snap.activePlan?.rpcTargets ?? []).prefix(snap.activePeers.count))
        let plan = try TensorSplitPlanner.plan(hostSafeGiB: hostSafeGiB, guests: snap.activePeers, rpcTargets: rpcTargets,
                                               contextSize: contextSize, modelGiB: modelGiB)
        await runtime.setClusterPlan(plan)
        snap.activePlan = plan
        publish()
        _ = try await runtime.start()
    }

    // MARK: Guest health

    public func updateGuestHealth(_ health: GuestMemoryHealth) {
        snap.guestHealth = health
        publish()
    }

    // MARK: Keep awake (guest lending only)

    #if canImport(IOKit)
    private func applyKeepAwake() {
        guard sleepAssertion == nil else { return }
        var id: IOPMAssertionID = 0
        let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn), "Black Team Instant Cluster" as CFString, &id)
        if result == kIOReturnSuccess { sleepAssertion = id }
    }
    private func releaseKeepAwake() {
        if let id = sleepAssertion { IOPMAssertionRelease(id); sleepAssertion = nil }
    }
    #else
    private func applyKeepAwake() {}
    private func releaseKeepAwake() {}
    #endif
}
