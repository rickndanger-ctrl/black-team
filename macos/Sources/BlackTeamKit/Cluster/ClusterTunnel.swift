import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// Moves `llama-rpc-server` traffic across the LAN inside an authenticated, encrypted tunnel, so an
// untrusted or merely unauthenticated machine on the network can never reach the loopback-only RPC
// backend. The handshake proves both sides hold the same pairing secret before a single byte is
// forwarded; everything afterward is ChaCha20-Poly1305 sealed, framed as 4-byte length + sealed box.

// MARK: - Guest RPC process (loopback only)

/// Launches the llama.cpp RPC worker, including builds named `ggml-rpc-server`, on 127.0.0.1 without a disk cache.
public actor GuestRPCProcess {
    private let executable: String
    private let port: Int
    private let spawn: ProcessSpawner
    private var process: ModelProcess?
    private var exited = false

    public init(executable: String, port: Int, spawn: @escaping ProcessSpawner = systemSpawn) {
        self.executable = executable; self.port = port; self.spawn = spawn
    }

    /// Pure for tests: the exact argument list used to start the backend. Never `0.0.0.0`, never a cache flag.
    public static func arguments(port: Int) -> [String] { ["-H", "127.0.0.1", "-p", String(port)] }

    public func start() async throws {
        guard process == nil else { return }
        exited = false
        let launch = ProcessLaunch(executable: executable, arguments: Self.arguments(port: port),
                                    environment: runtimeEnvironment(enableClusterRPC: true))
        process = try spawn(launch) { [weak self] _ in Task { await self?.markExited() } }
    }

    private func markExited() { exited = true; process = nil }

    /// The spawned backend's process id, while it is running.
    public func currentPID() -> Int32? { process?.pid }

    public func stop() {
        guard let running = process, !exited else { process = nil; return }
        running.send(signal: SIGTERM)
        process = nil
    }
}

#if canImport(Network)
import Network

// MARK: - Shared handshake / framing

enum ClusterTunnelError: Error { case rejected, malformed, mismatch, closed }

/// What the responder learns once the initiator has proven it holds the pairing secret.
struct ClusterTunnelHandshake { let sessionKey: SymmetricKey; let nodeId: String }

private func clusterRandomBytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }

private func clusterHMAC(secret: Data, _ parts: [Data]) -> Data {
    var mac = HMAC<SHA256>(key: SymmetricKey(data: secret))
    parts.forEach { mac.update(data: $0) }
    return Data(mac.finalize())
}

private func clusterSessionKey(secret: Data, nonceA: Data, nonceB: Data) -> SymmetricKey {
    HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: nonceA + nonceB,
                           info: Data("black-team.cluster-tunnel".utf8), outputByteCount: 32)
}

private func clusterSendRaw(_ connection: NWConnection, _ data: Data) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        })
    }
}

private func clusterReceiveExact(_ connection: NWConnection, count: Int) async throws -> Data {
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
        guard let chunk else { throw ClusterTunnelError.closed }
        buffer.append(chunk)
    }
    return buffer
}

/// One raw chunk of an ordinary (unencrypted, local) byte stream, up to 512 KiB. nil means the peer closed cleanly.
private func clusterReceiveChunk(_ connection: NWConnection) async throws -> Data? {
    try await withCheckedThrowingContinuation { continuation in
        func attempt() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { data, _, complete, error in
                if let error { continuation.resume(throwing: error) }
                else if let data, !data.isEmpty { continuation.resume(returning: data) }
                else if complete { continuation.resume(returning: nil) }
                else { attempt() }
            }
        }
        attempt()
    }
}

/// Proves `nodeId` holds `secret` to whoever is listening, then derives the session key from both nonces.
/// `channel` is `1` for the persistent control/heartbeat channel, or `2` for a dedicated 1-to-1 RPC data stream.
private func clusterInitiatorHandshake(_ connection: NWConnection, nodeId: String, secret: Data, channel: UInt8 = 1) async throws -> SymmetricKey {
    let nonceA = clusterRandomBytes(16)
    let idBytes = Array(nodeId.utf8)
    guard idBytes.count <= 255 else { throw ClusterTunnelError.malformed }
    var hello = Data([0xC1, channel, UInt8(idBytes.count)])
    hello.append(contentsOf: idBytes); hello.append(nonceA)
    try await clusterSendRaw(connection, hello)
    let accept = try await clusterReceiveExact(connection, count: 1)
    guard accept[0] == 0x01 else { throw ClusterTunnelError.rejected }
    let nonceB = try await clusterReceiveExact(connection, count: 16)
    let responderTag = try await clusterReceiveExact(connection, count: 32)
    guard responderTag == clusterHMAC(secret: secret, [nonceA, nonceB, Data("R".utf8)]) else { throw ClusterTunnelError.mismatch }
    try await clusterSendRaw(connection, clusterHMAC(secret: secret, [nonceB, nonceA, Data("I".utf8)]))
    return clusterSessionKey(secret: secret, nonceA: nonceA, nonceB: nonceB)
}

private struct ClusterTunnelHandshakeEx: Sendable {
    let sessionKey: SymmetricKey
    let nodeId: String
    let channel: UInt8
}

/// Looks up the claimed node's pinned secret and, only if it is known, answers the challenge. An unknown
/// node, or a wrong proof, closes without sending the `0x01` accept byte and without touching anything else.
private func clusterResponderHandshake(_ connection: NWConnection, secretLookup: (String) async -> Data?) async throws -> ClusterTunnelHandshakeEx {
    let header = try await clusterReceiveExact(connection, count: 3)
    guard header[0] == 0xC1, header[1] == 1 || header[1] == 2 || header[1] == clusterMemoryChannel else { throw ClusterTunnelError.malformed }
    let channel = header[1]
    let idLength = Int(header[2])
    let idBytes = try await clusterReceiveExact(connection, count: idLength)
    let nonceA = try await clusterReceiveExact(connection, count: 16)
    guard let nodeId = String(bytes: idBytes, encoding: .utf8), !nodeId.isEmpty, let secret = await secretLookup(nodeId) else {
        throw ClusterTunnelError.rejected
    }
    let nonceB = clusterRandomBytes(16)
    var response = Data([0x01])
    response.append(nonceB); response.append(clusterHMAC(secret: secret, [nonceA, nonceB, Data("R".utf8)]))
    try await clusterSendRaw(connection, response)
    let initiatorTag = try await clusterReceiveExact(connection, count: 32)
    guard initiatorTag == clusterHMAC(secret: secret, [nonceB, nonceA, Data("I".utf8)]) else { throw ClusterTunnelError.mismatch }
    return ClusterTunnelHandshakeEx(sessionKey: clusterSessionKey(secret: secret, nonceA: nonceA, nonceB: nonceB), nodeId: nodeId, channel: channel)
}

/// The third handshake channel: a short-lived connection on which the paired host asks for this Mac's memory and gets one answer.
/// It uses the same pairing secret and handshake as the control and data channels, but never touches the control lease, the heartbeat or
/// the RPC data streams. A guest from before this channel existed rejects the unknown channel byte at the handshake and closes, leaving its
/// lease untouched; that is how an older guest stays unreadable without any harm. Answers carry no more than the four numbers of
/// `GuestMemoryReport`.
let clusterMemoryChannel: UInt8 = 3

/// A sealed, length-framed message over the tunnel. An empty plaintext is a heartbeat ping.
private func clusterSendFrame(_ connection: NWConnection, plaintext: Data, key: SymmetricKey) async throws {
    let combined = try ChaChaPoly.seal(plaintext, using: key).combined
    var framed = Data(); var length = UInt32(combined.count).bigEndian
    withUnsafeBytes(of: &length) { framed.append(contentsOf: $0) }
    framed.append(combined)
    try await clusterSendRaw(connection, framed)
}

private func clusterReceiveFrame(_ connection: NWConnection, key: SymmetricKey) async throws -> Data {
    let header = try await clusterReceiveExact(connection, count: 4)
    let length = header.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian
    guard length <= 4 * 1024 * 1024 else { throw ClusterTunnelError.malformed }
    let combined = try await clusterReceiveExact(connection, count: Int(length))
    return try ChaChaPoly.open(ChaChaPoly.SealedBox(combined: combined), using: key)
}

/// A flag that can only be taken once, so a closing handler never double-fires.
private final class ClusterOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if taken { return false }; taken = true; return true }
}

/// Starts `connection`, waits for it to become ready, then keeps `onClose` wired to report a failure or
/// cancellation exactly once — whether that happens before or after the wait.
private func clusterTrackAndWaitReady(_ connection: NWConnection, queue: DispatchQueue, onClose: @escaping @Sendable (String) -> Void) async throws {
    let readyOnce = ClusterOnce(), closeOnce = ClusterOnce()
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: if readyOnce.first() { continuation.resume() }
            case .failed(let error):
                if readyOnce.first() { continuation.resume(throwing: error) } else if closeOnce.first() { onClose("connection failed") }
            case .cancelled:
                if readyOnce.first() { continuation.resume(throwing: ClusterTunnelError.closed) } else if closeOnce.first() { onClose("connection closed") }
            default: break
            }
        }
        connection.start(queue: queue)
    }
    connection.stateUpdateHandler = { state in
        if case .failed = state, closeOnce.first() { onClose("connection failed") }
        if case .cancelled = state, closeOnce.first() { onClose("connection closed") }
    }
}

// MARK: - GuestRPCTunnel

/// Runs on the lending Mac. Keeps one authenticated control/heartbeat channel per host plus dedicated
/// 1-to-1 encrypted data channels for every TCP socket `llama-server --rpc` opens (probe, alloc, compute),
/// forwarding each cleanly to its own loopback socket on `llama-rpc-server`.
public actor GuestRPCTunnel {
    private let trustStore: ClusterTrustStore
    private let backendHost: String
    private let backendPort: Int
    private let heartbeatInterval: TimeInterval
    private let disconnectTimeout: TimeInterval
    private let onPeerDisconnected: @Sendable (String, String) -> Void
    private let memoryReport: (@Sendable () -> GuestMemoryReport?)?
    private let queue = DispatchQueue(label: "black-team.cluster.guest-tunnel")
    private var listener: NWListener?
    private var controlConnection: NWConnection?
    private var dataConnections: [ObjectIdentifier: (NWConnection, NWConnection)] = [:]
    private var peerNodeId = ""
    private var lastActivity = Date()
    private var disconnectFired = false
    private var tasks: [Task<Void, Never>] = []
    private var boundPort = 0

    /// `memoryReport`: this Mac's own memory, answered to the paired host that asks on the memory channel. Nil closes that channel
    /// unanswered, which a host sees exactly as an older guest.
    public init(port: Int, trustStore: ClusterTrustStore, backendHost: String = "127.0.0.1", backendPort: Int,
                heartbeatInterval: TimeInterval = 2, disconnectTimeout: TimeInterval = 15,
                memoryReport: (@Sendable () -> GuestMemoryReport?)? = nil,
                onPeerDisconnected: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.memoryReport = memoryReport
        self.trustStore = trustStore; self.backendHost = backendHost; self.backendPort = backendPort
        self.heartbeatInterval = heartbeatInterval; self.disconnectTimeout = disconnectTimeout; self.onPeerDisconnected = onPeerDisconnected
        self.boundPort = port
    }

    public var listeningPort: Int { boundPort }

    public func start() async throws {
        guard let wanted = NWEndpoint.Port(rawValue: UInt16(clamping: boundPort)) else { throw BlackTeamError("Invalid cluster tunnel port.") }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let made = try NWListener(using: parameters, on: wanted)
        made.newConnectionHandler = { [weak self] connection in Task { await self?.accept(connection) } }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = ClusterOnce()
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
        boundPort = Int(made.port?.rawValue ?? UInt16(boundPort))
        tasks.append(Task { [weak self] in await self?.watchdog() })
    }

    private func accept(_ connection: NWConnection) {
        Task { await self.authenticate(connection) }
    }

    private func authenticate(_ connection: NWConnection) async {
        do {
            try await clusterTrackAndWaitReady(connection, queue: queue) { [weak self] reason in
                Task { await self?.handleControlClosed(connection, reason: reason) }
            }
            let handshake = try await clusterResponderHandshake(connection) { [trustStore] nodeId in await trustStore.sharedSecret(nodeId: nodeId) }
            if handshake.channel == clusterMemoryChannel {
                await answerMemory(connection, key: handshake.sessionKey)
                connection.cancel()
                return
            }
            if handshake.channel == 1 {
                guard controlConnection == nil else { connection.cancel(); return }
                controlConnection = connection
                peerNodeId = handshake.nodeId
                lastActivity = Date()
                disconnectFired = false
                tasks.append(Task { [weak self] in await self?.pumpControl(tunnel: connection, key: handshake.sessionKey) })
                tasks.append(Task { [weak self] in await self?.heartbeat(tunnel: connection, key: handshake.sessionKey) })
            } else {
                // Dedicated 1-to-1 encrypted RPC data stream (zero heartbeat interleaving, clean per-socket lifecycle).
                try await attachDataStream(tunnel: connection, key: handshake.sessionKey)
            }
        } catch {
            if controlConnection === connection { controlConnection = nil }
            connection.cancel()
        }
    }

    /// One request, one answer, then the caller closes. Only a host that proved the pairing secret gets this far. A request that does not
    /// arrive within five seconds, or is not a memory request, gets nothing.
    private func answerMemory(_ connection: NWConnection, key: SymmetricKey) async {
        guard let report = memoryReport?() else { return }
        let reader = Task { () -> UInt64? in
            guard let frame = try? await clusterReceiveFrame(connection, key: key), case .memoryRequest(let id)? = ClusterControlMessage.parse(frame) else { return nil }
            return id
        }
        let timer = Task { try? await Task.sleep(nanoseconds: 5_000_000_000); connection.cancel() }
        defer { timer.cancel() }
        guard let id = await reader.value else { return }
        try? await clusterSendFrame(connection, plaintext: ClusterControlMessage.memoryReport(id: id, report).encoded(), key: key)
    }

    private func attachDataStream(tunnel: NWConnection, key: SymmetricKey) async throws {
        guard let backendPortNumber = NWEndpoint.Port(rawValue: UInt16(clamping: backendPort)) else { throw BlackTeamError("Invalid RPC backend port.") }
        let backend = NWConnection(host: NWEndpoint.Host(backendHost), port: backendPortNumber, using: .tcp)
        try await clusterTrackAndWaitReady(backend, queue: queue) { _ in }
        let id = ObjectIdentifier(tunnel)
        dataConnections[id] = (tunnel, backend)
        lastActivity = Date()
        tasks.append(Task { [weak self] in
            while true {
                guard let frame = try? await clusterReceiveFrame(tunnel, key: key) else { break }
                await self?.markActivity()
                if frame.isEmpty { continue }
                guard (try? await clusterSendRaw(backend, frame)) != nil else { break }
            }
            await self?.closeDataStream(id: id)
        })
        tasks.append(Task { [weak self] in
            while true {
                guard let chunk = try? await clusterReceiveChunk(backend), !chunk.isEmpty else { break }
                await self?.markActivity()
                guard (try? await clusterSendFrame(tunnel, plaintext: chunk, key: key)) != nil else { break }
            }
            await self?.closeDataStream(id: id)
        })
    }

    private func markActivity() { lastActivity = Date() }

    private func closeDataStream(id: ObjectIdentifier) {
        guard let pair = dataConnections.removeValue(forKey: id) else { return }
        pair.0.cancel()
        pair.1.cancel()
    }

    private func pumpControl(tunnel: NWConnection, key: SymmetricKey) async {
        while true {
            guard (try? await clusterReceiveFrame(tunnel, key: key)) != nil else { break }
            lastActivity = Date()
        }
        await handleControlClosed(tunnel, reason: "peer stream ended")
    }

    private func heartbeat(tunnel: NWConnection, key: SymmetricKey) async {
        while controlConnection === tunnel {
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, heartbeatInterval) * 1_000_000_000))
            guard controlConnection === tunnel, (try? await clusterSendFrame(tunnel, plaintext: Data(), key: key)) != nil else { break }
        }
    }

    private func watchdog() async {
        while listener != nil {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let connection = controlConnection, !disconnectFired, Date().timeIntervalSince(lastActivity) > disconnectTimeout else { continue }
            await handleControlClosed(connection, reason: "heartbeat timed out")
        }
    }

    private func handleControlClosed(_ connection: NWConnection, reason: String) async {
        guard controlConnection === connection, !disconnectFired else { return }
        disconnectFired = true
        let nodeId = peerNodeId
        controlConnection = nil
        connection.cancel()
        for pair in dataConnections.values { pair.0.cancel(); pair.1.cancel() }
        dataConnections.removeAll()
        onPeerDisconnected(nodeId, reason)
    }

    public func stop() async {
        listener?.cancel(); listener = nil
        controlConnection?.cancel(); controlConnection = nil
        for pair in dataConnections.values { pair.0.cancel(); pair.1.cancel() }
        dataConnections.removeAll()
        tasks.forEach { $0.cancel() }; tasks = []
    }
}

// MARK: - HostRPCTunnel

/// Runs on the Mac borrowing memory. Maintains one authenticated control/heartbeat channel to the guest,
/// and proxies every loopback TCP socket that `llama-server --rpc` opens to `127.0.0.1:<localProxyPort>`
/// over its own dedicated 1-to-1 encrypted data tunnel.
public actor HostRPCTunnel {
    private let guestHost: String
    private let guestPort: Int
    private let nodeId: String
    private let peerNodeId: String
    private let sharedSecret: Data
    private let heartbeatInterval: TimeInterval
    private let disconnectTimeout: TimeInterval
    private let onPeerDisconnected: @Sendable (String, String) -> Void
    private let queue = DispatchQueue(label: "black-team.cluster.host-tunnel")
    private var listener: NWListener?
    private var controlTunnel: NWConnection?
    private var dataPairs: [ObjectIdentifier: (NWConnection, NWConnection)] = [:]
    private var lastActivity = Date()
    private var disconnectFired = false
    private var tasks: [Task<Void, Never>] = []
    private var boundPort: Int
    private var nextRequestId: UInt64 = 1

    public init(localProxyPort: Int, guestHost: String, guestPort: Int, nodeId: String, peerNodeId: String, sharedSecret: Data,
                heartbeatInterval: TimeInterval = 2, disconnectTimeout: TimeInterval = 15,
                onPeerDisconnected: @escaping @Sendable (String, String) -> Void = { _, _ in }) {
        self.guestHost = guestHost; self.guestPort = guestPort; self.nodeId = nodeId; self.peerNodeId = peerNodeId
        self.sharedSecret = sharedSecret; self.heartbeatInterval = heartbeatInterval; self.disconnectTimeout = disconnectTimeout
        self.onPeerDisconnected = onPeerDisconnected; self.boundPort = localProxyPort
    }

    public var listeningPort: Int { boundPort }

    public func start() async throws {
        try await connectControlTunnel()
        try await startLocalListener()
        tasks.append(Task { [weak self] in await self?.watchdog() })
    }

    private func connectControlTunnel() async throws {
        guard let guestPortNumber = NWEndpoint.Port(rawValue: UInt16(clamping: guestPort)) else { throw BlackTeamError("Invalid cluster tunnel port.") }
        let connection = NWConnection(host: NWEndpoint.Host(guestHost), port: guestPortNumber, using: .tcp)
        try await clusterTrackAndWaitReady(connection, queue: queue) { [weak self] reason in
            Task { await self?.handleClosed(reason: reason) }
        }
        let key = try await clusterInitiatorHandshake(connection, nodeId: nodeId, secret: sharedSecret, channel: 1)
        controlTunnel = connection; lastActivity = Date(); disconnectFired = false
        tasks.append(Task { [weak self] in await self?.heartbeat(tunnel: connection, key: key) })
        tasks.append(Task { [weak self] in await self?.pumpControl(tunnel: connection, key: key) })
    }

    private func startLocalListener() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        guard let wanted = NWEndpoint.Port(rawValue: UInt16(clamping: boundPort)) else { throw BlackTeamError("Invalid local proxy port.") }
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: wanted)
        let made = try NWListener(using: parameters)
        made.newConnectionHandler = { [weak self] connection in Task { await self?.acceptLocal(connection) } }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = ClusterOnce()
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
        boundPort = Int(made.port?.rawValue ?? UInt16(boundPort))
    }

    private func acceptLocal(_ local: NWConnection) {
        guard controlTunnel != nil else { local.cancel(); return }
        tasks.append(Task { [weak self] in await self?.bridgeLocal(local) })
    }

    private func bridgeLocal(_ local: NWConnection) async {
        guard let guestPortNumber = NWEndpoint.Port(rawValue: UInt16(clamping: guestPort)) else { local.cancel(); return }
        let remote = NWConnection(host: NWEndpoint.Host(guestHost), port: guestPortNumber, using: .tcp)
        do {
            try await clusterTrackAndWaitReady(remote, queue: queue) { _ in }
            let key = try await clusterInitiatorHandshake(remote, nodeId: nodeId, secret: sharedSecret, channel: 2)
            local.stateUpdateHandler = { state in if case .failed = state { local.cancel() } }
            local.start(queue: queue)
            let id = ObjectIdentifier(local)
            dataPairs[id] = (local, remote)
            lastActivity = Date()
            tasks.append(Task { [weak self] in
                while true {
                    guard let chunk = try? await clusterReceiveChunk(local), !chunk.isEmpty else { break }
                    await self?.markActivity()
                    guard (try? await clusterSendFrame(remote, plaintext: chunk, key: key)) != nil else { break }
                }
                await self?.closeDataPair(id: id)
            })
            tasks.append(Task { [weak self] in
                while true {
                    guard let frame = try? await clusterReceiveFrame(remote, key: key) else { break }
                    await self?.markActivity()
                    if frame.isEmpty { continue }
                    guard (try? await clusterSendRaw(local, frame)) != nil else { break }
                }
                await self?.closeDataPair(id: id)
            })
        } catch {
            remote.cancel()
            local.cancel()
        }
    }

    private func markActivity() { lastActivity = Date() }

    private func closeDataPair(id: ObjectIdentifier) {
        guard let pair = dataPairs.removeValue(forKey: id) else { return }
        pair.0.cancel()
        pair.1.cancel()
    }

    private func pumpControl(tunnel: NWConnection, key: SymmetricKey) async {
        while true {
            guard (try? await clusterReceiveFrame(tunnel, key: key)) != nil else { break }
            lastActivity = Date()
        }
        await handleClosed(reason: "peer stream ended")
    }

    /// Asks the guest for its memory on its own short-lived connection, authenticated with the same pairing secret (never a port anyone
    /// else can use). Throws `.notConnected` when the cluster link is down, `.timedOut` when the guest does not answer within `timeout`
    /// (asleep or slow), and `.refused` when it closes without answering: an older guest, or one that does not share its memory.
    public func requestGuestMemory(timeout: TimeInterval = 2) async throws -> GuestMemoryReport {
        guard controlTunnel != nil, !disconnectFired, let port = NWEndpoint.Port(rawValue: UInt16(clamping: guestPort)) else { throw GuestMemoryReadError.notConnected }
        let id = nextRequestId
        nextRequestId += 1
        let connection = NWConnection(host: NWEndpoint.Host(guestHost), port: port, using: .tcp)
        let expired = ClusterOnce()
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0.01, timeout) * 1_000_000_000))
            if !Task.isCancelled, expired.first() { connection.cancel() }
        }
        defer { timer.cancel(); connection.cancel() }
        do {
            try await clusterTrackAndWaitReady(connection, queue: queue) { _ in }
            let key = try await clusterInitiatorHandshake(connection, nodeId: nodeId, secret: sharedSecret, channel: clusterMemoryChannel)
            try await clusterSendFrame(connection, plaintext: ClusterControlMessage.memoryRequest(id: id).encoded(), key: key)
            while true {
                let frame = try await clusterReceiveFrame(connection, key: key)
                if case .memoryReport(let answered, let report)? = ClusterControlMessage.parse(frame), answered == id { return report }
            }
        } catch {
            // `first()` is true only if the timer has not taken it: so false means the timer fired and closed the connection.
            throw expired.first() ? GuestMemoryReadError.refused : GuestMemoryReadError.timedOut
        }
    }

    private func heartbeat(tunnel: NWConnection, key: SymmetricKey) async {
        while self.controlTunnel === tunnel {
            try? await Task.sleep(nanoseconds: UInt64(max(0.05, heartbeatInterval) * 1_000_000_000))
            guard self.controlTunnel === tunnel, (try? await clusterSendFrame(tunnel, plaintext: Data(), key: key)) != nil else { break }
        }
    }

    private func watchdog() async {
        while listener != nil {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard controlTunnel != nil, !disconnectFired, Date().timeIntervalSince(lastActivity) > disconnectTimeout else { continue }
            await handleClosed(reason: "heartbeat timed out")
        }
    }

    private func handleClosed(reason: String) async {
        guard !disconnectFired else { return }
        disconnectFired = true
        controlTunnel?.cancel(); controlTunnel = nil
        for pair in dataPairs.values { pair.0.cancel(); pair.1.cancel() }
        dataPairs.removeAll()
        onPeerDisconnected(peerNodeId, reason)
    }

    public func stop() async {
        listener?.cancel(); listener = nil
        controlTunnel?.cancel(); controlTunnel = nil
        for pair in dataPairs.values { pair.0.cancel(); pair.1.cancel() }
        dataPairs.removeAll()
        tasks.forEach { $0.cancel() }; tasks = []
    }
}

#else

// Linux has no Network.framework. Instant Cluster's tunnel is a macOS-only feature (the Mac mini / Studio
// lending scenario this targets); these stand-ins keep the public API, and anything else in the kit,
// buildable there.

public actor GuestRPCTunnel {
    public var listeningPort: Int { 0 }
    public init(port: Int, trustStore: ClusterTrustStore, backendHost: String = "127.0.0.1", backendPort: Int,
                heartbeatInterval: TimeInterval = 1, disconnectTimeout: TimeInterval = 3,
                memoryReport: (@Sendable () -> GuestMemoryReport?)? = nil,
                onPeerDisconnected: @escaping @Sendable (String, String) -> Void = { _, _ in }) {}
    public func start() async throws { throw BlackTeamError("Instant Cluster's tunnel needs Network.framework, which this platform does not have.") }
    public func stop() async {}
}

public actor HostRPCTunnel {
    public init(localProxyPort: Int, guestHost: String, guestPort: Int, nodeId: String, peerNodeId: String, sharedSecret: Data,
                heartbeatInterval: TimeInterval = 1, disconnectTimeout: TimeInterval = 3,
                onPeerDisconnected: @escaping @Sendable (String, String) -> Void = { _, _ in }) {}
    public func start() async throws { throw BlackTeamError("Instant Cluster's tunnel needs Network.framework, which this platform does not have.") }
    public func requestGuestMemory(timeout: TimeInterval = 2) async throws -> GuestMemoryReport { throw GuestMemoryReadError.notConnected }
    public func stop() async {}
}

#endif
