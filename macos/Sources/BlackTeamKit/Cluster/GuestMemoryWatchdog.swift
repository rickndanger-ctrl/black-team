import Foundation

public enum GuestMemoryHealth: Codable, Equatable, Sendable { case normal, warning(String), critical(String) }
public struct GuestMemoryWatchdog: Sendable {
    public var memory: @Sendable () -> (availableBytes: Int, rpcServerRSS: Int)
    public var clock: @Sendable () -> TimeInterval
    public var onEmergencyReclaim: @Sendable () -> Void
    public init(memory: @escaping @Sendable () -> (availableBytes: Int, rpcServerRSS: Int), clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }, onEmergencyReclaim: @escaping @Sendable () -> Void) {
        self.memory = memory; self.clock = clock; self.onEmergencyReclaim = onEmergencyReclaim
    }
    public func evaluate(reserveFloor: Int, leasedBytes: Int) -> GuestMemoryHealth {
        let sample = memory(), mib = 1024 * 1024
        if sample.availableBytes < 1024 * mib { onEmergencyReclaim(); return .critical("Available memory below 1 GiB") }
        if sample.rpcServerRSS > leasedBytes + 512 * mib { onEmergencyReclaim(); return .critical("RPC memory exceeds lease by 512 MiB") }
        if sample.availableBytes < reserveFloor - 512 * mib { return .warning("Available memory below reserve") }
        if sample.rpcServerRSS > leasedBytes + 256 * mib { return .warning("RPC memory exceeds lease by 256 MiB") }
        return .normal
    }
}
