import SwiftUI
import Darwin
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
        WorkCard(label: "INSTANT CLUSTER", title: "How Instant Cluster works") {
            CardText("Combine the safe, unused memory on every Black Team Mac on this network into one pool, so a model too big for any one of them fits across all of them.")
            liveStatusBanner.padding(.top, 14)
            if cluster.snapshot.role != .guest && !(cluster.snapshot.role == .off && mode == .guest) {
                poolBar.padding(.top, 16)
            }
            if let notice = cluster.error { BTBanner(kind: .error, message: notice) { cluster.error = nil }.padding(.top, 14) }
            if let okNotice = cluster.notice { BTBanner(kind: .ok, message: okNotice) { cluster.notice = nil }.padding(.top, 10) }
            Divider().overlay(theme.line).padding(.vertical, 18)
            roleControls
        }
        .sheet(item: Binding(get: { cluster.commitmentTarget.map { IdentifiedTarget(value: $0) } }, set: { cluster.commitmentTarget = $0?.value })) { wrapped in
            ClusterCommitmentSheet(model: model, target: wrapped.value)
        }
    }

    // MARK: Live status & quick disconnect

    private var liveStatusBanner: some View {
        let isGuest = cluster.snapshot.role == .guest
        let isHost = cluster.snapshot.role == .host
        let isActive = isGuest || isHost
        let isStarting = cluster.busy || (isHost && model.status?.runtime.state == "starting")
        let dotColor = isActive ? theme.accent : theme.faint
        let titleText: String = {
            if isGuest { return String(format: "CONNECTED \u{00B7} Lending %.1f GB to Host", cluster.lendGiB) }
            if isHost {
                let n = cluster.snapshot.activePeers.count
                if isStarting { return "STARTING CLUSTER \u{00B7} Pooling \(n) Mac\(n == 1 ? "" : "s")\u{2026}" }
                return "CLUSTER LIVE \u{00B7} Pooling \(n) Mac\(n == 1 ? "" : "s")"
            }
            if isStarting { return "STARTING CLUSTER\u{2026}" }
            return "DISCONNECTED \u{00B7} Standalone Mode"
        }()
        let subtitleText: String = {
            if isGuest { return "Safe to unplug or take this Mac away after clicking Disconnect." }
            if isHost && isStarting { return "Loading weights across your paired Macs into shared memory." }
            if isHost { return "Combined memory is active across your paired Macs." }
            return "Trusted pairings stay saved. Pick a mode below when you want to connect."
        }()
        return HStack(spacing: 12) {
            if isStarting {
                WarmPulsingDot(size: 8)
            } else {
                Circle().fill(dotColor).frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                if isStarting {
                    WarmWaveText(text: titleText, font: BTFont.mono(11, .semibold))
                } else {
                    Text(titleText).font(BTFont.mono(11, .semibold)).foregroundStyle(isActive ? theme.ink : theme.ink2)
                }
                Text(subtitleText).btBody(11, 1.4, theme.muted)
            }
            Spacer(minLength: 8)
            if isGuest {
                Button("Disconnect & Reclaim RAM") { Task { await cluster.stopLending() } }
                    .buttonStyle(.btDanger)
                    .disabled(cluster.busy)
            } else if isHost {
                Button("Disconnect Cluster") { Task { await cluster.stopHosting() } }
                    .buttonStyle(.btDanger)
                    .disabled(cluster.busy)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 9).fill(theme.field))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(isActive ? theme.accent.opacity(0.45) : theme.line, lineWidth: 1))
    }

    // MARK: Pool bar

    private var poolBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("COMBINED POOL").btEyebrow(theme)
                Spacer()
            }
            VStack(alignment: .leading, spacing: 12) {
                Text("\(cluster.totalPoolGiB, specifier: "%.1f") GB").font(BTFont.mono(20, .semibold)).foregroundStyle(theme.ink)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 5).fill(theme.bg)
                        HStack(spacing: 2) {
                            segment(width: geo.size.width, fraction: cluster.localHostBudgetGiB / max(cluster.totalPoolGiB, 0.01), color: theme.accent)
                            ForEach(cluster.snapshot.activePeers, id: \.nodeId) { peer in
                                segment(width: geo.size.width, fraction: (Double(peer.safeLendMB) / 1024) / max(cluster.totalPoolGiB, 0.01), color: theme.ok)
                            }
                        }
                    }
                }
                .frame(height: 10)
                HStack(spacing: 14) {
                    legend(color: theme.accent, text: String(format: "This Mac \u{00B7} %.1f GB host budget", cluster.localHostBudgetGiB))
                    ForEach(cluster.snapshot.activePeers, id: \.nodeId) { peer in
                        legend(color: theme.ok, text: String(format: "%@ \u{00B7} %.1f GB", peer.name, Double(peer.safeLendMB) / 1024.0))
                    }
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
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

    /// Discovered peers minus the Host's own temporary pairing beacon(s) — never a lendable device.
    private var lendablePeers: [ClusterPeer] { cluster.snapshot.discoveredPeers.filter { !isPairingBeacon($0) } }

    /// The other Mac's pairing beacon, when this Mac is browsing as a Guest looking to pair in.
    private var pairingBeacon: ClusterPeer? { cluster.snapshot.discoveredPeers.first(where: isPairingBeacon) }

    // MARK: Role controls

    @ViewBuilder private var roleControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            if cluster.snapshot.role == .off {
                BTSegmented(options: Mode.allCases.map { ($0, $0.rawValue) }, selection: $mode)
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
            Text("1. PAIR ONCE").btEyebrow(theme)
            HStack(spacing: 10) {
                Button("Introduce Device") { Task { await cluster.generatePairingCode() } }.buttonStyle(.btSecondary)
                if let code = cluster.snapshot.pairingCode {
                    Text(code).font(BTFont.mono(16, .semibold)).tracking(2).foregroundStyle(theme.accent)
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: Theme.radius).stroke(theme.line2, lineWidth: 1))
                }
                Spacer()
            }
            if cluster.snapshot.pairingCode != nil {
                CardText("On the Guest Mac, switch to Lend RAM (Guest), type this code, and click Introduce to Cluster.", small: true)
            }
            Text("2. LOCK IN").btEyebrow(theme).padding(.top, 4)
            Text("NEARBY DEVICES").btEyebrow(theme)
            if lendablePeers.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 15, weight: .medium)).foregroundStyle(theme.faint)
                    Text("No other Black Team Mac was found on this network yet.").btBody(11.5, 1.5, theme.muted)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
            } else {
                ForEach(lendablePeers, id: \.nodeId) { peer in peerRow(peer) }
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Fill fast machines first", isOn: $cluster.fastFirstToggle).toggleStyle(.switch)
                CardText("This Mac and other Macs take all they can hold. A CPU-only computer, such as a Linux laptop, gets only what is left over. Applies the next time you cluster or reload.", small: true)
            }
            HStack(spacing: 10) {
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
        let active = cluster.snapshot.activePeers.contains(where: { $0.nodeId == peer.nodeId })
        let hosting = cluster.snapshot.role == .host
        return Button {
            if selected { cluster.selectedPeerIds.remove(peer.nodeId) }
            else { cluster.selectedPeerIds.insert(peer.nodeId) }
        } label: {
            HStack(spacing: 12) {
                BTCheckMark(on: selected || active)
                VStack(alignment: .leading, spacing: 2) {
                    Text(peer.name).font(BTFont.body(13, .medium)).foregroundStyle(theme.ink)
                    Text("\(peer.chip) \u{00B7} \(peer.safeLendMB / 1024) GB safe to lend").font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
                }
                Spacer()
                BTStatusPill(text: linkLabel(peer.linkType), kind: .neutral, compact: true)
                if active { BTStatusPill(text: "CONNECTED", kind: .ok, compact: true) }
                else if trusted { BTStatusPill(text: "TRUSTED", kind: .ok, compact: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(cluster.busy || hosting)
        .accessibilityLabel(hosting ? peer.name : "\(selected ? "Deselect" : "Select") \(peer.name)")
        .accessibilityValue(active ? "Connected" : trusted ? "Trusted" : "")
        .accessibilityAddTraits(selected || active ? .isSelected : [])
    }

    private func linkLabel(_ link: ClusterPeer.LinkType) -> String {
        switch link { case .ethernet: return "ETH"; case .thunderbolt: return "TB"; case .wifi: return "WI-FI" }
    }

    private var guestControls: some View {
        let paired = !cluster.snapshot.trustedNodeIds.isEmpty
        return VStack(alignment: .leading, spacing: 14) {
            if paired {
                HStack(spacing: 6) {
                    Circle().fill(theme.accent).frame(width: 7, height: 7)
                    Text("Paired with \(cluster.snapshot.trustedNodeIds.count) trusted Mac\(cluster.snapshot.trustedNodeIds.count == 1 ? "" : "s")").font(BTFont.mono(11)).foregroundStyle(theme.ink2)
                }
                BTPlainDetails(title: "Pair another Host Mac") { pairingFields.padding(.top, 10) }
            } else {
                Text("1. PAIR ONCE").btEyebrow(theme)
                pairingFields
            }
            Text(paired ? "LEND MEMORY" : "2. LEND MEMORY").btEyebrow(theme).padding(.top, paired ? 0 : 4)
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Lend up to").font(BTFont.body(12.5)).foregroundStyle(theme.ink2)
                    Spacer()
                    Text("\(cluster.lendGiB, specifier: "%.1f") GB").font(BTFont.mono(13, .semibold)).foregroundStyle(theme.ink)
                }
                Slider(value: $cluster.lendGiB, in: 0.5...max(1.0, cluster.localSafeGiB), step: 0.5)
                zoneTicks
                zoneBadge.padding(.top, 2)
                Text(String(format: "%.1f GB strictly reserved for macOS.", Double(cluster.localLimits.reserveBytes) / 1_073_741_824.0)).font(BTFont.mono(10.5)).foregroundStyle(theme.muted)
            }
            Toggle("Auto-Recluster on Home Network", isOn: $cluster.autoReclusterToggle).toggleStyle(.switch)
            Toggle("Keep Mac awake while lending", isOn: $cluster.keepAwakeToggle).toggleStyle(.switch)
            HStack(spacing: 10) {
                Spacer()
                if cluster.snapshot.role == .guest {
                    Button("Stop Lending & Reclaim RAM") { Task { await cluster.stopLending() } }.buttonStyle(.btDanger)
                } else {
                    Button("Lock In & Lend") { cluster.beginGuestCommitment() }.buttonStyle(.btPrimary).disabled(cluster.lendGiB <= 0)
                }
            }
        }
    }

    private var pairingFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let beacon = pairingBeacon {
                CardText("Found \(beacon.name) ready to pair \u{2014} enter its 6-digit code", small: true)
            }
            HStack(spacing: 10) {
                BTTextField("6-digit code", text: $cluster.pairingEntry, mono: true, compactHeight: 32).frame(width: 140)
                Button("Introduce to Cluster") { Task { await cluster.introduceToCluster() } }.buttonStyle(.btSecondary)
                    .disabled(cluster.pairingEntry.count != 6 || cluster.busy)
                Spacer()
            }
        }
    }

    // MARK: Lend zone

    private enum LendZone {
        case safe, optimal, pushing

        var badgeText: String {
            switch self {
            case .safe: return "Safe & Smooth"
            case .optimal: return "Optimal Sweet Spot"
            case .pushing: return "Pushing It \u{2014} Faster, Might Slow Apps"
            }
        }

        var hint: String {
            switch self {
            case .safe: return "Plenty of breathing room. Your Mac stays completely smooth."
            case .optimal: return "Best balance of model speed and everyday stability."
            case .pushing: return "Gives the Host more memory, but close heavy browser tabs or apps may stutter."
            }
        }
    }

    /// How far up the safe-lend range the slider currently sits, 0 to 1.
    private var lendFraction: Double { cluster.localSafeGiB > 0 ? min(1, cluster.lendGiB / cluster.localSafeGiB) : 0 }

    private var lendZone: LendZone {
        if lendFraction <= 0.45 { return .safe }
        if lendFraction <= 0.75 { return .optimal }
        return .pushing
    }

    private func zoneColors(_ zone: LendZone) -> (ink: Color, bg: Color, line: Color) {
        switch zone {
        case .safe: return (theme.ink, theme.field, theme.line2)
        case .optimal: return (theme.accent, theme.field, theme.accent.opacity(0.45))
        case .pushing: return (theme.accent, theme.field, theme.line2)
        }
    }

    private var zoneBadge: some View {
        let colors = zoneColors(lendZone)
        return HStack(alignment: .top, spacing: 10) {
            Text(lendZone.badgeText).font(BTFont.mono(10)).tracking(0.4).lineLimit(1).fixedSize()
                .foregroundStyle(colors.ink)
                .padding(.horizontal, 10).frame(height: 22)
                .background(Capsule().fill(colors.bg))
                .overlay(Capsule().stroke(colors.line, lineWidth: 1))
            Text(lendZone.hint).btBody(11.5, 1.5, theme.muted)
        }
    }

    private var zoneTicks: some View {
        HStack {
            Text("SAFE").font(BTFont.mono(9)).tracking(0.6).foregroundStyle(theme.faint)
            Spacer()
            Text("OPTIMAL").font(BTFont.mono(9)).tracking(0.6).foregroundStyle(theme.faint)
            Spacer()
            Text("PUSHING IT").font(BTFont.mono(9)).tracking(0.6).foregroundStyle(theme.faint)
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
                point("1", "~10-Second Reload", "Joining or leaving the cluster reloads the model you're running on every Mac in it. It takes about 10 seconds.")
                point("2", "Stay Connected Until You Uncluster", "Closing the lid, sleeping, or leaving Wi-Fi mid-session drops the peer and pauses inference until reload.")
                point("3", "Zero Guest Disk Writes & Hard OS Reserve", "Zero model files are copied to guest storage. macOS reserve RAM stays protected.")
                if hasWifiPeer { point("4", "Wi-Fi Is Slower", "A selected device is on Wi-Fi, which is slower than a wired Ethernet or Thunderbolt connection.") }
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 8).fill(theme.field))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.line, lineWidth: 1))
            .padding(.top, 20)
            HStack(spacing: 12) {
                Button("Cancel") { cluster.cancelCommitment(); dismiss() }.buttonStyle(.btSecondary)
                Button("Lock In & Cluster") {
                    Task { await cluster.confirmCommitment(model: model.status?.config.model); dismiss() }
                }.buttonStyle(.btPrimary)
            }
            .padding(.top, 24)
        }
        .padding(28)
        .frame(width: 460)
        .background(theme.surface)
        .overlay(RoundedRectangle(cornerRadius: Theme.radiusLg).stroke(theme.warnLine, lineWidth: 2))
    }

    private func point(_ number: String, _ title: String, _ body: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(number).font(BTFont.mono(11, .semibold)).foregroundStyle(theme.onAccent)
                .frame(width: 20, height: 20)
                .background(Circle().fill(theme.accent))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(BTFont.body(14, .semibold)).foregroundStyle(theme.ink)
                Text(body).btBody(12.5, 1.6, theme.muted)
            }
        }
    }
}

/// Compact, zero-clutter cluster status strip tucked quietly inside the left sidebar when a cluster is live.
struct SidebarClusterRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var cluster: ClusterViewModel
    @Environment(\.btTheme) private var theme

    init(model: AppModel) {
        self.model = model
        _cluster = ObservedObject(wrappedValue: model.cluster)
    }

    var body: some View {
        let isHost = cluster.snapshot.role == .host
        let isGuest = cluster.snapshot.role == .guest
        let isStarting = cluster.busy || (isHost && model.status?.runtime.state == "starting")
        if isHost || isGuest {
            HStack(spacing: 8) {
                if isStarting {
                    WarmPulsingDot(size: 6)
                } else {
                    Circle().fill(theme.accent).frame(width: 6, height: 6)
                }
                Button { model.showCamp(.models) } label: {
                    if isStarting {
                        WarmWaveText(text: isHost ? "Starting \u{00B7} \(cluster.snapshot.activePeers.count + 1) Macs\u{2026}" : "Starting\u{2026}", font: BTFont.mono(10.5, .medium))
                            .lineLimit(1)
                    } else {
                        Text(isHost ? "Cluster \u{00B7} \(cluster.snapshot.activePeers.count + 1) Macs" : String(format: "Lending %.1f GB", cluster.lendGiB))
                            .font(BTFont.mono(10.5, .medium))
                            .foregroundStyle(theme.ink)
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.plain)
                Spacer(minLength: 4)
                Button("Stop") {
                    Task {
                        if isHost { await cluster.stopHosting() } else { await cluster.stopLending() }
                    }
                }
                .font(BTFont.mono(10))
                .foregroundStyle(theme.muted)
                .buttonStyle(.plain)
                .help(isHost ? "Disconnect cluster" : "Stop lending & reclaim RAM")
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 7).fill(theme.field))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(theme.line, lineWidth: 1))
        }
    }
}

/// Pinned near the top of every Camp page while a cluster session is active, a peer just returned, an
/// unexpected disconnect happened, or Local Network access was denied.
struct ClusterLockBanner: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var cluster: ClusterViewModel
    @Environment(\.btTheme) private var theme
    var showActiveRoleStatus: Bool = true

    /// Desktop Macs have no lid, so never tell them to close (or keep open) one.
    private static var isLaptopMac: Bool {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return false }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return false }
        return String(cString: buffer).hasPrefix("MacBook")
    }

    init(model: AppModel, showActiveRoleStatus: Bool = true) {
        self.model = model
        self.showActiveRoleStatus = showActiveRoleStatus
        _cluster = ObservedObject(wrappedValue: model.cluster)
    }

    private var hasRows: Bool {
        if cluster.snapshot.modelStoppedNotice != nil || cluster.snapshot.disconnectedPeerNotice != nil || cluster.snapshot.returningPeerNotice != nil || cluster.snapshot.localNetworkDenied { return true }
        return showActiveRoleStatus && (cluster.snapshot.role == .host || cluster.snapshot.role == .guest)
    }

    var body: some View {
        VStack(spacing: 8) {
            if showActiveRoleStatus {
                if cluster.snapshot.role == .host {
                    let count = cluster.snapshot.activePeers.count
                    activeClusterRow(text: String(format: "CLUSTER LOCKED  |  %d node%@  \u{00B7}  %.1f GB Pool", count, count == 1 ? "" : "s", cluster.totalPoolGiB),
                        action: "Uncluster & Reload") { Task { await cluster.stopHosting() } }
                }
                if cluster.snapshot.role == .guest {
                    activeClusterRow(text: String(format: "LENDING %.1f GB  |  %.1f GB Free on This Mac  \u{00B7}  \(Self.isLaptopMac ? "Do not close lid" : "Keep this Mac awake")", cluster.snapshot.guestLendGiB, cluster.snapshot.guestFreeGiB),
                        action: "Stop Lending & Reclaim RAM") { Task { await cluster.stopLending() } }
                }
                if let plan = cluster.snapshot.activePlan, cluster.snapshot.role == .host {
                    ForEach(plan.idleGuestNotices(guests: cluster.snapshot.activePeers), id: \.self) { text in row(kind: .notice, text: text, action: "") {} }
                }
            }
            if let text = cluster.snapshot.modelStoppedNotice {
                row(kind: .warn, text: text, action: "Reload on Remaining Devices") { Task { await cluster.reloadOnRemainingDevices(model: model.status?.config.model) } }
            }
            if let text = cluster.snapshot.disconnectedPeerNotice {
                row(kind: .warn, text: text, action: "Reload on Remaining Devices") { Task { await cluster.reloadOnRemainingDevices(model: model.status?.config.model) } }
            }
            if let peer = cluster.snapshot.returningPeerNotice {
                row(kind: .notice, text: "\(peer.name) (+\(peer.safeLendMB / 1024) GB) is back \u{2014} Rebalance & Reload (~10s)",
                    action: "Rebalance & Reload") { Task { await cluster.reloadOnRemainingDevices(model: model.status?.config.model) } }
            }
            if cluster.snapshot.localNetworkDenied {
                row(kind: .warn, text: "Black Team cannot see your local network, so Instant Cluster cannot find other Macs.", action: "Open Local Network Settings") {
                    cluster.openLocalNetworkSettings()
                }
            }
        }
        .padding(.bottom, hasRows ? 14 : 0)
    }

    /// Warm, brand-coloured pairing/status row \u{2014} not the cold green "OK" banner styling.
    private func activeClusterRow(text: String, action: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Text("\u{25CF}").font(BTFont.mono(11)).foregroundStyle(theme.accent)
                Text(text).font(BTFont.mono(11)).tracking(0.2).foregroundStyle(theme.ink)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if !action.isEmpty { Button(action, action: run).buttonStyle(.btSecondary) }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: Theme.radius).fill(theme.surface2))
        .overlay(RoundedRectangle(cornerRadius: Theme.radius).stroke(theme.accent.opacity(0.42), lineWidth: 1))
    }

    private func row(kind: BTBanner.Kind, text: String, action: String, _ run: @escaping () -> Void) -> some View {
        HStack(spacing: 14) {
            Text(text).font(BTFont.mono(11)).tracking(0.2).foregroundStyle(theme.ink).frame(maxWidth: .infinity, alignment: .leading)
            if !action.isEmpty { Button(action, action: run).buttonStyle(.btSecondary) }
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
