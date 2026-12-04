import Foundation

public struct ClusterLaunchPlan: Codable, Equatable, Sendable {
    public var rpcTargets: [String], tensorSplit: [Int]
    public var totalPoolGiB: Double, perNodeAllocatedGiB: [Double]
    public var warnings: [String]
    public init(rpcTargets: [String], tensorSplit: [Int], totalPoolGiB: Double, perNodeAllocatedGiB: [Double], warnings: [String] = []) {
        self.rpcTargets = rpcTargets; self.tensorSplit = tensorSplit; self.totalPoolGiB = totalPoolGiB; self.perNodeAllocatedGiB = perNodeAllocatedGiB; self.warnings = warnings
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

public enum TensorSplitPlanner {
    /// Targets must be local proxy endpoints in the same order as guests.
    public static func plan(hostSafeGiB: Double, guests: [ClusterPeer], rpcTargets: [String], contextSize: Int, modelGiB: Double, lazyQwen4: Bool = false) throws -> ClusterLaunchPlan {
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
        // Integer weights are rounded downward for guests; the host receives the remainder.
        // Reject a plan if rounding would exceed the host budget, rather than oversubscribe.
        let weights = caps.dropLast().map { Int(floor($0 / pool * 100)) }
        let split = weights + [100 - weights.reduce(0, +)]
        let allocations = split.map { Double($0) / 100 * requiredGiB }
        guard zip(allocations, caps).allSatisfy({ $0 <= $1 + 1e-9 }) else { throw BlackTeamError("Cluster split cannot fit safely at integer precision.") }
        return ClusterLaunchPlan(rpcTargets: rpcTargets, tensorSplit: split, totalPoolGiB: pool, perNodeAllocatedGiB: allocations,
                                 warnings: guests.contains(where: { $0.linkType == .wifi }) ? ["Wi-Fi may be slower than a wired connection."] : [])
    }
}
