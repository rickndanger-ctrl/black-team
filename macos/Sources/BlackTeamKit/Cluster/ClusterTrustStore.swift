import Foundation

public struct TrustedClusterPeer: Codable, Equatable, Sendable {
    public var nodeId: String, fingerprint: String, clusterId: String
    /// The 32-byte tunnel secret generated during pairing, base64-encoded. Optional for backward
    /// compatibility with peers pinned before the tunnel existed.
    public var sharedSecretBase64: String?
    public init(nodeId: String, fingerprint: String, clusterId: String, sharedSecretBase64: String? = nil) {
        self.nodeId = nodeId; self.fingerprint = fingerprint; self.clusterId = clusterId; self.sharedSecretBase64 = sharedSecretBase64
    }
    public var sharedSecret: Data? { sharedSecretBase64.flatMap { Data(base64Encoded: $0) } }
}
private struct ClusterTrustData: Codable {
    var identity: ClusterNodeIdentity = ClusterNodeIdentity()
    var peers: [TrustedClusterPeer] = []
    var autoRecluster: [String: Bool] = [:]
}
/// Local pins and preferences. Pairing codes are ephemeral and never written to disk.
public actor ClusterTrustStore {
    private let file: URL
    private let now: @Sendable () -> Date
    private var data: ClusterTrustData
    private var code: (value: String, expires: Date)?
    public init(dataDirectory: URL, now: @escaping @Sendable () -> Date = { Date() }) throws {
        self.now = now
        let folder = dataDirectory.appendingPathComponent("cluster", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        file = folder.appendingPathComponent("trusted_peers.json")
        if FileManager.default.fileExists(atPath: file.path) { data = try JSONDecoder().decode(ClusterTrustData.self, from: Data(contentsOf: file)) }
        else { data = ClusterTrustData(); try Self.save(data, to: file) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    private static func save(_ value: ClusterTrustData, to file: URL) throws {
        let bytes = try JSONEncoder().encode(value)
        let temporary = file.deletingLastPathComponent().appendingPathComponent(".trust-" + UUID().uuidString)
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw BlackTeamError("Could not create private cluster trust file.") }
        defer { try? FileManager.default.removeItem(at: temporary) }
        let handle = try FileHandle(forWritingTo: temporary)
        do { try handle.write(contentsOf: bytes); try handle.close() }
        catch { try? handle.close(); throw error }
        guard rename(temporary.path, file.path) == 0 else { throw BlackTeamError("Could not save cluster trust file.") }
    }
    public func identity() -> ClusterNodeIdentity { data.identity }
    public func generatePairingCode() -> String {
        let value = String(format: "%06d", Int.random(in: 0...999999)); code = (value, now().addingTimeInterval(120)); return value
    }
    public func verifyPairingCode(_ candidate: String) -> Bool {
        guard let current = code, now() < current.expires else { code = nil; return false }
        let input = Array(candidate.utf8), expected = Array(current.value.utf8)
        var difference = input.count ^ expected.count
        for i in 0..<6 { difference |= Int((i < input.count ? input[i] : 0) ^ expected[i]) }
        if difference == 0 { code = nil; return true }; return false
    }
    public func isTrusted(nodeId: String, fingerprint: String) -> Bool { data.peers.contains { $0.nodeId == nodeId && $0.fingerprint == fingerprint } }
    public func trustedNodeIds() -> [String] { data.peers.map(\.nodeId) }
    /// The tunnel secret pinned for a trusted peer, or nil when the peer is unknown or has none.
    public func sharedSecret(nodeId: String) -> Data? { data.peers.first { $0.nodeId == nodeId }?.sharedSecret }
    public func add(_ peer: TrustedClusterPeer) throws {
        guard !peer.nodeId.isEmpty, !peer.fingerprint.isEmpty, !peer.clusterId.isEmpty else { throw BlackTeamError("Invalid peer identity.") }
        var next = data; next.peers.removeAll { $0.nodeId == peer.nodeId }; next.peers.append(peer); try Self.save(next, to: file); data = next
    }
    public func revoke(nodeId: String) throws { var next = data; next.peers.removeAll { $0.nodeId == nodeId }; try Self.save(next, to: file); data = next }
    public func setAutoRecluster(_ enabled: Bool, clusterId: String) throws { var next = data; next.autoRecluster[clusterId] = enabled; try Self.save(next, to: file); data = next }
    public func autoRecluster(clusterId: String) -> Bool { data.autoRecluster[clusterId] ?? false }
}
