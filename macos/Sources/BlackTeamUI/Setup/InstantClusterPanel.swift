import SwiftUI
import BlackTeamKit

/// "AirDrop for VRAM": the combined pool bar, the host/guest controls, and the pre-join commitment sheet.
/// Shown under `ModelSection` on the Models page; works before any peer is online, showing only this
/// Mac's own safe-lend figure.
struct InstantClusterPanel: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var cluster: ClusterViewModel
    @State private var mode: Mode = .host
    @Environment(\.btTheme) private var theme

    private enum Mode: String, CaseIterable { case host = "Pool Devices (Host)", guest = "Lend RAM (Guest)" }

    init(model: AppModel) {
        self.model = model
        _cluster = ObservedObject(wrappedValue: model.cluster)
    }

    var body: some View {
        WorkCard(label: "INSTANT CLUSTER", title: "AirDrop for VRAM") {
            CardText("Combine the safe, unused memory on every Black Team Mac on this network into one pool, so a model too big for any one of them fits across all of them.")
            poolBar.padding(.top, 16)
            if let notice = cluster.error { BTBanner(kind: .error, message: notice) { cluster.error = nil }.padding(.top, 14) }
            Divider().overlay(theme.line).padding(.vertical, 18)
            roleControls
        }
        .sheet(item: Binding(get: { cluster.commitmentTarget.map { IdentifiedTarget(value: $0) } }, set: { cluster.commitmentTarget = $0?.value })) { wrapped in
            ClusterCommitmentSheet(model: model, target: wrapped.value)
        }
    }

    // MARK: Pool bar

    private var poolBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("COMBINED POOL").btEyebrow(theme)
                Spacer()
                Text("\(cluster.totalPoolGiB, specifier: "%.1f") GB total").font(BTFont.mono(11)).foregroundStyle(theme.ink2)
            }
            GeometryReader { geo in
                HStack(spacing: 2) {
                    segment(width: geo.size.width, fraction: cluster.localHostBudgetGiB / max(cluster.totalPoolGiB, 0.01), color: theme.accent)
                    ForEach(cluster.snapshot.activePeers, id: \.nodeId) { peer in
                        segment(width: geo.size.width, fraction: (Double(peer.safeLendMB) / 1024) / max(cluster.totalPoolGiB, 0.01), color: theme.ok)
                    }
                }
            }
            .frame(height: 8)
            HStack(spacing: 14) {
                legend(color: theme.accent, text: String(format: "This Mac \u{00B7} %.1f GB host budget", cluster.localHostBudgetGiB))
                ForEach(cluster.snapshot.activePeers, id: \.nodeId) { peer in
                    legend(color: theme.ok, text: String(format: "%@ \u{00B7} %.1f GB", peer.name, Double(peer.safeLendMB) / 1024.0))
                }
            }
            Text(poolHint).btBody(11.5, 1.6, theme.muted).padding(.top, 2)
        }
    }

    private var poolHint: String {
        if cluster.totalPoolGiB >= 70 { return "A 70B-class model fits comfortably in this pool." }
        if cluster.totalPoolGiB >= 30 { return "A 30-70B model fits in this pool." }
        if cluster.totalPoolGiB >= 12 { return "A 7-13B model fits comfortably on its own." }
        return "Pair another Mac to unlock a larger model tier."
    }

    private func segment(width: CGFloat, fraction: Double, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: max(2, width * CGFloat(max(0, min(1, fraction)))))
    }

    private func legend(color: Color, text: String) -> some View {
        HStack(spacing: 6) { Circle().fill(color).frame(width: 6, height: 6); Text(text).font(BTFont.mono(10.5)).foregroundStyle(theme.ink2) }
    }

    // MARK: Role controls

    @ViewBuilder private var roleControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if cluster.snapshot.role == .off {
                Picker("", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if cluster.snapshot.role == .guest || (cluster.snapshot.role == .off && mode == .guest) {
                guestControls
            } else {
                hostControls
            }
        }
    }

    private var hostControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("NEARBY DEVICES").btEyebrow(theme)
            if cluster.snapshot.discoveredPeers.isEmpty {
                CardText("No other Black Team Mac was found on this network yet.", small: true)
            } else {
                ForEach(cluster.snapshot.discoveredPeers, id: \.nodeId) { peer in peerRow(peer) }
            }
            HStack(spacing: 10) {
                Button("Introduce Device") { Task { await cluster.generatePairingCode() } }.buttonStyle(.btSecondary)
                if let code = cluster.snapshot.pairingCode {
                    Text(code).font(BTFont.mono(16, .semibold)).tracking(2).foregroundStyle(theme.accent)
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).stroke(theme.line2, lineWidth: 1))
                }
                Spacer()
                if cluster.snapshot.role == .host {
                    Button("Uncluster & Reload") { Task { await cluster.stopHosting() } }.buttonStyle(.btDanger)
                } else {
                    Button("Lock In & Cluster") { cluster.beginHostCommitment() }.buttonStyle(.btPrimary)
                        .disabled(cluster.selectedPeerIds.isEmpty || cluster.busy)
                }
            }
        }
    }

    private func peerRow(_ peer: ClusterPeer) -> some View {
        let selected = cluster.selectedPeerIds.contains(peer.nodeId)
        let trusted = cluster.snapshot.trustedNodeIds.contains(peer.nodeId)
        return HStack(spacing: 12) {
            BTCheckMark(on: selected).onTapGesture {
                if selected { cluster.selectedPeerIds.remove(peer.nodeId) } else { cluster.selectedPeerIds.insert(peer.nodeId) }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(peer.name).font(BTFont.body(13, .medium)).foregroundStyle(theme.ink)
                Text("\(peer.chip) \u{00B7} \(peer.safeLendMB / 1024) GB safe to lend").font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
            }
            Spacer()
            BTStatusPill(text: linkLabel(peer.linkType), kind: .neutral, compact: true)
            if trusted { BTStatusPill(text: "TRUSTED", kind: .ok, compact: true) }
        }
        .padding(.vertical, 8)
    }

    private func linkLabel(_ link: ClusterPeer.LinkType) -> String {
        switch link { case .ethernet: return "ETH"; case .thunderbolt: return "TB"; case .wifi: return "WI-FI" }
    }

    private var guestControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("LEND MEMORY").btEyebrow(theme)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Lend up to").font(BTFont.body(12.5)).foregroundStyle(theme.ink2)
                    Spacer()
                    Text("\(cluster.lendGiB, specifier: "%.1f") GB").font(BTFont.mono(13, .semibold)).foregroundStyle(theme.ink)
                }
                Slider(value: $cluster.lendGiB, in: 0...max(0.1, cluster.localSafeGiB))
                Text(String(format: "%.1f GB strictly reserved for macOS.", Double(cluster.localLimits.reserveBytes) / 1_073_741_824.0)).font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
            }
            Toggle("Auto-Recluster on Home Network", isOn: $cluster.autoReclusterToggle).toggleStyle(.switch)
            Toggle("Keep Mac awake while lending", isOn: $cluster.keepAwakeToggle).toggleStyle(.switch)
            HStack(spacing: 10) {
                BTTextField("6-digit code", text: $cluster.pairingEntry, mono: true, compactHeight: 32).frame(width: 140)
                Button("Introduce to Cluster") { }.buttonStyle(.btSecondary)
                Spacer()
                if cluster.snapshot.role == .guest {
                    Button("Stop Lending & Reclaim RAM") { Task { await cluster.stopLending() } }.buttonStyle(.btDanger)
                } else {
                    Button("Lock In & Lend") { cluster.beginGuestCommitment() }.buttonStyle(.btPrimary).disabled(cluster.lendGiB <= 0)
                }
            }
        }
    }
}

private struct IdentifiedTarget: Identifiable {
    let value: ClusterViewModel.CommitmentTarget
    var id: String { value == .host ? "host" : "guest" }
}

/// The unmistakable pre-join warning: the ~10 second reload, the stay-connected rule, and the zero-disk-write
/// guarantee, with an explicit Wi-Fi note when any selected peer is wireless.
struct ClusterCommitmentSheet: View {
    @ObservedObject var model: AppModel
    let target: ClusterViewModel.CommitmentTarget
    @Environment(\.btTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    private var cluster: ClusterViewModel { model.cluster }

    private var hasWifiPeer: Bool {
        cluster.snapshot.discoveredPeers.contains { cluster.selectedPeerIds.contains($0.nodeId) && $0.linkType == .wifi }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("BEFORE YOU CLUSTER").font(BTFont.mono(11)).tracking(1.6).foregroundStyle(theme.warn)
            Text(target == .host ? "Clustering reloads your model." : "Lending RAM reloads the model on the host.")
                .font(BTFont.body(22, .semibold)).tracking(-0.3).foregroundStyle(theme.ink).padding(.top, 10)
            VStack(alignment: .leading, spacing: 14) {
                point("~10-Second Reload", "llama.cpp locks tensor splits at model-load time. Joining or leaving reloads the active model.")
                point("Stay Connected Until You Uncluster", "Closing the lid, sleeping, or leaving Wi-Fi mid-session drops the peer and pauses inference until reload.")
                point("Zero Guest Disk Writes & Hard OS Reserve", "Zero model files are copied to guest storage. macOS reserve RAM stays protected.")
                if hasWifiPeer { point("Wi-Fi Is Slower", "A selected device is on Wi-Fi, which is slower than a wired Ethernet or Thunderbolt connection.") }
            }
            .padding(.top, 20)
            HStack(spacing: 12) {
                Button("Cancel") { cluster.cancelCommitment(); dismiss() }.buttonStyle(.btSecondary)
                Button("Lock In & Cluster") { Task { await cluster.confirmCommitment(contextSize: 16384, modelGiB: 8); dismiss() } }.buttonStyle(.btPrimary)
            }
            .padding(.top, 24)
        }
        .padding(28)
        .frame(width: 460)
        .background(theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).stroke(theme.warnLine, lineWidth: 2))
    }

    private func point(_ title: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(BTFont.body(14, .semibold)).foregroundStyle(theme.ink)
            Text(body).btBody(12.5, 1.6, theme.muted)
        }
    }
}

/// Pinned near the top of every Camp page while a cluster session is active, a peer just returned, an
/// unexpected disconnect happened, or Local Network access was denied.
struct ClusterLockBanner: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var cluster: ClusterViewModel
    @Environment(\.btTheme) private var theme

    init(model: AppModel) {
        self.model = model
        _cluster = ObservedObject(wrappedValue: model.cluster)
    }

    var body: some View {
        VStack(spacing: 8) {
            if cluster.snapshot.role == .host {
                let count = cluster.snapshot.activePeers.count
                row(kind: .ok, text: String(format: "\u{25CF} CLUSTER LOCKED  |  %d node%@  \u{00B7}  %.1f GB Pool", count, count == 1 ? "" : "s", cluster.totalPoolGiB),
                    action: "Uncluster & Reload") { Task { await cluster.stopHosting() } }
            }
            if cluster.snapshot.role == .guest {
                row(kind: .ok, text: String(format: "\u{25CF} LENDING %.1f GB  |  %.1f GB Free on This Mac  \u{00B7}  Do not close lid", cluster.snapshot.guestLendGiB, cluster.snapshot.guestFreeGiB),
                    action: "Stop Lending & Reclaim RAM") { Task { await cluster.stopLending() } }
            }
            if let text = cluster.snapshot.disconnectedPeerNotice {
                row(kind: .warn, text: text, action: "Reload on Remaining Devices") { Task { await cluster.reloadOnRemainingDevices(contextSize: 16384, modelGiB: 8) } }
            }
            if let peer = cluster.snapshot.returningPeerNotice {
                row(kind: .notice, text: "\(peer.name) (+\(peer.safeLendMB / 1024) GB) is back \u{2014} Rebalance & Reload (~10s)",
                    action: "Rebalance & Reload") { Task { await cluster.reloadOnRemainingDevices(contextSize: 16384, modelGiB: 8) } }
            }
            if cluster.snapshot.localNetworkDenied {
                row(kind: .warn, text: "Black Team cannot see your local network, so Instant Cluster cannot find other Macs.", action: "Open Local Network Settings") {
                    cluster.openLocalNetworkSettings()
                }
            }
        }
        .padding(.bottom, cluster.snapshot.role == .off && cluster.snapshot.disconnectedPeerNotice == nil && cluster.snapshot.returningPeerNotice == nil && !cluster.snapshot.localNetworkDenied ? 0 : 14)
    }

    private func row(kind: BTBanner.Kind, text: String, action: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Text(text).font(BTFont.mono(11)).tracking(0.2).foregroundStyle(theme.ink).frame(maxWidth: .infinity, alignment: .leading)
            Button(action, action: run).buttonStyle(.btSecondary)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(fill(kind)))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(line(kind), lineWidth: 1))
    }

    private func fill(_ kind: BTBanner.Kind) -> Color {
        switch kind { case .warn: return theme.warnBg; case .ok: return theme.okBg; default: return theme.surface2 }
    }
    private func line(_ kind: BTBanner.Kind) -> Color {
        switch kind { case .warn: return theme.warnLine; case .ok: return theme.okLine; default: return theme.line2 }
    }
}
