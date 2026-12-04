import Foundation

/// The Bonjour service type every Black Team instance browses for and advertises on.
public let clusterServiceType = "_blackteam-rpc._tcp"

/// What `ClusterDiscovery` has found, published after every browse change or permission update.
public struct ClusterDiscoverySnapshot: Equatable, Sendable {
    public var peers: [ClusterPeer]
    public var localNetworkDenied: Bool
    public init(peers: [ClusterPeer] = [], localNetworkDenied: Bool = false) {
        self.peers = peers; self.localNetworkDenied = localNetworkDenied
    }
}

#if canImport(Network)
import Darwin
import Network
import dnssd

/// Finds other Black Team Macs on the LAN (`_blackteam-rpc._tcp`) and, separately, advertises this one. Only
/// numeric private IPv4 endpoints are ever surfaced (`isPrivateClusterAddress`); anything else is dropped before
/// it reaches a peer list.
public actor ClusterDiscovery {
    private let queue = DispatchQueue(label: "black-team.cluster.discovery")
    private var browser: NWBrowser?
    private var listener: NWListener?
    private var peersByEndpoint: [String: ClusterPeer] = [:]
    private var browseRevision = 0
    private var localNetworkDenied = false
    private var onChange: (@Sendable (ClusterDiscoverySnapshot) -> Void)?

    public init() {}

    public func setOnChange(_ handler: (@Sendable (ClusterDiscoverySnapshot) -> Void)?) {
        onChange = handler
    }

    public func snapshot() -> ClusterDiscoverySnapshot {
        ClusterDiscoverySnapshot(peers: Array(peersByEndpoint.values), localNetworkDenied: localNetworkDenied)
    }

    // MARK: Browsing

    public func startBrowsing() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = false
        let made = NWBrowser(for: .bonjourWithTXTRecord(type: clusterServiceType, domain: nil), using: parameters)
        made.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            Task { await self.handleBrowserState(state) }
        }
        made.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            Task { await self.handleResults(results) }
        }
        made.start(queue: queue)
        browser = made
    }

    public func stopBrowsing() {
        browseRevision += 1
        browser?.cancel()
        browser = nil
        peersByEndpoint = [:]
        localNetworkDenied = false
        publish()
    }

    private func handleBrowserState(_ state: NWBrowser.State) {
        switch state {
        case .waiting(let error):
            localNetworkDenied = Self.isLocalNetworkDenied(error)
            publish()
        case .ready:
            localNetworkDenied = false
        case .failed:
            browseRevision += 1
            peersByEndpoint = [:]
            publish()
        default:
            break
        }
    }

    private static func isLocalNetworkDenied(_ error: NWError) -> Bool {
        switch error {
        case .posix(let code): return code == .EACCES || code == .EPERM
        case .dns(let code): return code == -65570 // kDNSServiceErr_PolicyDenied
        default: return false
        }
    }

    private func handleResults(_ results: Set<NWBrowser.Result>) async {
        guard browser != nil else { return }
        browseRevision += 1
        let revision = browseRevision
        let next = await withTaskGroup(of: (String, ClusterPeer?).self, returning: [String: ClusterPeer].self) { group in
            for result in results {
                group.addTask { (String(describing: result.endpoint), await self.resolvePeer(result)) }
            }
            var peers: [String: ClusterPeer] = [:]
            for await (endpoint, peer) in group {
                peers[endpoint] = peer
            }
            return peers
        }
        guard revision == browseRevision else { return }
        peersByEndpoint = next
        publish()
    }

    private func resolvePeer(_ result: NWBrowser.Result) async -> ClusterPeer? {
        guard case .bonjour(let record) = result.metadata,
              var peer = ClusterTXT.decode(Self.syntheticTXTData(record), host: "") else { return nil }
        if let host = await resolvedHost(for: result.endpoint), isPrivateClusterAddress(host) {
            peer.host = host
            return peer
        }
        guard case let .service(name, type, domain, interface) = result.endpoint,
              domain.lowercased() == "local." || domain.lowercased() == "local",
              let directEndpoint = await BonjourIPv4Lookup.resolve(name: name, type: type, domain: domain,
                                                                  interfaceIndex: interface.map { UInt32($0.index) } ?? 0,
                                                                  queue: queue),
              let host = await resolvedHost(for: directEndpoint), isPrivateClusterAddress(host) else { return nil }
        peer.host = host
        return peer
    }

    /// Dials the service briefly over IPv4 to learn its resolved numeric address, then closes. No model bytes travel here.
    private func resolvedHost(for endpoint: NWEndpoint) async -> String? {
        await withCheckedContinuation { continuation in
            let parameters = NWParameters.tcp
            parameters.includePeerToPeer = false
            if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
                ip.version = .v4
            }
            let connection = NWConnection(to: endpoint, using: parameters)
            let once = ResumeOnce()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard once.first() else { return }
                    var host: String?
                    if case .hostPort(let resolvedHost, _) = connection.currentPath?.remoteEndpoint,
                       case .ipv4(let address) = resolvedHost {
                        let b = Array(address.rawValue)
                        if b.count == 4 { host = "\(b[0]).\(b[1]).\(b[2]).\(b[3])" }
                    }
                    continuation.resume(returning: host)
                    connection.cancel()
                case .failed, .cancelled:
                    guard once.first() else { return }
                    continuation.resume(returning: nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 3) {
                guard once.first() else { return }
                connection.cancel()
                continuation.resume(returning: nil)
            }
        }
    }

    /// Rebuilds the length-prefixed blob `ClusterTXT.decode` expects, from the keys DNS-SD already parsed for us.
    private static func syntheticTXTData(_ record: NWTXTRecord) -> Data {
        var data = Data()
        for key in ["v", "id", "name", "chip", "tot", "lend", "link", "cid", "st", "port"] {
            guard let value = record[key] else { continue }
            let bytes = Array("\(key)=\(value)".utf8)
            guard bytes.count <= 255 else { continue }
            data.append(UInt8(bytes.count))
            data.append(contentsOf: bytes)
        }
        return data
    }

    // MARK: Advertising

    /// Advertises `peer` over Bonjour. The real RPC traffic never touches this listener; it exists only to carry
    /// the TXT record, so `peer.tlsPort` (the real `GuestRPCTunnel` port) can differ from whatever port this binds.
    public func startAdvertising(_ peer: ClusterPeer) throws {
        stopAdvertising()
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = false
        parameters.allowLocalEndpointReuse = true
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let made = try NWListener(using: parameters)
        made.service = NWListener.Service(type: clusterServiceType, txtRecord: Self.txtRecord(for: peer))
        made.newConnectionHandler = { connection in
            connection.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 0.25) { connection.cancel() }
        }
        made.stateUpdateHandler = { _ in }
        made.start(queue: queue)
        listener = made
    }

    public func stopAdvertising() {
        listener?.cancel()
        listener = nil
    }

    private static func txtRecord(for peer: ClusterPeer) -> NWTXTRecord {
        var record = NWTXTRecord()
        record["v"] = "1"
        record["id"] = peer.nodeId
        record["name"] = peer.name
        record["chip"] = peer.chip
        record["tot"] = String(peer.totalMB)
        record["lend"] = String(peer.safeLendMB)
        record["link"] = peer.linkType.rawValue
        record["cid"] = peer.clusterId
        record["st"] = peer.state.rawValue
        record["port"] = String(peer.tlsPort)
        return record
    }

    private func publish() {
        onChange?(snapshot())
    }
}

/// Resolve mDNS on its advertised interface, then let IP routing choose the
/// interface to reach it. A local advertisement can name a Tailscale address.
private final class BonjourIPv4Lookup: @unchecked Sendable {
    private var serviceRef: DNSServiceRef?
    private var addressRef: DNSServiceRef?
    private var port: NWEndpoint.Port?
    private let queue: DispatchQueue
    private var continuation: CheckedContinuation<NWEndpoint?, Never>?

    private init(queue: DispatchQueue, continuation: CheckedContinuation<NWEndpoint?, Never>) {
        self.queue = queue
        self.continuation = continuation
    }

    static func resolve(name: String, type: String, domain: String, interfaceIndex: UInt32, queue: DispatchQueue) async -> NWEndpoint? {
        await withCheckedContinuation { continuation in
            let lookup = BonjourIPv4Lookup(queue: queue, continuation: continuation)
            queue.async {
                lookup.startService(name: name, type: type, domain: domain, interfaceIndex: interfaceIndex)
                queue.asyncAfter(deadline: .now() + 2) { lookup.finish(nil) }
            }
        }
    }

    private func startService(name: String, type: String, domain: String, interfaceIndex: UInt32) {
        let result = DNSServiceResolve(&serviceRef, 0, interfaceIndex, name, type, domain, {
            _, _, interfaceIndex, error, _, hostname, port, _, _, context in
            guard let context else { return }
            let lookup = Unmanaged<BonjourIPv4Lookup>.fromOpaque(context).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError, let hostname else { lookup.finish(nil); return }
            lookup.startAddress(hostname: String(cString: hostname), port: UInt16(bigEndian: port), interfaceIndex: interfaceIndex)
        }, Unmanaged.passUnretained(self).toOpaque())
        guard result == kDNSServiceErr_NoError, let serviceRef,
              DNSServiceSetDispatchQueue(serviceRef, queue) == kDNSServiceErr_NoError else { finish(nil); return }
    }

    private func startAddress(hostname: String, port: UInt16, interfaceIndex: UInt32) {
        guard addressRef == nil, hostname.lowercased().hasSuffix(".local."), port > 0,
              let endpointPort = NWEndpoint.Port(rawValue: port) else { return }
        self.port = endpointPort
        let result = DNSServiceGetAddrInfo(&addressRef, 0, interfaceIndex, DNSServiceProtocol(kDNSServiceProtocol_IPv4), hostname, {
            _, flags, _, error, _, address, _, context in
            guard let context else { return }
            let lookup = Unmanaged<BonjourIPv4Lookup>.fromOpaque(context).takeUnretainedValue()
            guard error == kDNSServiceErr_NoError else { lookup.finish(nil); return }
            guard flags & DNSServiceFlags(kDNSServiceFlagsAdd) != 0,
                  let address, address.pointee.sa_family == AF_INET, let port = lookup.port else { return }
            var ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &ipv4, &buffer, socklen_t(buffer.count)) != nil else { return }
            let host = String(cString: buffer)
            guard isPrivateClusterAddress(host) else { return }
            lookup.finish(.hostPort(host: NWEndpoint.Host(host), port: port))
        }, Unmanaged.passUnretained(self).toOpaque())
        guard result == kDNSServiceErr_NoError, let addressRef,
              DNSServiceSetDispatchQueue(addressRef, queue) == kDNSServiceErr_NoError else { finish(nil); return }
    }

    private func finish(_ endpoint: NWEndpoint?) {
        guard let continuation else { return }
        self.continuation = nil
        if let addressRef { DNSServiceRefDeallocate(addressRef); self.addressRef = nil }
        if let serviceRef { DNSServiceRefDeallocate(serviceRef); self.serviceRef = nil }
        continuation.resume(returning: endpoint)
    }
}

/// A flag that can only be taken once, so a connection's ready/failed/cancelled handler never resumes twice.
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var taken = false
    func first() -> Bool { lock.lock(); defer { lock.unlock() }; if taken { return false }; taken = true; return true }
}

#else

// Linux has no Network.framework, so there is no Bonjour here. Instant Cluster's discovery is macOS-only;
// this stand-in keeps the public API, and anything else in the kit, buildable there.

public actor ClusterDiscovery {
    public init() {}
    public func setOnChange(_ handler: (@Sendable (ClusterDiscoverySnapshot) -> Void)?) {}
    public func snapshot() -> ClusterDiscoverySnapshot { ClusterDiscoverySnapshot() }
    public func startBrowsing() {}
    public func stopBrowsing() {}
    public func startAdvertising(_ peer: ClusterPeer) throws {
        throw BlackTeamError("Instant Cluster's discovery needs Network.framework, which this platform does not have.")
    }
    public func stopAdvertising() {}
}

#endif
