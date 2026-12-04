import Foundation

public struct ClusterLaunchPlan: Codable, Equatable, Sendable {
    public var rpcTargets: [String], tensorSplit: [Int]
    public var totalPoolGiB: Double, perNodeAllocatedGiB: [Double]
    public var warnings: [String]
    public init(rpcTargets: [String], tensorSplit: [Int], totalPoolGiB: Double, perNodeAllocatedGiB: [Double], warnings: [String] = []) {
        self.rpcTargets = rpcTargets; self.tensorSplit = tensorSplit; self.totalPoolGiB = totalPoolGiB; self.perNodeAllocatedGiB = perNodeAllocatedGiB; self.warnings = warnings
    }
}
public enum TensorSplitPlanner {
    /// Targets must be local proxy endpoints in the same order as guests.
    public static func plan(hostSafeGiB: Double, guests: [ClusterPeer], rpcTargets: [String], contextSize: Int, modelGiB: Double) throws -> ClusterLaunchPlan {
        guard hostSafeGiB.isFinite, modelGiB.isFinite, hostSafeGiB > 0, modelGiB > 0, contextSize >= 0, guests.count == rpcTargets.count,
              rpcTargets.allSatisfy({ $0.hasPrefix("127.0.0.1:") && Int($0.dropFirst(10)).map({ (1...65535).contains($0) }) == true }) else { throw BlackTeamError("Invalid cluster plan.") }
        let overhead = Double(contextSize) / 16384 * 1.4 + 1.5
        let hostBudget = max(0, hostSafeGiB - overhead)
        let caps = guests.map { Double(max(0, $0.safeLendMB)) / 1024 * 0.9 } + [hostBudget]
        let pool = caps.reduce(0, +)
        guard pool >= modelGiB else { throw BlackTeamError("Insufficient cluster memory after host headroom and guest safety margins.") }
        // Integer weights are rounded downward for guests; the host receives the remainder.
        // Reject a plan if rounding would exceed the host budget, rather than oversubscribe.
        let weights = caps.dropLast().map { Int(floor($0 / pool * 100)) }
        let split = weights + [100 - weights.reduce(0, +)]
        let allocations = split.map { Double($0) / 100 * modelGiB }
        guard zip(allocations, caps).allSatisfy({ $0 <= $1 + 1e-9 }) else { throw BlackTeamError("Cluster split cannot fit safely at integer precision.") }
        return ClusterLaunchPlan(rpcTargets: rpcTargets, tensorSplit: split, totalPoolGiB: pool, perNodeAllocatedGiB: allocations,
                                 warnings: guests.contains(where: { $0.linkType == .wifi }) ? ["Wi-Fi may be slower than a wired connection."] : [])
    }
}
