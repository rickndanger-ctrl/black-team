import Foundation

/// What a lending Mac tells the host about its own memory: the same numbers its watchdog uses (`GuestMemoryWatchdog`,
/// `SafeLendCalculator`), measured on that Mac.
public struct GuestMemoryReport: Equatable, Sendable {
    public var totalBytes: Int
    public var availableBytes: Int
    /// The resident size of the RPC worker.
    public var rpcServerRSS: Int
    /// What the guest agreed to lend.
    public var leasedBytes: Int
    public init(totalBytes: Int, availableBytes: Int, rpcServerRSS: Int, leasedBytes: Int) {
        self.totalBytes = totalBytes; self.availableBytes = availableBytes; self.rpcServerRSS = rpcServerRSS; self.leasedBytes = leasedBytes
    }
}

/// Why a guest's memory could not be read.
public enum GuestMemoryReadError: Error, Equatable, Sendable {
    /// No paired control channel is open to that guest.
    case notConnected
    /// The guest did not answer in time: an older version that does not know the request, asleep, or slow.
    case timedOut
    /// The guest closed the connection without answering: an older version that does not know the request, or one that does not share it.
    case refused

    public var reason: String {
        switch self {
        case .notConnected: return "it is not connected"
        case .timedOut: return "it did not answer"
        case .refused: return "it does not report its memory (an older version)"
        }
    }
}

/// Messages carried in sealed frames on the memory channel (`clusterMemoryChannel`), after the pairing handshake. Small JSON objects;
/// the same shape is spoken by the Linux guest (scripts/cluster-guest-transport.cjs).
enum ClusterControlMessage: Equatable {
    case memoryRequest(id: UInt64)
    case memoryReport(id: UInt64, GuestMemoryReport)

    private struct Wire: Codable {
        var bt: String
        var id: UInt64
        var total: Int?, available: Int?, rss: Int?, leased: Int?
    }

    func encoded() -> Data {
        let wire: Wire
        switch self {
        case .memoryRequest(let id): wire = Wire(bt: "mem?", id: id)
        case .memoryReport(let id, let report):
            wire = Wire(bt: "mem", id: id, total: report.totalBytes, available: report.availableBytes, rss: report.rpcServerRSS, leased: report.leasedBytes)
        }
        return (try? JSONEncoder().encode(wire)) ?? Data()
    }

    /// Nil for anything that is not a message this version knows (an empty heartbeat, another version's message, junk).
    static func parse(_ data: Data) -> ClusterControlMessage? {
        guard !data.isEmpty, data.count <= 4096, let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return nil }
        switch wire.bt {
        case "mem?": return .memoryRequest(id: wire.id)
        case "mem":
            guard let total = wire.total, let available = wire.available, let rss = wire.rss, let leased = wire.leased,
                  total > 0, available >= 0, rss >= 0, leased >= 0 else { return nil }
            return .memoryReport(id: wire.id, GuestMemoryReport(totalBytes: total, availableBytes: available, rpcServerRSS: rss, leasedBytes: leased))
        default: return nil
        }
    }
}
