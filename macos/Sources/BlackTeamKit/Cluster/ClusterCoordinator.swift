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
    /// The model process ended on its own while this Mac was hosting a cluster; the UI offers a one-click reload.
    public var modelStoppedNotice: String?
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
    /// Told when the model process ends without being stopped.
    func setUnexpectedExitHandler(_ handler: (@Sendable (String) -> Void)?) async
}

extension ModelRuntime: ClusterRuntimeControl {}

/// What the host planned the cluster with, kept so a drop can re-plan on the devices that are left.
struct ClusterPlanInputs: Equatable, Sendable {
    var contextSize: Int, modelGiB: Double, hostSafeGiB: Double, lazyQwen4: Bool, fillOrder: ClusterFillOrder
}

/// Ties `ClusterTrustStore`, `ClusterDiscovery`, `SafeLendCalculator`, `TensorSplitPlanner`, `GuestMemoryWatchdog`
/// and the RPC tunnels to `ModelRuntime`'s lifecycle, and enforces the pre-join commitment: nothing joins or
/// lends until the person has explicitly acknowledged the reload, the stay-connected rule and the zero-disk-write
/// guarantee the UI shows first.
public actor ClusterCoordinator {
    private let trustStore: ClusterTrustStore
    private let discovery: ClusterDiscovery
    private let runtime: ClusterRuntimeControl
    /// `false` in unit tests, so they stay fast and pure (no real process, sockets or Bonjour). The real
    /// app passes `true`, so Instant Cluster actually spawns `llama-rpc-server`, opens live tunnels, and
    /// advertises/accepts real pairing connections.
    private let liveMode: Bool
    private var snap = ClusterSessionSnapshot()
    private var continuations: [UUID: AsyncStream<ClusterSessionSnapshot>.Continuation] = [:]
    #if canImport(IOKit)
    private var sleepAssertion: IOPMAssertionID?
    #endif

    // Live guest lending
    private var guestProcess: GuestRPCProcess?
    private var guestTunnel: GuestRPCTunnel?
    private var guestWatchdogTask: Task<Void, Never>?

    // Live host clustering
    private var hostTunnels: [String: HostRPCTunnel] = [:]
    /// The loopback proxy each active guest is reached on, and what the plan was made from: a drop re-plans on the rest.
    private var hostTargets: [String: String] = [:]
    private var planInputs: ClusterPlanInputs?

    // Live pairing window
    private var pairingServer: ClusterPairingServer?
    private var pairingWindowTask: Task<Void, Never>?

    public init(trustStore: ClusterTrustStore, discovery: ClusterDiscovery = ClusterDiscovery(), runtime: ClusterRuntimeControl, liveMode: Bool = false) {
        self.trustStore = trustStore; self.discovery = discovery; self.runtime = runtime; self.liveMode = liveMode
    }

    public func snapshot() -> ClusterSessionSnapshot { snap }

    /// Loads previously pinned peer IDs from `ClusterTrustStore` so restarts immediately show TRUSTED badges.
    public func loadTrustedPeers() async {
        let ids = await trustStore.trustedNodeIds()
        for id in ids where !snap.trustedNodeIds.contains(id) { snap.trustedNodeIds.append(id) }
        publish()
    }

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
                                            hostSafeGiB: Double, commitmentAcknowledged: Bool, lazyQwen4: Bool = false,
                                            fillOrder: ClusterFillOrder = .proportional) async throws {
        guard commitmentAcknowledged else {
            throw BlackTeamError("Review the reload and stay-connected commitment before clustering.")
        }

        var startedTunnels: [String: HostRPCTunnel] = [:]
        if liveMode {
            let identity = await trustStore.identity()
            for (peer, target) in zip(selectedPeers, rpcTargets) {
                guard let secret = await trustStore.sharedSecret(nodeId: peer.nodeId) else {
                    for tunnel in startedTunnels.values { await tunnel.stop() }
                    throw BlackTeamError("Pair \(peer.name) first with Introduce Device.")
                }
                guard target.hasPrefix("127.0.0.1:"), let port = Int(target.dropFirst("127.0.0.1:".count)) else {
                    for tunnel in startedTunnels.values { await tunnel.stop() }
                    throw BlackTeamError("Invalid cluster tunnel target for \(peer.name).")
                }
                let tunnel = HostRPCTunnel(localProxyPort: port, guestHost: peer.host, guestPort: peer.tlsPort,
                                           nodeId: identity.nodeId, peerNodeId: peer.nodeId, sharedSecret: secret,
                                           onPeerDisconnected: { [weak self] nodeId, reason in
                                               Task { await self?.handleHostPeerDisconnected(name: peer.name, nodeId: nodeId, reason: reason) }
                                           })
                do { try await tunnel.start() }
                catch {
                    for started in startedTunnels.values { await started.stop() }
                    throw BlackTeamError("Could not connect to \(peer.name): \(Self.describe(error))")
                }
                startedTunnels[peer.nodeId] = tunnel
            }
        }

        let plan: ClusterLaunchPlan
        do {
            plan = try TensorSplitPlanner.plan(hostSafeGiB: hostSafeGiB, guests: selectedPeers, rpcTargets: rpcTargets,
                                               contextSize: contextSize, modelGiB: modelGiB, lazyQwen4: lazyQwen4, fillOrder: fillOrder)
        } catch {
            for tunnel in startedTunnels.values { await tunnel.stop() }
            throw error
        }

        await runtime.setClusterPlan(plan)
        let previousTargets = hostTargets, previousInputs = planInputs
        hostTargets = Dictionary(uniqueKeysWithValues: zip(selectedPeers.map(\.nodeId), rpcTargets))
        planInputs = ClusterPlanInputs(contextSize: contextSize, modelGiB: modelGiB, hostSafeGiB: hostSafeGiB, lazyQwen4: lazyQwen4, fillOrder: fillOrder)

        if liveMode {
            do {
                // Always stop any running standalone or prior clustered llama-server first so ModelRuntime.start()
                // genuinely relaunches with the new --rpc and --tensor-split flags instead of returning the old process.
                try await runtime.stop(force: true)
                _ = try await runtime.start()
                for tunnel in hostTunnels.values { await tunnel.stop() }
                hostTunnels = startedTunnels
            } catch {
                for tunnel in startedTunnels.values { await tunnel.stop() }
                hostTargets = previousTargets; planInputs = previousInputs
                await runtime.setClusterPlan(hostTunnels.isEmpty ? nil : snap.activePlan)
                snap.lastError = Self.describe(error)
                publish()
                throw error
            }
        }

        snap.role = .host
        snap.activePeers = selectedPeers
        snap.activePlan = plan
        snap.disconnectedPeerNotice = nil
        snap.modelStoppedNotice = nil
        snap.returningPeerNotice = nil
        snap.lastError = nil
        publish()
        await runtime.setUnexpectedExitHandler { [weak self] message in Task { await self?.handleModelExited(message) } }
    }

    /// Locks in guest lending: spawns the loopback-only `llama-rpc-server`, opens the authenticated LAN tunnel
    /// to it, advertises this Mac over Bonjour, and starts the 2-second memory watchdog, all when `liveMode`.
    public func confirmAndStartGuestLending(lendGiB: Double, freeGiB: Double, keepAwake: Bool, autoRecluster: Bool,
                                             commitmentAcknowledged: Bool) async throws {
        guard commitmentAcknowledged else {
            throw BlackTeamError("Review the reload and stay-connected commitment before lending.")
        }
        if liveMode { try await startLiveGuestLending(lendGiB: lendGiB) }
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
        await runtime.setUnexpectedExitHandler(nil)
        await runtime.setClusterPlan(nil)
        if liveMode {
            try? await runtime.stop(force: true)
            for tunnel in hostTunnels.values { await tunnel.stop() }
            hostTunnels = [:]
        }
        snap.role = .off
        snap.activePeers = []
        snap.activePlan = nil
        snap.disconnectedPeerNotice = nil
        snap.modelStoppedNotice = nil
        snap.returningPeerNotice = nil
        hostTargets = [:]; planInputs = nil
        publish()
    }

    /// "Uncluster & Reload": ends the cluster and starts the model again on this Mac alone, but only when it fits here.
    /// A model that only fits the cluster is not started (it would fail on a port or on memory); the person gets a plain sentence.
    @discardableResult
    public func unclusterAndReload() async -> UnclusterOutcome {
        let inputs = planInputs
        await stopHostCluster()
        guard let inputs else { return .stopped }
        guard Self.fitsAlone(inputs) else { return .needsCluster }
        do { _ = try await runtime.start(); return .reloaded } catch {
            snap.lastError = Self.describe(error); publish()
            return .failed(Self.describe(error))
        }
    }

    public enum UnclusterOutcome: Equatable, Sendable {
        case stopped, reloaded, failed(String)
        /// This model is too big for this Mac alone, so it was not started.
        case needsCluster
        public var message: String? {
            switch self {
            case .needsCluster: return "This model needs the cluster: it does not fit on this Mac alone, so it was not reloaded. Lock the cluster in again to use it."
            case .failed(let why): return why
            default: return nil
            }
        }
    }

    /// Same sums as the planner, with no guests: does the model fit on this Mac by itself.
    static func fitsAlone(_ inputs: ClusterPlanInputs) -> Bool {
        (try? TensorSplitPlanner.plan(hostSafeGiB: inputs.hostSafeGiB, guests: [], rpcTargets: [], contextSize: inputs.contextSize,
                                      modelGiB: inputs.modelGiB, lazyQwen4: inputs.lazyQwen4, fillOrder: inputs.fillOrder)) != nil
    }

    public func stopGuestLending() async {
        guestWatchdogTask?.cancel(); guestWatchdogTask = nil
        if liveMode {
            await discovery.stopAdvertising()
            if let tunnel = guestTunnel { await tunnel.stop() }
            if let process = guestProcess { await process.stop() }
        }
        guestTunnel = nil
        guestProcess = nil
        snap.role = .off
        snap.guestLendGiB = 0
        snap.guestFreeGiB = 0
        snap.keepAwake = false
        snap.guestHealth = .normal
        releaseKeepAwake()
        publish()
    }

    // MARK: Live guest lending

    private func startLiveGuestLending(lendGiB: Double) async throws {
        guard let rpcExecutable = try Self.locateRPCServerExecutable() else {
            throw BlackTeamError("No cluster RPC worker was found. Set BLACK_TEAM_CLUSTER_RPC_EXECUTABLE to its executable path, or place llama-rpc-server in ~/.local/bin or /opt/homebrew/bin.")
        }
        let rpcPort = try await reserveLoopbackPort()
        let process = GuestRPCProcess(executable: rpcExecutable, port: rpcPort)
        try await process.start()

        let leasedBytes = Int(lendGiB * 1024 * 1024 * 1024)
        let pid = await process.currentPID()
        // The same numbers `runGuestWatchdog` uses, handed only to the paired host that asks over the authenticated control channel.
        let tunnel = GuestRPCTunnel(port: 0, trustStore: trustStore, backendPort: rpcPort, memoryReport: {
            let info = SystemInfo.memoryInfo()
            let rss = pid.flatMap { SystemInfo.processMemory(Int($0))?.resident } ?? 0
            return GuestMemoryReport(totalBytes: info.total, availableBytes: info.available, rpcServerRSS: rss, leasedBytes: leasedBytes)
        })
        do { try await tunnel.start() }
        catch { await process.stop(); throw error }
        let tlsPort = await tunnel.listeningPort

        let identity = await trustStore.identity()
        let info = SystemInfo.memoryInfo()
        let localPeer = ClusterPeer(nodeId: identity.nodeId, name: Self.localMacName(), chip: SystemInfo.cpuTopology().name,
                                    totalMB: info.total / (1024 * 1024), safeLendMB: Int(lendGiB * 1024), linkType: .ethernet,
                                    clusterId: identity.nodeId, state: .ready, host: "127.0.0.1", tlsPort: tlsPort)
        do { try await discovery.startAdvertising(localPeer) }
        catch { await tunnel.stop(); await process.stop(); throw error }

        guestProcess = process
        guestTunnel = tunnel
        guestWatchdogTask = Task { [weak self] in await self?.runGuestWatchdog(pid: pid, leasedBytes: leasedBytes) }
    }

    private func runGuestWatchdog(pid: Int32?, leasedBytes: Int) async {
        let watchdog = GuestMemoryWatchdog(memory: {
            let info = SystemInfo.memoryInfo()
            let rss = pid.flatMap { SystemInfo.processMemory(Int($0))?.resident } ?? 0
            return (info.available, rss)
        }, onEmergencyReclaim: {})
        var consecutiveCriticalTicks = 0
        while guestTunnel != nil {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard guestTunnel != nil else { break }
            let info = SystemInfo.memoryInfo()
            let reserveFloor = SafeLendCalculator.calculate(totalBytes: info.total, availableBytes: info.available).reserveBytes
            let health = watchdog.evaluate(reserveFloor: reserveFloor, leasedBytes: leasedBytes)
            snap.guestFreeGiB = Double(info.available) / Double(1024 * 1024 * 1024)
            snap.guestHealth = health
            publish()
            if case .critical = health {
                consecutiveCriticalTicks += 1
                // Require 3 consecutive critical samples (~6s sustained pressure) before dropping the guest
                // so a brief macOS page-cache or compile spike never kills a live cluster session mid-turn.
                if consecutiveCriticalTicks >= 3 { await stopGuestLending(); break }
            } else {
                consecutiveCriticalTicks = 0
            }
        }
    }

    #if os(macOS)
    private static func localMacName() -> String { Host.current().localizedName ?? "Mac" }
    #else
    private static func localMacName() -> String { ProcessInfo.processInfo.hostName }
    #endif

    static func locateRPCServerExecutable(environment: [String: String] = ProcessInfo.processInfo.environment) throws -> String? {
        if let path = environment["BLACK_TEAM_CLUSTER_RPC_EXECUTABLE"], !path.isEmpty {
            guard path.hasPrefix("/"), !path.utf8.contains(0), isExecutableFile(path) else {
                throw BlackTeamError("BLACK_TEAM_CLUSTER_RPC_EXECUTABLE must name an executable file using its absolute path.")
            }
            return path
        }
        if let found = RuntimeInstaller.rpcServerExecutable(beside: "") { return found }
        let homebrew = "/opt/homebrew/bin/llama-rpc-server"
        return FileManager.default.isExecutableFile(atPath: homebrew) ? homebrew : nil
    }

    private static func describe(_ error: Error) -> String { (error as? BlackTeamError)?.message ?? error.localizedDescription }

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

    // MARK: Live pairing window

    /// Host side: opens a real `ClusterPairingServer`, generates the 6-digit code, and (live mode) advertises
    /// a temporary `cid == "PAIR"` Bonjour beacon so the Guest can find this Mac without typing an IP. Expires
    /// automatically after 120s, matching `ClusterTrustStore`'s own code TTL.
    public func startPairingWindow(hostName: String) async throws {
        pairingWindowTask?.cancel(); pairingWindowTask = nil
        await pairingServer?.stop()
        let identity = await trustStore.identity()
        let fingerprint = identity.nodeId
        let server = ClusterPairingServer(trustStore: trustStore, hostIdentity: identity, hostName: hostName, hostFingerprint: fingerprint,
                                          onPaired: { [weak self] nodeId, _ in Task { await self?.handlePaired(nodeId) } })
        let port = try await server.start()
        pairingServer = server
        snap.pairingCode = await trustStore.generatePairingCode()
        publish()

        if liveMode {
            let info = SystemInfo.memoryInfo()
            let beacon = ClusterPeer(nodeId: identity.nodeId, name: hostName, chip: SystemInfo.cpuTopology().name,
                                     totalMB: info.total / (1024 * 1024), safeLendMB: 0, linkType: .ethernet, clusterId: "PAIR",
                                     state: .paused, host: "127.0.0.1", tlsPort: port)
            do { try await discovery.startAdvertising(beacon) }
            catch { await server.stop(); pairingServer = nil; throw error }
        }

        pairingWindowTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000_000)
            await self?.expirePairingWindow()
        }
    }

    private func handlePaired(_ nodeId: String) async {
        guard !snap.trustedNodeIds.contains(nodeId) else { return }
        snap.trustedNodeIds.append(nodeId)
        snap.pairingCode = nil
        publish()
        await expirePairingWindow()
    }

    private func expirePairingWindow() async {
        pairingWindowTask?.cancel(); pairingWindowTask = nil
        await pairingServer?.stop()
        pairingServer = nil
        if liveMode { await discovery.stopAdvertising() }
        snap.pairingCode = nil
        publish()
    }

    /// Guest side: pairs with the discovered `cid == "PAIR"` beacon (or an explicit host/port), and pins the
    /// trust `ClusterPairingClient` just saved.
    public func pairWithHost(code: String, host: String? = nil, port: Int? = nil) async throws {
        let identity = await trustStore.identity()
        let targetHost: String
        let targetPort: Int
        if let host, let port {
            targetHost = host; targetPort = port
        } else if let beacon = snap.discoveredPeers.first(where: isPairingBeacon) {
            targetHost = beacon.host; targetPort = beacon.tlsPort
        } else {
            throw BlackTeamError("No device is waiting to pair. Ask the other Mac to tap Introduce Device.")
        }
        let result = try await ClusterPairingClient.pair(host: targetHost, port: targetPort, code: code, guestIdentity: identity,
                                                          guestName: Self.localMacName(), guestFingerprint: identity.nodeId, trustStore: trustStore)
        if !snap.trustedNodeIds.contains(result.hostNodeId) { snap.trustedNodeIds.append(result.hostNodeId) }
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
        hostTargets[nodeId] = nil
        if liveMode, let tunnel = hostTunnels.removeValue(forKey: nodeId) { await tunnel.stop() }
        snap.disconnectedPeerNotice = "\(name) disconnected mid-session. Your conversation is saved."
        snap.modelStoppedNotice = nil
        snap.activePlan = nil
        publish()
        // Clear the stale cluster plan BEFORE stopping so the next turn never relaunches llama-server
        // pointing at a dead --rpc proxy port (which causes immediate "Compute error." failures).
        await runtime.setClusterPlan(nil)
        try? await runtime.stop(force: true)
        // The model process is gone and its port is closed, so a connected harness is refused at once. Whatever starts next
        // (Reload, or Start server) is planned on the devices that are left, never on the one that dropped.
        if let plan = remainingPlan() {
            await runtime.setClusterPlan(plan)
            snap.activePlan = plan
        } else if planInputs != nil {
            snap.disconnectedPeerNotice? += " This model needs the cluster, so it cannot run on the remaining devices alone."
        }
        publish()
    }

    /// The model ended on its own while clustered: the person is told, and Reload starts it again on the devices that are still here.
    public func handleModelExited(_ message: String) async {
        guard snap.role == .host else { return }
        snap.modelStoppedNotice = "\(message) The cluster is still connected."
        publish()
    }

    public func dismissDisconnectedPeerNotice() {
        snap.disconnectedPeerNotice = nil
        snap.modelStoppedNotice = nil
        publish()
    }

    /// A plan over the guests that are still active, from the stored targets and inputs. Nil when nothing fits or nothing was planned.
    private func remainingPlan(with inputs: ClusterPlanInputs? = nil) -> ClusterLaunchPlan? {
        guard let inputs = inputs ?? planInputs else { return nil }
        let peers = snap.activePeers.filter { hostTargets[$0.nodeId] != nil }
        guard !peers.isEmpty else { return nil }
        return try? TensorSplitPlanner.plan(hostSafeGiB: inputs.hostSafeGiB, guests: peers, rpcTargets: peers.compactMap { hostTargets[$0.nodeId] },
                                            contextSize: inputs.contextSize, modelGiB: inputs.modelGiB, lazyQwen4: inputs.lazyQwen4, fillOrder: inputs.fillOrder)
    }

    /// "Reload on Remaining Devices": re-plans across whatever peers are still active and restarts the model, always starting it.
    /// With no guest left it runs on this Mac alone if the model fits here; otherwise it says so rather than trying.
    public func reloadOnRemainingDevices(contextSize: Int, modelGiB: Double, hostSafeGiB: Double, lazyQwen4: Bool = false,
                                         fillOrder: ClusterFillOrder = .proportional) async throws {
        snap.disconnectedPeerNotice = nil
        snap.modelStoppedNotice = nil
        let inputs = ClusterPlanInputs(contextSize: contextSize, modelGiB: modelGiB, hostSafeGiB: hostSafeGiB, lazyQwen4: lazyQwen4, fillOrder: fillOrder)
        planInputs = inputs
        if snap.activePeers.filter({ hostTargets[$0.nodeId] != nil }).isEmpty {
            await stopHostCluster()
            guard Self.fitsAlone(inputs) else { throw BlackTeamError(UnclusterOutcome.needsCluster.message ?? "This model needs the cluster.") }
            _ = try await runtime.start()
            return
        }
        guard let plan = remainingPlan(with: inputs) else {
            snap.activePlan = nil; publish()
            throw BlackTeamError("The devices that are left cannot hold this model. Add a device or choose a smaller model.")
        }
        // Whatever is still running (or hanging) on the old plan is stopped, so the start below launches on the new one.
        try? await runtime.stop(force: true)
        await runtime.setClusterPlan(plan)
        snap.activePlan = plan
        publish()
        _ = try await runtime.start()
    }

    // MARK: Tuning

    /// The host cluster as the optimizer needs it (Runtime/Tune.swift, App/BackendTune.swift): the active plan and a reader of the
    /// guests' memory. Nil unless this Mac is hosting a cluster with at least one guest.
    public func tuneCluster() -> TuneCluster? {
        guard snap.role == .host, let plan = snap.activePlan, !plan.rpcTargets.isEmpty else { return nil }
        let all = Array(snap.activePeers.prefix(plan.rpcTargets.count))
        let names = plan.participatingGuestIndices.compactMap { $0 < all.count ? all[$0].name : nil }
        let reader = TuneGuestMemory(names: names) { [weak self] in
            guard let self else { throw TuneGuestUnreadable(guest: names.first ?? "a guest", reason: "Instant Cluster has stopped") }
            return try await self.readGuestMemory()
        }
        return TuneCluster(plan: plan, guests: reader)
    }

    /// Each active guest's memory, for the batch test: asked of every guest at once over its paired, authenticated control channel
    /// (`HostRPCTunnel.requestGuestMemory`), each answering with what its own watchdog measures. A guest that does not answer in time (an
    /// older version, asleep, slow) or has left the cluster makes this throw for that guest, and the tuner keeps to the default batch pair.
    public func readGuestMemory(timeout: TimeInterval = 2) async throws -> [TuneGuestSample] {
        guard snap.role == .host, let plan = snap.activePlan else {
            throw TuneGuestUnreadable(guest: "a guest", reason: "this Mac is no longer hosting a cluster")
        }
        let everyone = Array(snap.activePeers.prefix(plan.rpcTargets.count))
        guard everyone.count == plan.rpcTargets.count, !everyone.isEmpty else {
            throw TuneGuestUnreadable(guest: "a guest", reason: "it has left the cluster")
        }
        // A guest on 0% takes no part in the model: it is skipped, not read and not counted as unreadable.
        let peers = plan.participatingGuestIndices.map { everyone[$0] }
        if peers.isEmpty { return [] }
        let tunnels = peers.map { hostTunnels[$0.nodeId] }
        let answers: [Result<GuestMemoryReport, GuestMemoryReadError>] = await withTaskGroup(of: (Int, Result<GuestMemoryReport, GuestMemoryReadError>).self) { group in
            for (index, tunnel) in tunnels.enumerated() {
                group.addTask {
                    guard let tunnel else { return (index, .failure(.notConnected)) }
                    do { return (index, .success(try await tunnel.requestGuestMemory(timeout: timeout))) }
                    catch { return (index, .failure((error as? GuestMemoryReadError) ?? .refused)) }
                }
            }
            var ordered = [Result<GuestMemoryReport, GuestMemoryReadError>](repeating: .failure(.notConnected), count: tunnels.count)
            for await (index, result) in group { ordered[index] = result }
            return ordered
        }
        var samples: [TuneGuestSample] = []
        for (peer, answer) in zip(peers, answers) {
            switch answer {
            case .failure(let error): throw TuneGuestUnreadable(guest: peer.name, reason: error.reason)
            case .success(let report):
                samples.append(TuneGuestSample(name: peer.name, totalBytes: report.totalBytes, availableBytes: report.availableBytes,
                                               rpcServerRSS: report.rpcServerRSS, leasedBytes: report.leasedBytes))
            }
        }
        return samples
    }

    /// For tests: stands in for the live tunnels that `confirmAndStartHostCluster` opens, so the reader can be exercised without a model.
    func installHostForTesting(peers: [ClusterPeer], plan: ClusterLaunchPlan, tunnels: [String: HostRPCTunnel]) {
        snap.role = .host; snap.activePeers = peers; snap.activePlan = plan
        hostTunnels = tunnels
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
