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
    /// Host choice, kept between launches: fill this Mac and GPU guests first, and give CPU-only guests the overflow.
    /// On unless the person turned it off: an unset key means a new install, which gets the default.
    @Published var fastFirstToggle = ClusterFillPreference.fastFirst() {
        didSet { UserDefaults.standard.set(fastFirstToggle, forKey: ClusterFillPreference.key) }
    }
    private var fillOrder: ClusterFillOrder { fastFirstToggle ? .fastFirst : .proportional }
    @Published var pairingEntry = ""
    @Published var introduceCode: String?

    enum CommitmentTarget: Equatable { case host, guest }

    private var coordinator: ClusterCoordinator?
    private var discovery: ClusterDiscovery?
    private var watchTask: Task<Void, Never>?
    private let memory: () -> MemoryInfo

    init(memory: @escaping () -> MemoryInfo = SystemInfo.memoryInfo) {
        self.memory = memory
        let info = memory()
        let ceiling = SafeLendCalculator.calculate(totalBytes: info.total, availableBytes: info.total)
        let defaultGiB = Double(ceiling.defaultBytes) / Double(1024 * 1024 * 1024)
        self.lendGiB = min(defaultGiB, info.total <= 8 * 1024 * 1024 * 1024 ? 2.5 : 5.0)
    }

    /// Hardware safe-lend ceiling (total RAM minus strict OS reserve), so macOS compressed cache never clamps the slider to 0.
    var localLimits: SafeLendLimits {
        let info = memory()
        return SafeLendCalculator.calculate(totalBytes: info.total, availableBytes: info.total)
    }

    /// Safe RAM this Mac can lend to another Host without breaching its OS reserve floor.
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
    func confirmCommitment(model: PublicModelConfig?) async {
        guard let target = commitmentTarget else { return }
        commitmentTarget = nil
        switch target {
        case .host:
            let peers = snapshot.discoveredPeers.filter { selectedPeerIds.contains($0.nodeId) }
            guard let coordinator else { return }
            await run {
                guard let model else { throw BlackTeamError("Choose a local GGUF model before clustering.") }
                let budget = try await Task.detached { try ClusterModelBudget(model) }.value
                let rpcTargets = try await self.reservedRPCTargets(for: peers)
                try await coordinator.confirmAndStartHostCluster(selectedPeers: peers, rpcTargets: rpcTargets, contextSize: model.context,
                                                                  modelGiB: budget.weightsGiB, hostSafeGiB: self.localHostBudgetGiB,
                                                                  commitmentAcknowledged: true, lazyQwen4: budget.lazyQwen4,
                                                                  fillOrder: self.fillOrder)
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

    /// "Uncluster & Reload": the model is started again on this Mac alone only if it fits here; otherwise a plain message.
    func stopHosting() async {
        guard let coordinator else { return }
        notice = nil
        error = nil
        let outcome = await coordinator.unclusterAndReload()
        if case .needsCluster = outcome { notice = outcome.message } else if case .failed = outcome { error = outcome.message }
    }

    func stopLending() async {
        guard let coordinator else { return }
        await coordinator.stopGuestLending()
    }

    func startBrowsing() async {
        guard let discovery, let coordinator else { return }
        await coordinator.loadTrustedPeers()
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
        notice = nil
        await run { try await coordinator.pairWithHost(code: code) }
        if error == nil {
            pairingEntry = ""
            notice = "Paired! Both Macs now trust each other — pick your Lend RAM amount and click Lock In & Lend."
        }
    }

    func dismissReturningPeerNotice() async {
        guard let coordinator else { return }
        await coordinator.dismissReturningPeerNotice()
    }

    func dismissDisconnectedPeerNotice() async {
        guard let coordinator else { return }
        await coordinator.dismissDisconnectedPeerNotice()
    }

    func reloadOnRemainingDevices(model: PublicModelConfig?) async {
        guard let coordinator else { return }
        await run {
            guard let model else { throw BlackTeamError("Choose a local GGUF model before clustering.") }
            let budget = try await Task.detached { try ClusterModelBudget(model) }.value
            try await coordinator.reloadOnRemainingDevices(contextSize: model.context, modelGiB: budget.weightsGiB,
                                                            hostSafeGiB: self.localHostBudgetGiB, lazyQwen4: budget.lazyQwen4,
                                                            fillOrder: self.fillOrder)
        }
    }

    func openLocalNetworkSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork") {
            NSWorkspace.shared.open(url)
        }
    }
}
