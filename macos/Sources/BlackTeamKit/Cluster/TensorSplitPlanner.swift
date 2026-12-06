import Foundation

public struct ClusterLaunchPlan: Codable, Equatable, Sendable {
    public var rpcTargets: [String], tensorSplit: [Int]
    public var totalPoolGiB: Double, perNodeAllocatedGiB: [Double]
    public var warnings: [String]
    public init(rpcTargets: [String], tensorSplit: [Int], totalPoolGiB: Double, perNodeAllocatedGiB: [Double], warnings: [String] = []) {
        self.rpcTargets = rpcTargets; self.tensorSplit = tensorSplit; self.totalPoolGiB = totalPoolGiB; self.perNodeAllocatedGiB = perNodeAllocatedGiB; self.warnings = warnings
    }
    /// Positions (in `rpcTargets` order) of the guests that hold part of the model. A guest on 0% adds nothing right now.
    public var participatingGuestIndices: [Int] {
        rpcTargets.indices.filter { $0 < tensorSplit.count && tensorSplit[$0] > 0 }
    }
    /// Positions of guests left on 0%.
    public var idleGuestIndices: [Int] {
        rpcTargets.indices.filter { !participatingGuestIndices.contains($0) }
    }
}
public struct ClusterModelBudget: Sendable {
    public let weightsGiB: Double
    public let lazyQwen4: Bool

    public init(_ model: PublicModelConfig) throws {
        guard model.source == "gguf", !model.file.isEmpty else {
            throw BlackTeamError("Choose a local GGUF model in Models before hosting an Instant Cluster.")
        }
        let size = try clusterGGUFSize(model.file)
        weightsGiB = Double(size.fileBytes - size.lazyEmbeddingBytes) / 1_073_741_824
        lazyQwen4 = size.lazyEmbeddingBytes > 0
    }
}

/// How the model is shared out. `proportional` gives every machine a share in line with the memory it offers.
/// `fastFirst` fills the host and the GPU guests first and gives CPU-only guests just what is left over, so a
/// large CPU guest adds room without taking work from faster machines.
public enum ClusterFillOrder: String, Codable, Sendable { case proportional, fastFirst }

/// The host's saved choice of how to share the model out. "Fill fast machines first" is on unless the person turned it off.
public enum ClusterFillPreference {
    public static let key = "cluster.fillFastMachinesFirst"
    /// Unset (a new install) is on; an explicit choice, true or false, is kept.
    public static func fastFirst(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) == nil ? true : defaults.bool(forKey: key)
    }
}

extension ClusterLaunchPlan {
    /// One plain sentence per guest the plan leaves on 0%, in `guests` order, so nothing is lent silently.
    public func idleGuestNotices(guests: [ClusterPeer]) -> [String] {
        idleGuestIndices.compactMap { $0 < guests.count ? "\(guests[$0].name) adds nothing right now: this model fits on the other machines, so its share is 0%." : nil }
    }
}

extension ClusterPeer {
    /// A guest that computes on its processor alone. The Linux guest advertises its chip as "Linux x86-64 CPU";
    /// Apple silicon advertises its chip name ("Apple M4") and runs its share on Metal.
    public var isCPUOnly: Bool { chip.range(of: "CPU", options: .caseInsensitive) != nil }
}

public enum TensorSplitPlanner {
    /// Targets must be local proxy endpoints in the same order as guests.
    public static func plan(hostSafeGiB: Double, guests: [ClusterPeer], rpcTargets: [String], contextSize: Int, modelGiB: Double, lazyQwen4: Bool = false,
                            fillOrder: ClusterFillOrder = .proportional) throws -> ClusterLaunchPlan {
        guard hostSafeGiB.isFinite, modelGiB.isFinite, hostSafeGiB > 0, modelGiB > 0, contextSize >= 0, guests.count == rpcTargets.count,
              rpcTargets.allSatisfy({ $0.hasPrefix("127.0.0.1:") && Int($0.dropFirst(10)).map({ (1...65535).contains($0) }) == true }) else { throw BlackTeamError("Invalid cluster plan.") }
        let contextGiB = lazyQwen4 ? Double(contextSize) / 65_536 * 1.25 : Double(contextSize) / 16_384 * 1.4
        let hostBudget = max(0, hostSafeGiB - 1.5 - (lazyQwen4 ? 0 : contextGiB))
        // With Qwen4's q8 cache, llama-fit-params projects about 0.90 GiB of context at 65,536.
        // The cache follows its layers across Macs. Allow extra context and a compute margin on each guest.
        let caps = guests.map { max(0, Double($0.safeLendMB) / 1024 * 0.9 - (lazyQwen4 ? 0.5 : 0)) } + [hostBudget]
        let requiredGiB = modelGiB + (lazyQwen4 ? contextGiB : 0)
        let pool = caps.reduce(0, +)
        guard pool >= requiredGiB else { throw BlackTeamError("Insufficient cluster memory after host headroom and guest safety margins.") }
        let wifiWarning = guests.contains(where: { $0.linkType == .wifi }) ? ["Wi-Fi may be slower than a wired connection."] : []
        if fillOrder == .fastFirst, guests.contains(where: \.isCPUOnly) {
            let slow = guests.map(\.isCPUOnly) + [false]
            let fastPool = zip(caps, slow).reduce(0.0) { $0 + ($1.1 ? 0 : $1.0) }
            let slowPool = pool - fastPool
            // Fast machines stop 3% short of full so whole-percent rounding cannot overfill one; CPU guests carry the rest.
            let overflow = min(slowPool, max(0, requiredGiB - fastPool * 0.97))
            let fastShare = requiredGiB - overflow
            let targets = zip(caps, slow).map { cap, isSlow in
                isSlow ? (slowPool > 0 ? cap / slowPool * overflow : 0) : (fastPool > 0 ? cap / fastPool * fastShare : 0)
            }
            var split = targets.map { Int(floor($0 / requiredGiB * 100)) }
            // Hand out the points lost to rounding one at a time: to a fast machine with room, else to a CPU guest with room.
            for _ in 0..<(100 - split.reduce(0, +)) {
                let room = split.indices.map { caps[$0] - Double(split[$0] + 1) / 100 * requiredGiB }
                let fits = split.indices.filter { room[$0] >= -1e-9 }
                guard let pick = fits.filter({ !slow[$0] }).max(by: { room[$0] < room[$1] }) ?? fits.max(by: { room[$0] < room[$1] }) else {
                    throw BlackTeamError("Cluster split cannot fit safely at integer precision.")
                }
                split[pick] += 1
            }
            let allocations = split.map { Double($0) / 100 * requiredGiB }
            guard zip(allocations, caps).allSatisfy({ $0 <= $1 + 1e-9 }) else { throw BlackTeamError("Cluster split cannot fit safely at integer precision.") }
            return ClusterLaunchPlan(rpcTargets: rpcTargets, tensorSplit: split, totalPoolGiB: pool, perNodeAllocatedGiB: allocations, warnings: wifiWarning)
        }
        // Integer weights are rounded downward for guests; the host receives the remainder.
        // Reject a plan if rounding would exceed the host budget, rather than oversubscribe.
        let weights = caps.dropLast().map { Int(floor($0 / pool * 100)) }
        let split = weights + [100 - weights.reduce(0, +)]
        let allocations = split.map { Double($0) / 100 * requiredGiB }
        guard zip(allocations, caps).allSatisfy({ $0 <= $1 + 1e-9 }) else { throw BlackTeamError("Cluster split cannot fit safely at integer precision.") }
        return ClusterLaunchPlan(rpcTargets: rpcTargets, tensorSplit: split, totalPoolGiB: pool, perNodeAllocatedGiB: allocations,
                                 warnings: wifiWarning)
    }
}
