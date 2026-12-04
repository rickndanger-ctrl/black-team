import Foundation

public struct SafeLendLimits: Equatable, Sendable {
    public var reserveBytes: Int, defaultBytes: Int, maximumBytes: Int
}
public enum SafeLendCalculator {
    public static func calculate(totalBytes: Int, availableBytes: Int, studioMode: Bool = false) -> SafeLendLimits {
        let mib = 1024 * 1024, total = max(0, totalBytes), available = max(0, availableBytes)
        let reserve: Int, preferred: Int, cap: Int
        if total <= 8192 * mib { reserve = 4608 * mib; preferred = 2560 * mib; cap = 3276 * mib }
        else if total <= 16384 * mib { reserve = (studioMode ? 4096 : 5632) * mib; preferred = (studioMode ? 9216 : 7168) * mib; cap = 10752 * mib }
        else { reserve = 6144 * mib; preferred = Int(Double(max(0, available - reserve)) * 0.65); cap = Int(Double(total) * 0.75) }
        let maximum = min(cap, max(0, available - reserve))
        return SafeLendLimits(reserveBytes: reserve, defaultBytes: min(preferred, maximum), maximumBytes: maximum)
    }
}
