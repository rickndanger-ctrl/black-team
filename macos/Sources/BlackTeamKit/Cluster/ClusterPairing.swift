import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Live 6-digit LAN pairing: a short-lived, loopback-reachable TCP listener on the Host that trades a
// freshly generated 32-byte tunnel secret for proof the Guest typed the Host's pairing code. Framed as
// length-prefixed (4-byte big-endian) UTF-8 JSON; this only ever carries the pairing handshake, never
// model bytes.

public struct PairRequest: Codable, Sendable {
    public var code: String
    public var guestNodeId: String
    public var guestName: String
    public var guestFingerprint: String
    public init(code: String, guestNodeId: String, guestName: String, guestFingerprint: String) {
        self.code = code; self.guestNodeId = guestNodeId; self.guestName = guestName; self.guestFingerprint = guestFingerprint
    }
}

public struct PairResponse: Codable, Sendable {
    public var ok: Bool
    public var hostNodeId: String?
    public var hostName: String?
    public var hostFingerprint: String?
    public var clusterId: String?
    public var sharedSecretBase64: String?
    public init(ok: Bool, hostNodeId: String? = nil, hostName: String? = nil, hostFingerprint: String? = nil,
                clusterId: String? = nil, sharedSecretBase64: String? = nil) {
        self.ok = ok; self.hostNodeId = hostNodeId; self.hostName = hostName; self.hostFingerprint = hostFingerprint
        self.clusterId = clusterId; self.sharedSecretBase64 = sharedSecretBase64
    }
}

/// A discovered peer is the Host's temporary pairing beacon, not a lendable guest.
public func isPairingBeacon(_ peer: ClusterPeer) -> Bool { peer.clusterId == "PAIR" }

#if canImport(Network)
import Network

enum ClusterPairingError: Error { case rejected, malformed }

private func pairingSendRaw(_ connection: NWConnection, _ data: Data) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }
}

private func pairingReceiveExact(_ connection: NWConnection, count: Int) async throws -> Data {
    guard count > 0 else { return Data() }
    var buffer = Data()
    while buffer.count < count {
        let chunk: Data? = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: count - buffer.count) { data, _, complete, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else { continuation.resume(returning: complete ? nil : Data()) }
            }
        }
        guard let chunk else { throw ClusterPairingError.malformed }
        buffer.append(chunk)
    }
    return buffer
}

private func pairingSendJSON<T: Encodable>(_ connection: NWConnection, _ value: T) async throws {
    let payload = try JSONEncoder().encode(value)
    guard payload.count <= 1_000_000 else { throw ClusterPairingError.malformed }
    var framed = Data()
    var length = UInt32(payload.count).bigEndian
    withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
    framed.append(payload)
    try await pairingSendRaw(connection, framed)
}

private func pairingReceiveJSON<T: Decodable>(_ connection: NWConnection, as type: T.Type) async throws -> T {
    let header = try await pairingReceiveExact(connection, count: 4)
    let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
    guard length > 0, length <= 1_000_000 else { throw ClusterPairingError.malformed }
    let payload = try await pairingReceiveExact(connection, count: Int(length))
    return try JSONDecoder().decode(T.self, from: payload)
}

/// A flag that can only be taken once, so a ready/failed handler never resumes a continuation twice.
private final class PairingOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if taken { return false }; taken = true; return true }
}

private func pairingWaitReady(_ connection: NWConnection, queue: DispatchQueue) async throws {
    let once = PairingOnce()
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: if once.first() { continuation.resume() }
            case .failed(let error): if once.first() { continuation.resume(throwing: error) }
            case .cancelled: if once.first() { continuation.resume(throwing: ClusterPairingError.malformed) }
            default: break
            }
        }
        connection.start(queue: queue)
    }
}

// MARK: - Host side

/// Runs on the Host. Accepts exactly one successful pairing request on an ephemeral LAN port: verifies the
/// 6-digit code (constant-time, 120s TTL, enforced by `ClusterTrustStore`), mints a fresh 32-byte tunnel
/// secret, pins the Guest into `trustStore`, and replies with everything the Guest needs to pin the Host
/// right back. A wrong code gets a clean `ok: false` and the listener stays up for another attempt.
public actor ClusterPairingServer {
    private let trustStore: ClusterTrustStore
    private let hostIdentity: ClusterNodeIdentity
    private let hostName: String
    private let hostFingerprint: String
    private let onPaired: @Sendable (String, String) -> Void
    private let queue = DispatchQueue(label: "black-team.cluster.pairing-server")
    private var listener: NWListener?
    private var boundPort = 0

    public init(trustStore: ClusterTrustStore, hostIdentity: ClusterNodeIdentity, hostName: String, hostFingerprint: String,
                onPaired: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.trustStore = trustStore; self.hostIdentity = hostIdentity; self.hostName = hostName
        self.hostFingerprint = hostFingerprint; self.onPaired = onPaired
    }

    public var port: Int { boundPort }

    @discardableResult
    public func start() async throws -> Int {
        guard listener == nil else { return boundPort }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let made = try NWListener(using: parameters)
        made.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection) } }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = PairingOnce()
            made.stateUpdateHandler = { state in
                switch state {
                case .ready: if once.first() { continuation.resume() }
                case .failed(let error): if once.first() { made.cancel(); continuation.resume(throwing: error) }
                default: break
                }
            }
            made.start(queue: queue)
        }
        listener = made
        boundPort = Int(made.port?.rawValue ?? 0)
        return boundPort
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func accept(_ connection: NWConnection) {
        Task { await self.handle(connection) }
    }

    private func handle(_ connection: NWConnection) async {
        defer { connection.cancel() }
        do {
            try await pairingWaitReady(connection, queue: queue)
            let request = try await pairingReceiveJSON(connection, as: PairRequest.self)
            guard await trustStore.verifyPairingCode(request.code), !request.guestNodeId.isEmpty, !request.guestFingerprint.isEmpty else {
                try? await pairingSendJSON(connection, PairResponse(ok: false))
                return
            }
            let secret = SymmetricKey(size: .bits256)
            let secretB64 = secret.withUnsafeBytes { Data($0) }.base64EncodedString()
            let clusterId = hostIdentity.nodeId
            try await trustStore.add(TrustedClusterPeer(nodeId: request.guestNodeId, fingerprint: request.guestFingerprint,
                                                         clusterId: clusterId, sharedSecretBase64: secretB64))
            let response = PairResponse(ok: true, hostNodeId: hostIdentity.nodeId, hostName: hostName, hostFingerprint: hostFingerprint,
                                         clusterId: clusterId, sharedSecretBase64: secretB64)
            try await pairingSendJSON(connection, response)
            onPaired(request.guestNodeId, request.guestName)
            stop()
        } catch {
            return
        }
    }
}

// MARK: - Guest side

public enum ClusterPairingClient {
    /// Dials the Host's pairing listener, proves the code, and pins the exact shared secret & cluster id the
    /// Host just minted into `trustStore`. `host` must already be loopback or a numeric private LAN address.
    public static func pair(host: String, port: Int, code: String, guestIdentity: ClusterNodeIdentity, guestName: String,
                             guestFingerprint: String, trustStore: ClusterTrustStore) async throws -> (hostNodeId: String, hostName: String, clusterId: String) {
        guard isPrivateClusterAddress(host) || host == "127.0.0.1" else { throw BlackTeamError("Refusing to pair with a non-local address.") }
        guard let portNumber = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { throw BlackTeamError("Invalid pairing port.") }
        let queue = DispatchQueue(label: "black-team.cluster.pairing-client")
        let connection = NWConnection(host: NWEndpoint.Host(host), port: portNumber, using: .tcp)
        try await pairingWaitReady(connection, queue: queue)
        defer { connection.cancel() }
        let request = PairRequest(code: code, guestNodeId: guestIdentity.nodeId, guestName: guestName, guestFingerprint: guestFingerprint)
        try await pairingSendJSON(connection, request)
        let response = try await pairingReceiveJSON(connection, as: PairResponse.self)
        guard response.ok, let hostNodeId = response.hostNodeId, let hostName = response.hostName,
              let hostFingerprint = response.hostFingerprint, let clusterId = response.clusterId,
              let secretB64 = response.sharedSecretBase64 else {
            throw BlackTeamError("Pairing was rejected. Check the code and try again.")
        }
        try await trustStore.add(TrustedClusterPeer(nodeId: hostNodeId, fingerprint: hostFingerprint, clusterId: clusterId, sharedSecretBase64: secretB64))
        return (hostNodeId, hostName, clusterId)
    }
}

#else

// Linux has no Network.framework; Instant Cluster's pairing is macOS-only. These stand-ins keep the
// public API, and anything else in the kit, buildable there.

public actor ClusterPairingServer {
    public init(trustStore: ClusterTrustStore, hostIdentity: ClusterNodeIdentity, hostName: String, hostFingerprint: String,
                onPaired: @escaping @Sendable (String, String) -> Void = { _, _ in }) {}
    public var port: Int { 0 }
    @discardableResult
    public func start() async throws -> Int {
        throw BlackTeamError("Instant Cluster's pairing needs Network.framework, which this platform does not have.")
    }
    public func stop() {}
}

public enum ClusterPairingClient {
    public static func pair(host: String, port: Int, code: String, guestIdentity: ClusterNodeIdentity, guestName: String,
                             guestFingerprint: String, trustStore: ClusterTrustStore) async throws -> (hostNodeId: String, hostName: String, clusterId: String) {
        throw BlackTeamError("Instant Cluster's pairing needs Network.framework, which this platform does not have.")
    }
}

#endif
