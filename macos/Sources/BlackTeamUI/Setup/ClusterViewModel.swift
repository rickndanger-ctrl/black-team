import SwiftUI
import AppKit
import BlackTeamKit

/// Instant Cluster's live UI binding: wraps a `ClusterCoordinator` and `SafeLendCalculator` so the panel always
/// has a safe local figure to show, even before any peer is online.
@MainActor
final class ClusterViewModel: ObservableObject {
    @Published var snapshot = ClusterSessionSnapshot()
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    @Published var commitmentTarget: CommitmentTarget?
    @Published var selectedPeerIds: Set<String> = []
    @Published var lendGiB: Double = 0
    @Published var keepAwakeToggle = false
    @Published var autoReclusterToggle = true
    @Published var pairingEntry = ""
    @Published var introduceCode: String?

    enum CommitmentTarget: Equatable { case host, guest }

    private var coordinator: ClusterCoordinator?
    private var discovery: ClusterDiscovery?
    private var watchTask: Task<Void, Never>?
    private let memory: () -> MemoryInfo

    init(memory: @escaping () -> MemoryInfo = SystemInfo.memoryInfo) {
        self.memory = memory
    }

    /// The local safe-lend figures right now (for Guest lending mode).
    var localLimits: SafeLendLimits {
        let info = memory()
        return SafeLendCalculator.calculate(totalBytes: info.total, availableBytes: info.available)
    }

    /// Safe RAM this Mac can lend to another Host right now without hurting open apps.
    var localSafeGiB: Double { Double(localLimits.maximumBytes) / Double(1024 * 1024 * 1024) }

    /// Unified RAM budget this Mac can dedicate when acting as the Host (total minus OS reserve).
    var localHostBudgetGiB: Double {
        let info = memory()
        let reserve = localLimits.reserveBytes
        let budget = max(0, min(Int(Double(info.total) * 0.72), info.total - reserve))
        return Double(budget) / Double(1024 * 1024 * 1024)
    }

    /// Host local model budget plus every active peer's lent RAM: the number the pool bar shows.
    var totalPoolGiB: Double {
        localHostBudgetGiB + snapshot.activePeers.reduce(0) { $0 + Double($1.safeLendMB) / 1024 }
    }

    func attach(_ coordinator: ClusterCoordinator, discovery: ClusterDiscovery) {
        guard self.coordinator == nil else { return }
        self.coordinator = coordinator
        self.discovery = discovery
        watchTask = Task { @MainActor [weak self] in
            guard let self, let coordinator = self.coordinator else { return }
            for await next in await coordinator.changes() { self.snapshot = next }
        }
    }

    func stop() {
        watchTask?.cancel()
        watchTask = nil
    }

    // MARK: Actions

    /// Runs one action; its error appears inline, never as an alert.
    private func run(_ work: () async throws -> Void) async {
        if busy { return }
        busy = true
        error = nil
        defer { busy = false }
        do { try await work() } catch { self.error = plainMessage(error) }
    }

    func beginHostCommitment() { commitmentTarget = .host }
    func beginGuestCommitment() { commitmentTarget = .guest }
    func cancelCommitment() { commitmentTarget = nil }

    /// "Lock In & Cluster" from the commitment sheet.
    func confirmCommitment(contextSize: Int, modelGiB: Double) async {
        guard let target = commitmentTarget else { return }
        commitmentTarget = nil
        switch target {
        case .host:
            let peers = snapshot.discoveredPeers.filter { selectedPeerIds.contains($0.nodeId) }
            guard let coordinator else { return }
            await run {
                let rpcTargets = try await self.reservedRPCTargets(for: peers)
                try await coordinator.confirmAndStartHostCluster(selectedPeers: peers, rpcTargets: rpcTargets, contextSize: contextSize,
                                                                  modelGiB: modelGiB, hostSafeGiB: self.localHostBudgetGiB, commitmentAcknowledged: true)
            }
        case .guest:
            guard let coordinator else { return }
            await run {
                try await coordinator.confirmAndStartGuestLending(lendGiB: self.lendGiB, freeGiB: self.localSafeGiB, keepAwake: self.keepAwakeToggle,
                                                            autoRecluster: self.autoReclusterToggle, commitmentAcknowledged: true)
            }
        }
    }

    /// Loopback proxy ports for the selected guests. One `HostRPCTunnel` is started per peer by the caller that
    /// owns the real network session; here we only reserve the local ports `llama-server --rpc` will dial.
    private func reservedRPCTargets(for peers: [ClusterPeer]) async throws -> [String] {
        var targets: [String] = []
        for _ in peers { targets.append("127.0.0.1:\(try await reserveLoopbackPort())") }
        return targets
    }

    func stopHosting() async {
        guard let coordinator else { return }
        await coordinator.stopHostCluster()
    }

    func stopLending() async {
        guard let coordinator else { return }
        await coordinator.stopGuestLending()
    }

    func startBrowsing() async {
        guard let discovery, let coordinator else { return }
        await discovery.setOnChange { [coordinator] snapshot in
            Task { await coordinator.updateDiscoveredPeers(snapshot.peers, localNetworkDenied: snapshot.localNetworkDenied) }
        }
        await discovery.startBrowsing()
    }

    func generatePairingCode() async {
        guard let coordinator else { return }
        do { try await coordinator.startPairingWindow(hostName: Host.current().localizedName ?? "Mac") }
        catch { self.error = plainMessage(error) }
        introduceCode = snapshot.pairingCode
    }

    /// "Introduce to Cluster" on the Guest side: pairs with the Host's discovered `cid == "PAIR"` beacon (or,
    /// if none was discovered yet, nothing happens — the person is shown the beacon status line instead).
    func introduceToCluster() async {
        guard let coordinator else { return }
        let code = pairingEntry
        await run { try await coordinator.pairWithHost(code: code) }
        if error == nil { pairingEntry = "" }
    }

    func dismissReturningPeerNotice() async {
        guard let coordinator else { return }
        await coordinator.dismissReturningPeerNotice()
    }

    func dismissDisconnectedPeerNotice() async {
        guard let coordinator else { return }
        await coordinator.dismissDisconnectedPeerNotice()
    }

    func reloadOnRemainingDevices(contextSize: Int, modelGiB: Double) async {
        guard let coordinator else { return }
        await run { try await coordinator.reloadOnRemainingDevices(contextSize: contextSize, modelGiB: modelGiB, hostSafeGiB: self.localSafeGiB) }
    }

    func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }
}
