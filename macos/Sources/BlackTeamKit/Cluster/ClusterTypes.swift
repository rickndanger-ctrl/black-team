import Foundation

public struct ClusterNodeIdentity: Codable, Equatable, Sendable {
    public var nodeId: String
    public init(nodeId: String = UUID().uuidString) { self.nodeId = nodeId }
}

public struct ClusterPeer: Codable, Equatable, Sendable {
    public enum LinkType: String, Codable, Sendable { case ethernet = "eth", thunderbolt = "tb", wifi }
    public enum State: String, Codable, Sendable { case ready, lending, paused }
    public var nodeId: String, name: String, chip: String
    public var totalMB: Int, safeLendMB: Int
    public var linkType: LinkType
    public var clusterId: String
    public var state: State
    public var host: String
    public var tlsPort: Int
    public init(nodeId: String, name: String, chip: String, totalMB: Int, safeLendMB: Int, linkType: LinkType, clusterId: String, state: State, host: String, tlsPort: Int) {
        self.nodeId = nodeId; self.name = name; self.chip = chip; self.totalMB = totalMB; self.safeLendMB = safeLendMB
        self.linkType = linkType; self.clusterId = clusterId; self.state = state; self.host = host; self.tlsPort = tlsPort
    }
}

public struct ClusterLease: Codable, Equatable, Sendable {
    public var nodeId: String, clusterId: String
    public var leasedBytes: Int
    public init(nodeId: String, clusterId: String, leasedBytes: Int) { self.nodeId = nodeId; self.clusterId = clusterId; self.leasedBytes = leasedBytes }
}

/// A DNS-SD TXT record is a series of length-prefixed UTF-8 key=value strings.
public enum ClusterTXT {
    public static func encode(_ peer: ClusterPeer) throws -> Data {
        let fields = ["v=1", "id=\(peer.nodeId)", "name=\(peer.name)", "chip=\(peer.chip)", "tot=\(peer.totalMB)", "lend=\(peer.safeLendMB)", "link=\(peer.linkType.rawValue)", "cid=\(peer.clusterId)", "st=\(peer.state.rawValue)", "port=\(peer.tlsPort)"]
        var record = Data()
        for field in fields {
            let bytes = Array(field.utf8)
            guard bytes.count <= 255, !bytes.contains(0) else { throw BlackTeamError("Invalid cluster TXT field.") }
            record.append(UInt8(bytes.count)); record.append(contentsOf: bytes)
        }
        guard record.count <= 255, decode(record, host: peer.host) != nil else { throw BlackTeamError("Invalid or oversized cluster TXT record.") }
        return record
    }
    public static func decode(_ record: Data, host: String) -> ClusterPeer? {
        guard record.count <= 255 else { return nil }
        let bytes = Array(record); var index = 0; var fields: [String: String] = [:]
        let keys = Set(["v", "id", "name", "chip", "tot", "lend", "link", "cid", "st", "port"])
        while index < bytes.count {
            let length = Int(bytes[index]); index += 1
            guard length > 0, index + length <= bytes.count, let field = String(bytes: bytes[index..<index+length], encoding: .utf8), !field.contains("\0"), let equal = field.firstIndex(of: "=") else { return nil }
            let key = String(field[..<equal]), value = String(field[field.index(after: equal)...])
            guard keys.contains(key), fields[key] == nil else { return nil }
            fields[key] = value; index += length
        }
        guard fields.count == keys.count, fields["v"] == "1", let id = fields["id"], !id.isEmpty,
              let name = fields["name"], !name.isEmpty, let chip = fields["chip"], !chip.isEmpty,
              let total = fields["tot"].flatMap(Int.init), total > 0,
              let lend = fields["lend"].flatMap(Int.init), lend >= 0, lend <= total,
              let link = fields["link"].flatMap(ClusterPeer.LinkType.init(rawValue:)),
              let cid = fields["cid"], let state = fields["st"].flatMap(ClusterPeer.State.init(rawValue:)),
              let port = fields["port"].flatMap(Int.init), (1...65535).contains(port) else { return nil }
        return ClusterPeer(nodeId: id, name: name, chip: chip, totalMB: total, safeLendMB: lend, linkType: link, clusterId: cid, state: state, host: host, tlsPort: port)
    }
}

/// Numeric IPv4 only: do not allow a hostname to resolve to a public address later.
public func isPrivateClusterAddress(_ host: String) -> Bool {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    let numbers = parts.compactMap { part -> Int? in
        guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }), (part.count == 1 || part.first != "0"), let n = Int(part), n <= 255 else { return nil }; return n
    }
    guard numbers.count == 4 else { return false }
    let a = numbers[0], b = numbers[1]
    return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
}
