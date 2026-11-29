/// MPTCP session composition (RFC 8684): the object above the subflows
/// that owns the session's keys, tokens and data planes. One session is
/// born when a connection negotiates MP_CAPABLE; it correlates every later
/// MP_JOIN — passive through the token lookup it hands to listeners,
/// active through the join handshakes it mints — and tracks the subflow
/// set by wire tuple and address identifier.
///
/// Data-plane scheduling across subflows is deliberately NOT here yet:
/// the first subflow runs the linear plane inside TcpConnection, and the
/// session takes over mapping arithmetic when the scheduler integration
/// lands. This type is the registry and cryptographic correlation root
/// that integration builds on.
public struct MpSession {
  /// One subflow's identity within the session.
  public struct Subflow: Equatable {
    /// Wire tuple identity: interface epoch-qualified 5-tuple hash is the
    /// composition's business — here the tuple itself, exactly as the
    /// listener/connector produced it.
    public let local: [UInt8], remote: [UInt8]
    public let localPort: UInt16, remotePort: UInt16
    /// Address identifiers from the join exchange, nil on the first
    /// subflow (which has none — RFC 8684 §3.4.1 implicit addressing).
    public let localAddressId: UInt8?, remoteAddressId: UInt8?
    /// True when this host initiated the join.
    public let active: Bool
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
