/// MPTCP session composition (RFC 8684): the object above the subflows
/// that owns the session's keys, tokens and address state. One session is
/// born when a connection negotiates MP_CAPABLE; it correlates every later
/// MP_JOIN — passive through its token, active through the join
/// handshakes it mints — and tracks the subflow set by wire tuple and
/// address identifier.
///
/// The pipe owns data-plane scheduling; this type retains the session's
/// cryptographic state and address-to-subflow correlation.
///
/// Allocation-free (decision NET-056): subflows, local address
/// identifiers, what is known of the peer's addresses and the addresses it
/// withdrew are records in words the owner supplies and passes to every
/// operation; the words' length is the bound. The owner may replace them
/// by longer storage that starts with the same words. A session has a
/// handful of subflows and addresses, so a record is found by walking
/// them. `MpSession` is the growing form.

/// One subflow's identity within a session.
public struct MpSubflowTuple: Equatable {
  /// The wire tuple, exactly as the listener or connector produced it.
  public let local: NetAddress, remote: NetAddress
  public let localPort: UInt16, remotePort: UInt16
  /// Address identifiers from the join exchange; the initial subflow
  /// uses the implicit ID zero. Nil means the caller has no join metadata.
  public let localAddressId: UInt8?, remoteAddressId: UInt8?
  /// True when this host initiated the join.
  public let active: Bool

  public init(
    local: NetAddress, remote: NetAddress, localPort: UInt16, remotePort: UInt16,
    localAddressId: UInt8?, remoteAddressId: UInt8?, active: Bool
  ) {
    self.local = local
    self.remote = remote
    self.localPort = localPort
    self.remotePort = remotePort
    self.localAddressId = localAddressId
    self.remoteAddressId = remoteAddressId
    self.active = active
  }
}

public struct MpSessionTable {
  public enum Role { case initiator, responder }

  public let role: Role
  public let localKey: UInt64, peerKey: UInt64
  /// The MP_CAPABLE checksum decision applies to every subflow.
  public let checksumRequired: Bool
  private let nonceSeed: UInt64
  /// Nonces drawn so far.
  private var nonceDraws: UInt64 = 0
  private var initialLocal: NetAddress?
  private var restrictedSource: NetAddress?
  private var restrictedPort: UInt16 = 0
  /// Peer address identifiers currently withdrawn, one bit each.
  private var withdrawn0: UInt64 = 0, withdrawn1: UInt64 = 0
  private var withdrawn2: UInt64 = 0, withdrawn3: UInt64 = 0
  /// A withdrawn address could not be recorded: every address is treated
  /// as withdrawn from then on.
  private var historyLost = false
  /// A target record was dropped for room: the next withdrawal cannot
  /// know every address it withdraws.
  private var targetsLost = false
  /// Records in use, the first `recordCount` of the words.
  public private(set) var recordCount = 0
  public private(set) var subflowCount = 0

  /// Words of one record: kind (bits 0..7), address identifier (8..15),
  /// flags (16..23), second identifier (24..31), port (32..47), second
  /// port (48..63); then an address in two words and a second address in
  /// two. A subflow is its local then its remote side; every other kind
  /// uses the first address and port only.
  public static var recordWords: Int { 5 }
  /// Words holding `records` records.
  public static func storageWords(records: Int) -> Int { records * recordWords }

  private enum Kind: UInt64 {
    case subflow = 1
    /// A local address and its identifier.
    case local
    /// An address seen on a joined path of a peer identifier, NAT
    /// rewrites included.
    case observed
    /// An authenticated ADD_ADDR.
    case advertised
    /// A remote address and port a live subflow of a peer identifier used
    /// since the identifier was last withdrawn.
    case target
    /// An address the peer withdrew at some time.
    case history
  }

  private struct Record {
    var kind: Kind
    var id: UInt8 = 0
    var address: NetAddress
    var port: UInt16 = 0
    var second = NetAddress(v4: 0)
    var secondPort: UInt16 = 0
    var secondId: UInt8 = 0
    var hasId = false, hasSecondId = false, active = false
  }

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

  // MARK: Records

  private func capacity(_ words: UnsafeMutableBufferPointer<UInt64>) -> Int {
    let capacity = words.count / Self.recordWords
    precondition(recordCount <= capacity, "records are not this session's storage")
    return capacity
  }

  private func record(_ index: Int, _ words: UnsafeMutableBufferPointer<UInt64>) -> Record {
    let at = index * Self.recordWords
    let meta = words[at]
    // Invariant: only `store` writes records, with a kind of the enum.
    var record = Record(
      kind: Kind(rawValue: meta & 0xff) ?? .history,
      address: meta & (1 << 16) != 0
        ? NetAddress(v6High: words[at + 1], low: words[at + 2])
        : NetAddress(v4: UInt32(truncatingIfNeeded: words[at + 1] >> 32)))
    record.id = UInt8(truncatingIfNeeded: meta >> 8)
    record.second = meta & (1 << 17) != 0
      ? NetAddress(v6High: words[at + 3], low: words[at + 4])
      : NetAddress(v4: UInt32(truncatingIfNeeded: words[at + 3] >> 32))
    record.active = meta & (1 << 18) != 0
    record.hasId = meta & (1 << 19) != 0
    record.hasSecondId = meta & (1 << 20) != 0
    record.secondId = UInt8(truncatingIfNeeded: meta >> 24)
    record.port = UInt16(truncatingIfNeeded: meta >> 32)
    record.secondPort = UInt16(truncatingIfNeeded: meta >> 48)
    return record
  }

  private func store(_ record: Record, _ index: Int, _ words: UnsafeMutableBufferPointer<UInt64>) {
    let at = index * Self.recordWords
    var meta = record.kind.rawValue | UInt64(record.id) << 8 | UInt64(record.secondId) << 24
    meta |= UInt64(record.port) << 32 | UInt64(record.secondPort) << 48
    if record.address.isV6 { meta |= 1 << 16 }
    if record.second.isV6 { meta |= 1 << 17 }
    if record.active { meta |= 1 << 18 }
    if record.hasId { meta |= 1 << 19 }
    if record.hasSecondId { meta |= 1 << 20 }
    words[at] = meta
    words[at + 1] = record.address.high
    words[at + 2] = record.address.low
    words[at + 3] = record.second.high
    words[at + 4] = record.second.low
  }

  /// False when the words are full.
  private mutating func append(_ record: Record, _ words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard recordCount < capacity(words) else { return false }
    store(record, recordCount, words)
    recordCount += 1
    return true
  }

  /// Remove one record, keeping the order of the rest.
  private mutating func remove(_ index: Int, _ words: UnsafeMutableBufferPointer<UInt64>) {
    var at = (index + 1) * Self.recordWords
    let end = recordCount * Self.recordWords
    while at < end {
      words[at - Self.recordWords] = words[at]
      at += 1
    }
    recordCount -= 1
  }

  /// The first record of a kind matching every given field.
  private func find(
    _ kind: Kind, id: UInt8? = nil, address: NetAddress? = nil, port: UInt16? = nil,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    _ = capacity(words)
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      if held.kind == kind, id == nil || id == held.id, address == nil || address == held.address,
        port == nil || port == held.port
      {
        return index
      }
      index += 1
    }
    return nil
  }

  private func isWithdrawn(_ id: UInt8) -> Bool {
    let bit: UInt64 = 1 << UInt64(id & 63)
    switch id >> 6 {
    case 0: return withdrawn0 & bit != 0
    case 1: return withdrawn1 & bit != 0
    case 2: return withdrawn2 & bit != 0
    default: return withdrawn3 & bit != 0
    }
  }

  private mutating func setWithdrawn(_ id: UInt8, _ value: Bool) {
    let bit: UInt64 = 1 << UInt64(id & 63)
    func apply(_ word: inout UInt64) { word = value ? word | bit : word & ~bit }
    switch id >> 6 {
    case 0: apply(&withdrawn0)
    case 1: apply(&withdrawn1)
    case 2: apply(&withdrawn2)
    default: apply(&withdrawn3)
    }
  }

  // MARK: Keys and nonces

  /// The token remote peers use to join this session, per RFC 8684 §3.1:
  /// the most significant 32 bits of the SHA-256 of this host's key.
  public var receiverToken: UInt32 { mptcpToken(localKey) }
  public var localIdsn: UInt64 { mptcpIdsn(localKey) }
  public var peerIdsn: UInt64 { mptcpIdsn(peerKey) }
  /// The token the peer joins against — derived from its key.
  public var peerToken: UInt32 { mptcpToken(peerKey) }

  /// The session's keys when `token` is its receiver token. The token is
  /// derived from the key, never stored independently.
  public func keys(forToken token: UInt32) -> (localKey: UInt64, peerKey: UInt64)? {
    token == receiverToken ? (localKey: localKey, peerKey: peerKey) : nil
  }

  /// Draw a single-use nonce: the draw's number under a keyed permutation
  /// of the 32-bit values (a Feistel network whose round function is
  /// SHA-256 over the seed and both keys), so no nonce repeats within a
  /// session and none is kept. The injected seed must be private,
  /// independent and of cryptographic quality. Nil once every value is
  /// used.
  public mutating func drawNonce() -> UInt32? {
    guard nonceDraws <= UInt64(UInt32.max) else { return nil }
    var left = UInt16(truncatingIfNeeded: nonceDraws >> 16)
    var right = UInt16(truncatingIfNeeded: nonceDraws)
    nonceDraws += 1
    var round: UInt8 = 0
    while round < 8 {
      var hash = Sha256()
      hash.update(quad: nonceSeed)
      hash.update(quad: localKey)
      hash.update(quad: peerKey)
      hash.update(round)
      hash.update(word: right)
      hash.update(quad: nonceSeed)
      let mixed = left ^ UInt16(truncatingIfNeeded: hash.finish().long(at: 0))
      left = right
      right = mixed
      round += 1
    }
    return UInt32(left) << 16 | UInt32(right)
  }

  // MARK: Local addresses

  /// Register the initial subflow's local address, whose implicit ID is
  /// zero. False for a second, different address and when the words are
  /// full.
  @discardableResult
  public mutating func setInitialLocalAddress(
    _ address: NetAddress, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    if let initialLocal { return initialLocal == address }
    guard append(Record(kind: .local, address: address), words) else { return false }
    initialLocal = address
    return true
  }

  /// Bind an identifier to a local address before a join uses it. False
  /// when either is bound otherwise.
  public mutating func reserveLocalAddress(
    _ address: NetAddress, id: UInt8, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard initialLocal != nil else { return false }
    if let known = find(.local, address: address, words) { return record(known, words).id == id }
    guard id != 0, find(.local, id: id, words) == nil else { return false }
    return append(Record(kind: .local, id: id, address: address), words)
  }

  /// The lowest identifier above zero no local address has.
  private func freeLocalId(_ words: UnsafeMutableBufferPointer<UInt64>) -> UInt8? {
    var used0: UInt64 = 1, used1: UInt64 = 0, used2: UInt64 = 0, used3: UInt64 = 0
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      index += 1
      guard held.kind == .local else { continue }
      let bit: UInt64 = 1 << UInt64(held.id & 63)
      switch held.id >> 6 {
      case 0: used0 |= bit
      case 1: used1 |= bit
      case 2: used2 |= bit
      default: used3 |= bit
      }
    }
    if used0 != .max { return UInt8((~used0).trailingZeroBitCount) }
    if used1 != .max { return UInt8(64 + (~used1).trailingZeroBitCount) }
    if used2 != .max { return UInt8(128 + (~used2).trailingZeroBitCount) }
    if used3 != .max { return UInt8(192 + (~used3).trailingZeroBitCount) }
    return nil
  }

  /// The nonce and the address identifier for a join from `localAddress`:
  /// its stable identifier, or the lowest free one. Nil when the initial
  /// address is unknown, or identifiers, nonces or the words run out.
  public mutating func joinParameters(
    localAddress: NetAddress, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> (nonce: UInt32, addressId: UInt8)? {
    guard initialLocal != nil else { return nil }
    let id: UInt8
    if let known = find(.local, address: localAddress, words) {
      id = record(known, words).id
    } else {
      guard let free = freeLocalId(words),
        append(Record(kind: .local, id: free, address: localAddress), words)
      else { return nil }
      id = free
    }
    guard let nonce = drawNonce() else { return nil }
    return (nonce, id)
  }

  /// Mint the active half of a join using the source address's stable ID.
  public mutating func joinInitiator(
    localAddress: NetAddress, backup: Bool = false, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> (handshake: MpJoinHandshake, addressId: UInt8)? {
    guard let parameters = joinParameters(localAddress: localAddress, words) else { return nil }
    return (
      MpJoinHandshake(
        localKey: localKey, peerKey: peerKey, peerToken: peerToken, nonce: parameters.nonce,
        addressId: parameters.addressId, backup: backup),
      parameters.addressId
    )
  }

  // MARK: Peer addresses

  /// Refuse joins from the peer's own initial source.
  public mutating func restrictPeerSourceJoins(address: NetAddress, port: UInt16) {
    restrictedSource = address
    restrictedPort = port
  }

  /// Whether a join from this source may attach. An address the peer
  /// withdrew is admitted only with the exact port of a live identifier's
  /// subflow or of an advertisement: NAT can map another live ID to the
  /// same address.
  public func permitsPeerJoin(
    address: NetAddress, port: UInt16, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    if restrictedSource == address, restrictedPort == port { return false }
    guard historyLost || find(.history, address: address, words) != nil else { return true }
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      index += 1
      guard held.address == address, held.port == port else { continue }
      if held.kind == .advertised || (held.kind == .target && !isWithdrawn(held.id)) { return true }
    }
    return false
  }

  /// Keep withdrawal history, but start a new observation generation.
  private mutating func reactivate(_ id: UInt8, _ words: UnsafeMutableBufferPointer<UInt64>) {
    guard isWithdrawn(id) else { return }
    setWithdrawn(id, false)
    while let stale = find(.target, id: id, words) { remove(stale, words) }
  }

  /// Target records a reactivation of `id` would free.
  private func staleTargets(_ id: UInt8, _ words: UnsafeMutableBufferPointer<UInt64>) -> Int {
    guard isWithdrawn(id) else { return 0 }
    var count = 0
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      if held.kind == .target, held.id == id { count += 1 }
      index += 1
    }
    return count
  }

  /// Register one established subflow. Duplicates by exact tuple are
  /// refused — retransmitted handshakes and listener re-admission must
  /// not multiply identity — and so is a subflow the words cannot hold.
  /// When they are full, what the subflow shows of its peer identifier's
  /// address replaces the oldest such record of the same identifier.
  @discardableResult
  public mutating func attach(
    _ subflow: MpSubflowTuple, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard index(of: subflow.local, subflow.remote, subflow.localPort, subflow.remotePort, words) == nil
    else { return false }
    var needed = 1
    var addTarget = false, addObserved = false
    var replaceTarget = false, replaceObserved = false
    let free = capacity(words) - recordCount
    if let id = subflow.remoteAddressId {
      addTarget = isWithdrawn(id)
        || find(.target, id: id, address: subflow.remote, port: subflow.remotePort, words) == nil
      addObserved = find(.observed, id: id, address: subflow.remote, words) == nil
      needed += (addTarget ? 1 : 0) + (addObserved ? 1 : 0)
      needed -= staleTargets(id, words)
      if needed > free, addObserved, find(.observed, id: id, words) != nil {
        replaceObserved = true
        needed -= 1
      }
      if needed > free, addTarget, !isWithdrawn(id), find(.target, id: id, words) != nil {
        replaceTarget = true
        needed -= 1
      }
    }
    guard needed <= free else { return false }
    if let id = subflow.remoteAddressId {
      reactivate(id, words)
      if replaceObserved, let oldest = find(.observed, id: id, words) { remove(oldest, words) }
      if replaceTarget, let oldest = find(.target, id: id, words) {
        remove(oldest, words)
        targetsLost = true
      }
    }
    var held = Record(kind: .subflow, address: subflow.local)
    held.port = subflow.localPort
    held.second = subflow.remote
    held.secondPort = subflow.remotePort
    held.active = subflow.active
    if let id = subflow.localAddressId {
      held.id = id
      held.hasId = true
    }
    if let id = subflow.remoteAddressId {
      held.secondId = id
      held.hasSecondId = true
    }
    _ = append(held, words)
    subflowCount += 1
    if let id = subflow.remoteAddressId {
      if addTarget {
        var target = Record(kind: .target, id: id, address: subflow.remote)
        target.port = subflow.remotePort
        _ = append(target, words)
      }
      if addObserved { _ = append(Record(kind: .observed, id: id, address: subflow.remote), words) }
    }
    return true
  }

  private func index(
    of local: NetAddress, _ remote: NetAddress, _ localPort: UInt16, _ remotePort: UInt16,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Int? {
    _ = capacity(words)
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      if held.kind == .subflow, held.address == local, held.second == remote,
        held.port == localPort, held.secondPort == remotePort
      {
        return index
      }
      index += 1
    }
    return nil
  }

  /// Detach by exact tuple — subflow failure, MP_RST, or close.
  @discardableResult
  public mutating func detach(
    local: NetAddress, remote: NetAddress, localPort: UInt16, remotePort: UInt16,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard let known = index(of: local, remote, localPort, remotePort, words) else { return false }
    remove(known, words)
    subflowCount -= 1
    return true
  }

  /// The attached subflows, in the order they attached.
  public func forEachSubflow(
    _ words: UnsafeMutableBufferPointer<UInt64>, _ body: (MpSubflowTuple) -> Void
  ) {
    _ = capacity(words)
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      index += 1
      guard held.kind == .subflow else { continue }
      body(
        MpSubflowTuple(
          local: held.address, remote: held.second, localPort: held.port,
          remotePort: held.secondPort, localAddressId: held.hasId ? held.id : nil,
          remoteAddressId: held.hasSecondId ? held.secondId : nil, active: held.active))
    }
  }

  /// Addresses observed on joined paths for a peer ID, including NAT
  /// rewrites, first seen first.
  public func forEachObservedPeerAddress(
    for id: UInt8, _ words: UnsafeMutableBufferPointer<UInt64>, _ body: (NetAddress) -> Void
  ) {
    _ = capacity(words)
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      index += 1
      if held.kind == .observed, held.id == id { body(held.address) }
    }
  }

  /// Authenticated advertisements for an ID, with omitted ports resolved
  /// against the subflow on which the advertisement arrived.
  public func forEachAdvertisedPeerAddress(
    for id: UInt8, _ words: UnsafeMutableBufferPointer<UInt64>,
    _ body: (NetAddress, UInt16) -> Void
  ) {
    _ = capacity(words)
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      index += 1
      if held.kind == .advertised, held.id == id { body(held.address, held.port) }
    }
  }

  /// Take an authenticated ADD_ADDR. False when the identifier is already
  /// advertised with another address and when the words are full.
  public mutating func recordPeerAdvertisement(
    id: UInt8, address: NetAddress, port: UInt16?, sourcePort: UInt16,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    if let first = find(.advertised, id: id, words), record(first, words).address != address {
      return false
    }
    let resolved = port ?? sourcePort
    let known = find(.advertised, id: id, address: address, port: resolved, words) != nil
    guard known || recordCount - staleTargets(id, words) < capacity(words) else { return false }
    reactivate(id, words)
    if !known {
      var advertised = Record(kind: .advertised, id: id, address: address)
      advertised.port = resolved
      _ = append(advertised, words)
    }
    return true
  }

  /// Take a REMOVE_ADDR for one identifier. False when nothing is known of
  /// it or it is already withdrawn. Its advertisements go; the addresses
  /// they and its subflows used are remembered as withdrawn. When one
  /// cannot be remembered, every address counts as withdrawn from then on
  /// and joins only with a port the session can vouch for.
  public mutating func withdrawPeerAddress(
    id: UInt8, _ words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    guard find(.observed, id: id, words) != nil || find(.advertised, id: id, words) != nil,
      !isWithdrawn(id)
    else { return false }
    setWithdrawn(id, true)
    if targetsLost { historyLost = true }
    var index = 0
    while index < recordCount {
      let held = record(index, words)
      guard held.id == id, held.kind == .advertised || held.kind == .target else {
        index += 1
        continue
      }
      let remembered = find(.history, address: held.address, words) != nil
      if held.kind == .advertised {
        if remembered {
          remove(index, words)
          continue
        }
        store(Record(kind: .history, address: held.address), index, words)
      } else if !remembered, !append(Record(kind: .history, address: held.address), words) {
        historyLost = true
      }
      index += 1
    }
    return true
  }
}
