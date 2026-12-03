import Foundation
import Kten
import KwiftLog
import MeshScaleCore

/// The control plane's peer table: enrollments, the address allocator,
/// bearer tokens peers use after enrollment, and the map serial that
/// increments on every mutation. Given a `RegistryStore`, every mutation
/// writes a snapshot of the enrolled peers, token hashes, setup keys and
/// serial, and `init` restores it, so a restart keeps the mesh. Peers learned
/// from federation are not stored: partners re-pull them.
public actor PeerRegistry {
  private var peers: [PeerID: Peer] = [:]
  /// Peers learned from federated control planes, by remote mesh ID.
  /// They appear in every local peer's map but are never re-exported —
  /// only locally enrolled peers cross a federation link.
  private var federated: [MeshID: [Peer]] = [:]
  /// SHA-256 of a peer token → peer ID. Tokens are random 32-byte strings;
  /// only their hashes are kept, so a stored snapshot holds no credential.
  private var tokens: [Data: PeerID] = [:]
  private var setupKeys: [PeerID: SetupKey] = [:]
  private var allocator = AddressAllocator()
  private var serial: UInt64 = 0
  /// The mesh's DNS zone and upstreams, baked into every map.
  public let dns: DNSConfig
  /// Waiters for the next serial bump — the long-poll half of
  /// `GET /v1/network-map`.
  private var waiters:
    [UUID: CheckedContinuation<UInt64, Never>] = [:]

  private let store: RegistryStore?

  /// A registry over `pool`. With a `store`, the snapshot it holds is
  /// restored; a snapshot that cannot be read throws rather than starting
  /// an empty mesh over enrolled devices.
  public init(
    dns: DNSConfig = DNSConfig(),
    pool: IPPrefix = AddressAllocator.defaultPool,
    store: RegistryStore? = nil
  ) throws {
    self.dns = dns
    self.store = store
    allocator = AddressAllocator(pool: pool)
    guard let snapshot = try store?.load() else { return }
    for peer in snapshot.peers {
      peers[peer.id] = peer
      allocator.markUsed(peer.address)
    }
    tokens = snapshot.tokenHashes
    for key in snapshot.setupKeys { setupKeys[key.id] = key }
    serial = snapshot.serial
  }

  public var currentSerial: UInt64 { serial }

  /// Mints a setup key. Returns the key and its secret — shown once.
  public func createSetupKey(
    label: String, expiresInSeconds: Int?, uses: Int?
  ) -> (SetupKey, String) {
    let secret = SetupKey.makeSecret()
    let key = SetupKey(
      label: label, secretHash: SetupKey.hashSecret(secret),
      expiresAt: expiresInSeconds.map { Date().addingTimeInterval(TimeInterval($0)) },
      usesRemaining: uses)
    setupKeys[key.id] = key
    persist()
    return (key, secret)
  }

  /// Enrolls a device against a setup key, or directly when `trusted` —
  /// the TCS bridge calls with `trusted: true` after validating a TCS
  /// token. Returns the peer and its bearer token.
  public func enroll(
    setupKey secret: String?, trusted: Bool = false,
    name: String, publicKey: WireGuardPublicKey, endpoints: [Endpoint],
    metadata: PeerMetadata, dnsName requestedName: String? = nil,
    acsDevice: String? = nil
  ) throws -> (peer: Peer, peerToken: String) {
    var dnsName: String?
    if let requestedName {
      guard let validated = MeshName.validatedFQDN(requestedName) else {
        throw MeshScaleError.malformed("not a valid DNS name: \(requestedName)")
      }
      if peers.values.contains(where: { $0.dnsName == validated && $0.publicKey != publicKey }) {
        throw MeshScaleError.conflict("\(validated) belongs to another peer")
      }
      dnsName = validated
    }
    if !trusted {
      guard let secret, consume(setupKey: secret) else {
        throw MeshScaleError.unauthorized("setup key missing, invalid or spent")
      }
    }
    // Re-enrollment by the same device key reuses the address.
    if let existing = peers.values.first(where: { $0.publicKey == publicKey }) {
      var peer = existing
      peer.name = name
      peer.dnsLabel = MeshName.label(from: name)
      peer.dnsName = dnsName
      peer.endpoints = endpoints
      peer.metadata = metadata
      // Nil means the caller doesn't know — never an erasure. The
      // identity is stable for the peer's life: rotation pairs are pulled
      // against it, so churn would break handshakes mesh-wide.
      if let acsDevice { peer.acsDevice = acsDevice }
      peer.lastSeen = Date()
      peers[peer.id] = peer
      bump()
      return (peer, issueToken(for: peer.id))
    }
    guard let address = allocator.allocate() else {
      throw MeshScaleError.addressPoolExhausted
    }
    let peer = Peer(
      id: PeerID(), name: name, publicKey: publicKey, address: address,
      endpoints: endpoints, metadata: metadata, dnsName: dnsName, acsDevice: acsDevice)
    peers[peer.id] = peer
    bump()
    return (peer, issueToken(for: peer.id))
  }

  /// Removes a peer and releases its address.
  public func remove(_ peerID: PeerID) {
    if let peer = peers.removeValue(forKey: peerID) {
      allocator.release(peer.address)
      tokens = tokens.filter { $0.value != peerID }
      bump()
    }
  }

  /// The peer a WireGuard key belongs to, when one enrolled before —
  /// re-enrollment must reuse the peer's ACS identity rather than mint
  /// the device twice.
  public func peer(forPublicKey publicKey: WireGuardPublicKey) -> Peer? {
    peers.values.first { $0.publicKey == publicKey }
  }

  /// Resolves a peer token to its peer.
  public func peer(forToken token: String) -> Peer? {
    guard let peerID = tokens[SetupKey.hashSecret(token)] else { return nil }
    return peers[peerID]
  }

  /// Refreshes a peer's advertised endpoints.
  public func updateEndpoints(_ peerID: PeerID, endpoints: [Endpoint]) {
    if var peer = peers[peerID] {
      peer.endpoints = endpoints
      peer.lastSeen = Date()
      peers[peerID] = peer
      bump()
    }
  }

  /// Registers external routes a peer advertises — the TCS edge path and
  /// LAN sharing both land here.
  public func publishRoutes(_ peerID: PeerID, prefixes: [IPPrefix]) {
    if var peer = peers[peerID] {
      peer.advertisedRoutes = prefixes
      peers[peerID] = peer
      bump()
    }
  }

  /// Every enrolled peer — the admin listing.
  public func allPeers() -> [Peer] {
    Array(peers.values).sorted { $0.name < $1.name }
  }

  /// The mesh pool — federation overlap checks read it.
  public var pool: IPPrefix { allocator.pool }

  /// Merges a pulled map into the local picture: every remote peer is
  /// tagged with the mesh it came from. Replaces that mesh's whole peer
  /// set so removals propagate.
  public func applyFederatedPeers(meshID: MeshID, peers remotePeers: [Peer]) {
    federated[meshID] = remotePeers.map { peer in
      var tagged = peer
      tagged.origin = meshID
      return tagged
    }
    bump()
  }

  /// Drops every peer learned from `meshID` — link teardown.
  public func removeFederation(_ meshID: MeshID) {
    if federated.removeValue(forKey: meshID) != nil {
      bump()
    }
  }

  /// What a federation partner may pull: our enrolled peers and routes
  /// only — never re-exported federated peers.
  public func federationSnapshot() -> ManagementAPI.FederationMapResponse {
    let routes = peers.values.flatMap { peer in
      peer.advertisedRoutes.map {
        ExternalRoute(gatewayPeer: peer.id, prefix: $0, via: peer.metadata.platform)
      }
    }
    return ManagementAPI.FederationMapResponse(
      serial: serial, peers: Array(peers.values), routes: routes)
  }

  /// The current map from `peerID`'s perspective.
  public func networkMap(for peerID: PeerID) throws -> (serial: UInt64, map: NetworkMap, selfPeer: Peer) {
    guard let selfPeer = peers[peerID] else {
      throw MeshScaleError.unauthorized("unknown peer")
    }
    let everyone = Array(peers.values) + federated.values.flatMap { $0 }
    let routes = everyone.flatMap { peer in
      peer.advertisedRoutes.map {
        ExternalRoute(gatewayPeer: peer.id, prefix: $0, via: peer.metadata.platform)
      }
    }
    return (
      serial,
      NetworkMap(serial: serial, peers: everyone, dns: dns, routes: routes),
      selfPeer
    )
  }

  /// Suspends until the serial passes `known`, or `timeout` elapses —
  /// returns the new serial either way so the caller can decide.
  public func waitForSerial(beyond known: UInt64, timeout: TimeInterval) async -> UInt64 {
    if serial > known { return serial }
    return await withCheckedContinuation { continuation in
      let id = UUID()
      waiters[id] = continuation
      Task {
        do {
          try await Task.sleep(for: .seconds(timeout))
        } catch is CancellationError {
          return
        } catch {
          return
        }
        await self.timeoutWaiter(id: id)
      }
    }
  }

  private func timeoutWaiter(id: UUID) {
    if let waiter = waiters.removeValue(forKey: id) {
      waiter.resume(returning: serial)
    }
  }

  private func issueToken(for peerID: PeerID) -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    _ = bytes.withUnsafeMutableBytes { SecRandomCompat.fill($0) }
    let token = "ms_peer_" + Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
    tokens[SetupKey.hashSecret(token)] = peerID
    persist()
    return token
  }

  /// Marks a setup key used — false when it doesn't exist or is spent.
  private func consume(setupKey secret: String) -> Bool {
    let hash = SetupKey.hashSecret(secret)
    guard let entry = setupKeys.values.first(where: { $0.secretHash == hash }),
      entry.isUsable
    else { return false }
    var key = entry
    if let remaining = key.usesRemaining { key.usesRemaining = remaining - 1 }
    setupKeys[key.id] = key
    persist()
    return true
  }

  /// Every mutation bumps the serial and wakes long-pollers.
  private func bump() {
    serial += 1
    persist()
    let pending = waiters
    waiters = [:]
    for (_, waiter) in pending { waiter.resume(returning: serial) }
  }

  /// Writes the snapshot when a store is set. A failed write is logged at
  /// error: the in-memory mesh keeps serving, and the next mutation retries.
  private func persist() {
    guard let store else { return }
    let snapshot = RegistrySnapshot(
      peers: Array(peers.values), tokenHashes: tokens,
      setupKeys: Array(setupKeys.values), serial: serial)
    do {
      try store.save(snapshot)
    } catch {
      #log(.error, "registry snapshot write failed", in: "meshscale.mgmt") {
        "error" => "\(error)"
      }
    }
  }
}

/// What a `RegistryStore` keeps: everything locally enrolled.
public struct RegistrySnapshot: Sendable, Codable {
  public var peers: [Peer]
  public var tokenHashes: [Data: PeerID]
  public var setupKeys: [SetupKey]
  public var serial: UInt64
}

/// The control plane's durable state: one Kten snapshot file in a
/// directory, replaced atomically on every write.
public struct RegistryStore: Sendable {
  public let file: URL

  public init(directory: URL) throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    file = directory.appending(path: "registry.kten")
  }

  public func load() throws -> RegistrySnapshot? {
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try KtenDecoder().decode(RegistrySnapshot.self, from: Data(contentsOf: file))
  }

  public func save(_ snapshot: RegistrySnapshot) throws {
    try KtenEncoder().encode(snapshot).write(to: file, options: .atomic)
  }
}
