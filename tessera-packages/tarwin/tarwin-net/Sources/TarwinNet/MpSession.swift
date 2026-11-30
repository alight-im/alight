/// MPTCP session composition (RFC 8684): the object above the subflows
/// that owns the session's keys, tokens and data planes. One session is
/// born when a connection negotiates MP_CAPABLE; it correlates every later
/// MP_JOIN — passive through the token lookup it hands to listeners,
/// active through the join handshakes it mints — and tracks the subflow
/// set by wire tuple and address identifier.
///
/// The pipe owns data-plane scheduling; this type retains the session's
/// cryptographic state and address-to-subflow correlation.
public struct MpSession {
  /// One subflow's identity within the session.
  public struct Subflow: Equatable {
    /// Wire tuple identity: interface epoch-qualified 5-tuple hash is the
    /// composition's business — here the tuple itself, exactly as the
    /// listener/connector produced it.
    public let local: [UInt8], remote: [UInt8]
    public let localPort: UInt16, remotePort: UInt16
    /// Address identifiers from the join exchange; the initial subflow
    /// uses the implicit ID zero. Nil means the caller has no join metadata.
    public let localAddressId: UInt8?, remoteAddressId: UInt8?
    /// True when this host initiated the join.
    public let active: Bool
  }

  /// An authenticated address and the port to use when joining it.
  public struct PeerAdvertisement: Equatable {
    public let address: [UInt8]
    public let port: UInt16
  }

  public enum Role { case initiator, responder }

  public let role: Role
  public let localKey: UInt64, peerKey: UInt64
  /// The MP_CAPABLE checksum decision applies to every subflow.
  public let checksumRequired: Bool
  private let nonceSeed: UInt64
  private var nonceCounter: UInt64 = 0
  private var usedNonces: Set<UInt32> = []
  private var localAddresses: [[UInt8]: UInt8] = [:]
  private var initialLocalAddress: [UInt8]?
  private var restrictedPeerSource: (address: [UInt8], port: UInt16)?
  private var peerAddresses: [UInt8: [[UInt8]]] = [:]
  private var peerAdvertisements: [UInt8: [PeerAdvertisement]] = [:]
  private var currentPeerTargets: [UInt8: [PeerAdvertisement]] = [:]
  private var withdrawnPeerAddresses: Set<UInt8> = []
  private var withdrawnTargetAddresses: Set<[UInt8]> = []
  private(set) var subflows: [Subflow] = []

  public init(
    role: Role, localKey: UInt64, peerKey: UInt64, entropy: UInt64,
    checksumRequired: Bool = false
  ) {
    self.role = role
    self.localKey = localKey
    self.peerKey = peerKey
    self.checksumRequired = checksumRequired
    nonceSeed = entropy
  }

  /// The token remote peers use to join this session, per RFC 8684 §3.1:
  /// the most significant 32 bits of the SHA-256 of this host's key.
  public var receiverToken: UInt32 {
    mptcpToken(localKey, sha256: sha256)
  }
  public var localIdsn: UInt64 {
    mptcpIdsn(localKey, sha256: sha256)
  }
  public var peerIdsn: UInt64 {
    mptcpIdsn(peerKey, sha256: sha256)
  }

  /// Token lookup closure in the exact shape TcpListener's multipathJoin
  /// parameter consumes. Composition binds one listener per accepting
  /// address; all of them may share the session registry this closure
  /// exposes. Validates token/key consistency by construction — the token
  /// is derived from the key, never stored independently.
  public func joinLookup() -> (UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    let token = receiverToken, localKey = self.localKey, peerKey = self.peerKey
    return { candidate in
      candidate == token ? (localKey: localKey, peerKey: peerKey) : nil
    }
  }

  /// Draw a single-use nonce through a keyed PRF. The injected seed must
  /// be private, independent, and of cryptographic quality.
  public mutating func drawNonce() -> UInt32? {
    guard UInt64(usedNonces.count) < UInt64(UInt32.max) &+ 1 else { return nil }
    func octets(_ value: UInt64) -> [UInt8] {
      stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: value >> $0) }
    }
    let key = octets(nonceSeed) + octets(localKey) + octets(peerKey)
    while nonceCounter < UInt64.max {
      nonceCounter += 1
      let digest = hmacSha256(key: key, message: octets(nonceCounter))
      let nonce = UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16
        | UInt32(digest[2]) << 8 | UInt32(digest[3])
      if usedNonces.insert(nonce).inserted { return nonce }
    }
    return nil
  }

  /// Register the initial subflow's local address, whose implicit ID is zero.
  @discardableResult
  public mutating func setInitialLocalAddress(_ address: [UInt8]) -> Bool {
    guard address.count == 4 || address.count == 16 else { return false }
    if let initialLocalAddress { return initialLocalAddress == address }
    initialLocalAddress = address
    localAddresses[address] = 0
    return true
  }

  mutating func restrictPeerSourceJoins(address: [UInt8], port: UInt16) {
    restrictedPeerSource = (address, port)
  }
  func permitsPeerJoin(address: [UInt8], port: UInt16) -> Bool {
    if let restrictedPeerSource, restrictedPeerSource.address == address,
      restrictedPeerSource.port == port
    {
      return false
    }
    guard withdrawnTargetAddresses.contains(address) else { return true }
    // NAT can map another live ID to the same address; require its exact port.
    let target = PeerAdvertisement(address: address, port: port)
    for (id, targets) in currentPeerTargets where !withdrawnPeerAddresses.contains(id) {
      if targets.contains(target) { return true }
    }
    return peerAdvertisements.values.contains { $0.contains(target) }
  }

  mutating func reserveLocalAddress(_ address: [UInt8], id: UInt8) -> Bool {
    guard initialLocalAddress != nil, address.count == 4 || address.count == 16 else { return false }
    if let assigned = localAddresses[address] { return assigned == id }
    guard id != 0, !localAddresses.values.contains(id) else { return false }
    localAddresses[address] = id
    return true
  }

  mutating func joinParameters(localAddress: [UInt8]) -> (nonce: UInt32, addressId: UInt8)? {
    guard initialLocalAddress != nil, localAddress.count == 4 || localAddress.count == 16
    else { return nil }
    let id: UInt8
    if let existing = localAddresses[localAddress] {
      id = existing
    } else {
      guard let free = (1...Int(UInt8.max)).first(where: {
        !localAddresses.values.contains(UInt8($0))
      }) else { return nil }
      id = UInt8(free)
      localAddresses[localAddress] = id
    }
    guard let nonce = drawNonce() else { return nil }
    return (nonce, id)
  }

  /// Mint the active half of a join using the source address's stable ID.
  /// Returns nil if the initial address is unknown or IDs or nonces run out.
  public mutating func joinInitiator(localAddress: [UInt8], backup: Bool = false)
    -> (handshake: MpJoinHandshake, addressId: UInt8)?
  {
    guard let parameters = joinParameters(localAddress: localAddress) else { return nil }
    return (
      MpJoinHandshake(
        localKey: localKey, peerKey: peerKey, peerToken: peerToken, nonce: parameters.nonce,
        addressId: parameters.addressId, backup: backup),
      parameters.addressId
    )
  }
  /// The token the peer joins against — derived from its key.
  public var peerToken: UInt32 {
    mptcpToken(peerKey, sha256: sha256)
  }

  /// Register one established subflow. Duplicates by exact tuple are
  /// idempotent — retransmitted handshakes and listener re-admission must
  /// not multiply identity.
  @discardableResult
  public mutating func attach(_ subflow: Subflow) -> Bool {
    guard !subflows.contains(where: {
      $0.local == subflow.local && $0.remote == subflow.remote
        && $0.localPort == subflow.localPort && $0.remotePort == subflow.remotePort
    }) else { return false }
    subflows.append(subflow)
    if let id = subflow.remoteAddressId {
      reactivatePeerAddress(id: id)
      var targets = currentPeerTargets[id] ?? []
      let target = PeerAdvertisement(address: subflow.remote, port: subflow.remotePort)
      if !targets.contains(target) { targets.append(target) }
      currentPeerTargets[id] = targets
      var addresses = peerAddresses[id] ?? []
      if !addresses.contains(subflow.remote) { addresses.append(subflow.remote) }
      peerAddresses[id] = addresses
    }
    return true
  }
  /// Addresses observed on joined paths for a peer ID, including NAT rewrites.
  public func observedPeerAddresses(for id: UInt8) -> [[UInt8]] {
    peerAddresses[id] ?? []
  }
  /// Authenticated advertisements for an ID, with omitted ports resolved
  /// against the subflow on which the advertisement arrived.
  public func advertisedPeerAddresses(for id: UInt8) -> [PeerAdvertisement] {
    peerAdvertisements[id] ?? []
  }
  mutating func recordPeerAdvertisement(
    id: UInt8, address: [UInt8], port: UInt16?, sourcePort: UInt16
  ) -> Bool {
    var advertisements = peerAdvertisements[id] ?? []
    guard advertisements.first.map({ $0.address == address }) ?? true else { return false }
    reactivatePeerAddress(id: id)
    let advertisement = PeerAdvertisement(address: address, port: port ?? sourcePort)
    if !advertisements.contains(advertisement) { advertisements.append(advertisement) }
    peerAdvertisements[id] = advertisements
    return true
  }
  private mutating func reactivatePeerAddress(id: UInt8) {
    // Keep withdrawal history, but start a new observation generation.
    if withdrawnPeerAddresses.remove(id) != nil { currentPeerTargets.removeValue(forKey: id) }
  }
  mutating func withdrawPeerAddress(id: UInt8) -> Bool {
    guard peerAddresses[id] != nil || peerAdvertisements[id] != nil,
      withdrawnPeerAddresses.insert(id).inserted
    else { return false }
    for target in (currentPeerTargets[id] ?? []) + (peerAdvertisements[id] ?? []) {
      withdrawnTargetAddresses.insert(target.address)
    }
    peerAdvertisements.removeValue(forKey: id)
    return true
  }
  /// Detach by exact tuple — subflow failure, MP_RST, or close.
  @discardableResult
  public mutating func detach(local: [UInt8], remote: [UInt8], localPort: UInt16, remotePort: UInt16) -> Bool {
    let before = subflows.count
    subflows.removeAll {
      $0.local == local && $0.remote == remote && $0.localPort == localPort
        && $0.remotePort == remotePort
    }
    return subflows.count != before
  }
  public var subflowCount: Int { subflows.count }
}

/// Registry for hosts holding multiple sessions: the token-indexed lookup
/// listeners actually consume. One host may serve many multipath sessions
/// on the same port; the registry fans the token out to the right one.
public struct MpSessionRegistry {
  private var entries: [UInt32: (localKey: UInt64, peerKey: UInt64)] = [:]
  public init() {}
  /// Register a session's token binding. False when the token collides —
  /// the session cannot be joined on this host until the collision
  /// resolves (RFC 8684 §3.2 leaves the host free to refuse).
  @discardableResult
  public mutating func register(_ session: MpSession) -> Bool {
    let token = session.receiverToken
    guard entries[token] == nil else { return false }
    entries[token] = (localKey: session.localKey, peerKey: session.peerKey)
    return true
  }
  public mutating func unregister(_ session: MpSession) {
    entries.removeValue(forKey: session.receiverToken)
  }
  /// The lookup closure in listener shape.
  public func lookup() -> (UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    let table = entries
    return { token in table[token] }
  }
  public var count: Int { entries.count }
}
