import TarwinNetIPv6
/// MP_CAPABLE handshake state machine (RFC 8684 §3.1) for the initiator of
/// the first subflow: composition glue binding the wire mechanics to the
/// kernel's SHA-256. The connection layer emits synOptionBody in its SYN,
/// feeds the responder's SYN/ACK option to receiveSynAck, and on success
/// emits ackOptionBody in the third handshake segment. Any violation —
/// missing or malformed option, crypto mismatch — is silent fallback to
/// plain TCP, never a connection failure.
///
/// The passive side is the listener composition's mirror of the same rules;
/// join handshakes (MP_JOIN) are separate composition.
public struct MpHandshake {
  public enum Outcome: Equatable {
    /// SYN not yet answered.
    case proposed
    /// Negotiated: keys exchanged, IDsns and tokens derivable.
    case capable(checksum: Bool)
    /// The peer does not speak MPTCP v1 or negotiation failed; the
    /// connection continues as plain TCP.
    case fallback
  }
  public private(set) var outcome = Outcome.proposed
  public let localKey: UInt64
  private let requireChecksum: Bool
  private var peerKey: UInt64?
  private var ackFlags: UInt8?
  /// The responder's MP_CAPABLE C bit (RFC 8684 §3.1): when set, the peer
  /// prohibits additional subflows to the source address it spoke from —
  /// a NAT or proxy in the path makes them useless or wrong. Captured from
  /// the SYN/ACK exactly as sent on the wire; composition enforces it in
  /// the session's join policy.
  public private(set) var peerProhibitsSourceJoins = false

  public init(key: UInt64, requireChecksum: Bool = false) {
    localKey = key
    self.requireChecksum = requireChecksum
  }

  private var synFlags: UInt8 {
    MpCapable.flagHmacSha256 | (requireChecksum ? MpCapable.flagChecksum : 0)
  }

  /// MP_CAPABLE body for the SYN: version 1, HMAC-SHA256 proposed, no keys.
  public func writeSynOption(to writer: inout PacketWriter) -> Bool {
    MpCapable(version: 1, flags: synFlags, senderKey: nil, receiverKey: nil, dataLevelLength: nil)
      .write(role: .syn, checksum: false, to: &writer)
  }

  /// Validate the responder's SYN/ACK option. Absent or invalid means
  /// fallback; a valid answer fixes the negotiated flags and captures the
  /// responder's key. Idempotent once decided.
  public mutating func receiveSynAck(option body: PacketBytes?) {
    guard outcome == .proposed else { return }
    guard let body, let reply = MpCapable.decode(body), reply.version == 1,
      let key = reply.senderKey, reply.receiverKey == nil,
      let flags = MpCapableNegotiation.ackFlags(syn: synFlags, synAck: reply.flags)
    else {
      outcome = .fallback
      return
    }
    peerKey = key
    ackFlags = flags
    peerProhibitsSourceJoins = reply.flags & MpCapable.flagNoSubflowsToSource != 0
    outcome = .capable(checksum: MpCapableNegotiation.checksumRequired(ackFlags: flags))
  }

  /// Whether negotiation completed and the third handshake segment owes
  /// this machine's key confirmation — exactly when `writeAckOption`
  /// writes, asked without writing.
  public var ackOptionOwed: Bool {
    guard case .capable = outcome, peerKey != nil, ackFlags != nil else { return false }
    return true
  }

  /// MP_CAPABLE body for the third handshake segment: both keys, the
  /// negotiated flags. Writes nothing unless negotiation completed.
  public func writeAckOption(to writer: inout PacketWriter) -> Bool {
    guard case .capable = outcome, let peerKey, let ackFlags else { return false }
    return MpCapable(
      version: 1, flags: ackFlags, senderKey: localKey, receiverKey: peerKey,
      dataLevelLength: nil
    ).write(role: .ack, checksum: false, to: &writer)
  }

  /// Repeat the key confirmation with the first data mapping.
  func writeFirstDataOption(
    length: UInt16, checksum: UInt16?, to writer: inout PacketWriter
  ) -> Bool {
    guard case .capable(let required) = outcome, let peerKey, let ackFlags,
      required == (checksum != nil)
    else { return false }
    return MpCapable(
      version: 1, flags: ackFlags, senderKey: localKey, receiverKey: peerKey,
      dataLevelLength: length, dataChecksum: checksum
    ).write(role: .ackWithData, checksum: required, to: &writer)
  }

  /// Key derivations, meaningful only once negotiated.
  public var localIdsn: UInt64? {
    guard case .capable = outcome else { return nil }
    return mptcpIdsn(localKey)
  }
  public var peerIdsn: UInt64? {
    guard case .capable = outcome, let peerKey else { return nil }
    return mptcpIdsn(peerKey)
  }
  /// Session-construction material once capable: both keys exactly as
  /// negotiated. nil before the SYN/ACK validates.
  public var sessionKeys: (localKey: UInt64, peerKey: UInt64)? {
    guard case .capable = outcome, let peerKey else { return nil }
    return (localKey: localKey, peerKey: peerKey)
  }
  public var localToken: UInt32? {
    guard case .capable = outcome else { return nil }
    return mptcpToken(localKey)
  }
  public var peerToken: UInt32? {
    guard case .capable = outcome, let peerKey else { return nil }
    return mptcpToken(peerKey)
  }
}

extension MpHandshake.Outcome {
  fileprivate var capable: Bool {
    if case .capable = self { return true }
    return false
  }
}

/// Passive side of the same negotiation: the listener's answer machine.
/// receiveSyn captures the initiator's proposal, synAckOptionBody emits
/// this host's key under exactly one shared crypto algorithm, and
/// receiveAck validates the third segment's echo of both keys. Fallback
/// mirrors the initiator: anything missing or invalid is plain TCP.
public struct MpResponder {
  public private(set) var outcome = MpHandshake.Outcome.proposed
  public let localKey: UInt64
  private var synFlags: UInt8?
  private var peerKey: UInt64?

  /// nil key means the listener does not speak multipath: outcome stays
  /// proposed and every emission is nil, which encodes no option at all.
  public init?(key: UInt64?) {
    guard let key else { return nil }
    localKey = key
  }

  /// Capture the SYN's MP_CAPABLE body. Absent/invalid means the connection
  /// will be plain TCP regardless of what the SYN/ACK carries — do not
  /// answer multipath to a host that cannot continue it.
  public mutating func receiveSyn(option body: PacketBytes?) {
    guard outcome == .proposed else { return }
    guard let body, let offer = MpCapable.decode(body), offer.version == 1,
      offer.senderKey == nil, offer.receiverKey == nil,
      offer.flags & MpCapable.flagHmacSha256 != 0
    else {
      outcome = .fallback
      return
    }
    synFlags = offer.flags
    peerProhibitsSourceJoins = offer.flags & MpCapable.flagNoSubflowsToSource != 0
  }

  /// The initiator's MP_CAPABLE C bit: it prohibits additional subflows to
  /// the source address it spoke from. Same enforcement as the initiator
  /// side — the session's join policy honors it either way.
  public private(set) var peerProhibitsSourceJoins = false

  /// MP_CAPABLE body for the SYN/ACK: this host's key, HMAC-SHA256 chosen,
  /// checksum bit when either side requires it.
  public func writeSynAckOption(to writer: inout PacketWriter) -> Bool {
    guard let synFlags, outcome == .proposed else { return false }
    var flags = MpCapable.flagHmacSha256
    if synFlags & MpCapable.flagChecksum != 0 { flags |= MpCapable.flagChecksum }
    return MpCapable(
      version: 1, flags: flags, senderKey: localKey, receiverKey: nil, dataLevelLength: nil
    ).write(role: .synAck, checksum: false, to: &writer)
  }

  /// Validate the final ACK's echo: both keys present, the receiver key
  /// exactly ours, flags consistent with the negotiation. Anything else
  /// falls back — the connection is plain TCP from here.
  public mutating func receiveAck(option body: PacketBytes?) {
    guard outcome == .proposed, synFlags != nil else { return }
    guard let body, let confirm = MpCapable.decode(body), confirm.version == 1,
      confirm.senderKey != nil, confirm.receiverKey == localKey,
      let synFlags,
      let negotiated = MpCapableNegotiation.ackFlags(syn: synFlags, synAck: synAckFlags),
      confirm.flags == negotiated
    else {
      outcome = .fallback
      return
    }
    peerKey = confirm.senderKey
    outcome = .capable(checksum: MpCapableNegotiation.checksumRequired(ackFlags: negotiated))
  }

  /// The first data may repeat the confirmed MP_CAPABLE after admission.
  func verifiesRepeatedAck(_ option: MpCapable) -> Bool {
    guard case .capable = outcome, let peerKey, let synFlags,
      let negotiated = MpCapableNegotiation.ackFlags(syn: synFlags, synAck: synAckFlags)
    else { return false }
    return option.version == 1 && option.flags == negotiated
      && option.senderKey == peerKey && option.receiverKey == localKey
  }

  private var synAckFlags: UInt8 {
    var flags = MpCapable.flagHmacSha256
    if let synFlags, synFlags & MpCapable.flagChecksum != 0 { flags |= MpCapable.flagChecksum }
    return flags
  }

  public var localIdsn: UInt64? {
    guard case .capable = outcome else { return nil }
    return mptcpIdsn(localKey)
  }
  public var peerIdsn: UInt64? {
    guard case .capable = outcome, let peerKey else { return nil }
    return mptcpIdsn(peerKey)
  }
  public var localToken: UInt32? {
    guard case .capable = outcome else { return nil }
    return mptcpToken(localKey)
  }
  public var peerToken: UInt32? {
    guard case .capable = outcome, let peerKey else { return nil }
    return mptcpToken(peerKey)
  }
  /// Session-construction material once capable: both keys exactly as
  /// negotiated. nil before the third handshake segment validates.
  public var sessionKeys: (localKey: UInt64, peerKey: UInt64)? {
    guard case .capable = outcome, let peerKey else { return nil }
    return (localKey: localKey, peerKey: peerKey)
  }
}

/// MP_JOIN initiation for an additional subflow (RFC 8684 §3.2): the
/// initiator proves the session keys without re-exchanging them. The SYN
/// carries the peer token (from the first subflow's negotiation) and a
/// fresh nonce; the SYN/ACK HMAC proves the responder holds both keys;
/// the final ACK carries the initiator's own proof. HMAC comparison is
/// exact-wire — anything else is failure, and unlike MP_CAPABLE a failed
/// join is a closed subflow, not a fallback: the RST is the caller's.
public struct MpJoinHandshake {
  public enum Outcome: Equatable {
    case proposed
    /// Authenticated: both sides proved key possession, nonces exchanged.
    case joined(peerNonce: UInt32)
    /// Authentication failed or the peer does not join: close the subflow.
    case failed
  }
  public private(set) var outcome = Outcome.proposed
  public let addressId: UInt8, backup: Bool
  private let localKey: UInt64, peerKey: UInt64, peerToken: UInt32, nonce: UInt32
  /// Session keys the join was minted from — composition correlates the
  /// validated subflow to its session through exactly this.
  public var sessionKeys: (localKey: UInt64, peerKey: UInt64) {
    (localKey: localKey, peerKey: peerKey)
  }
  /// The responder's advertised address id, captured from the SYN/ACK's
  /// MP_JOIN once authentication succeeds. nil while the join is proposed
  /// or failed — a rejected handshake publishes no addressing facts.
  public private(set) var peerAddressId: UInt8?

  /// peerKey/peerToken come from the first subflow: the token validates
  /// against the key exactly — composition must not mix sessions.
  public init(
    localKey: UInt64, peerKey: UInt64, peerToken: UInt32, nonce: UInt32,
    addressId: UInt8, backup: Bool = false
  ) {
    self.localKey = localKey
    self.peerKey = peerKey
    self.peerToken = peerToken
    self.nonce = nonce
    self.addressId = addressId
    self.backup = backup
  }

  public func writeSynOption(to writer: inout PacketWriter) -> Bool {
    MpJoin(
      backup: backup, addressId: addressId, receiverToken: peerToken, senderNonce: nonce,
      mac: MpTruncatedMac()
    ).write(role: .syn, to: &writer)
  }

  /// Validate the SYN/ACK: the truncated HMAC must be exactly the proof
  /// over both keys and nonces in the responder's order (key-B, key-A,
  /// nonce-B, nonce-A per RFC 8684 §3.2). The responder's nonce is captured
  /// for the ACK's own proof.
  public mutating func receiveSynAck(option body: PacketBytes?) {
    guard outcome == .proposed else { return }
    guard let body, let reply = MpJoin.decode(body), reply.mac.count == 8,
      let peerNonce = reply.senderNonce
    else {
      outcome = .failed
      return
    }
    // Responder proof: HMAC(key=(B,A), msg=(nonce-B, nonce-A)) — here the
    // responder is key-B/own and we are key-A/peer from its perspective.
    let expect = mpJoinHmac(
      ownKey: peerKey, peerKey: localKey, ownNonce: peerNonce, peerNonce: nonce)
    guard MpTruncatedMac(leading: 8, of: expect) == reply.mac else {
      outcome = .failed
      return
    }
    peerAddressId = reply.addressId
    outcome = .joined(peerNonce: peerNonce)
  }

  /// Whether the join completed and the final ACK owes the initiator's
  /// proof — exactly when `writeAckOption` writes, asked without writing.
  public var ackOptionOwed: Bool {
    guard case .joined = outcome else { return false }
    return true
  }

  /// The final ACK: HMAC(key=(A,B), msg=(nonce-A, nonce-B)) truncated to
  /// 160 bits — the initiator's proof.
  public func writeAckOption(to writer: inout PacketWriter) -> Bool {
    guard case .joined(let peerNonce) = outcome else { return false }
    let hmac = mpJoinHmac(
      ownKey: localKey, peerKey: peerKey, ownNonce: nonce, peerNonce: peerNonce)
    return MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
      mac: MpTruncatedMac(leading: 20, of: hmac)
    ).write(role: .ack, to: &writer)
  }
}

/// Passive side of MP_JOIN (RFC 8684 §3.2): the listener half of a new
/// subflow for a session this host already holds. The composition resolves
/// the SYN's receiver token against its session registry and hands the
/// keys here; everything cryptographic is validated before the subflow
/// may carry data. Like MpResponder, failure never resets the subflow —
/// it is simply never admitted.
public struct MpJoinResponder {
  public enum Outcome: Equatable {
    case proposed
    /// The peer proved possession of the session keys: the subflow is up.
    case joined
    /// Validation failed: token unknown to composition, malformed option,
    /// or HMAC mismatch. The listener treats the SYN as plain noise.
    case failed
  }
  public private(set) var outcome = Outcome.proposed
  public let localKey: UInt64, peerKey: UInt64
  private let nonce: UInt32, addressId: UInt8, backup: Bool
  private var peerNonce: UInt32?
  private var peerAddressId: UInt8 = 0
  /// The initiator's backup request from the SYN: it asks that this
  /// subflow be treated as backup for data WE send (RFC 8684 §3.2).
  /// Composition feeds it to the session scheduler at attach time.
  public private(set) var peerBackup = false

  /// Keys come from the session registry entry the receiver token resolved
  /// to — composition validates token/key consistency at lookup time, so
  /// here the token check is purely wire-level. `nonce` must be fresh
  /// unpredictable material per subflow (same entropy class as ISS).
  public init(localKey: UInt64, peerKey: UInt64, nonce: UInt32, addressId: UInt8, backup: Bool = false) {
    self.localKey = localKey
    self.peerKey = peerKey
    self.nonce = nonce
    self.addressId = addressId
    self.backup = backup
  }

  /// Capture the SYN's MP_JOIN. Must be the SYN form exactly: token present,
  /// nonce present, and matching this session's token.
  public mutating func receiveSyn(option body: PacketBytes?) {
    guard outcome == .proposed else { return }
    guard let body, let join = MpJoin.decode(body),
      let token = join.receiverToken, let peerNonce = join.senderNonce,
      token == mptcpToken(localKey)
    else {
      outcome = .failed
      return
    }
    self.peerNonce = peerNonce
    peerAddressId = join.addressId
    peerBackup = join.backup
  }

  /// MP_JOIN body for the SYN/ACK: this host's truncated HMAC proof and
  /// nonce. Writes nothing before a valid SYN — no answer to noise.
  public func writeSynAckOption(to writer: inout PacketWriter) -> Bool {
    guard outcome == .proposed, let peerNonce else { return false }
    let hmac = mpJoinHmac(
      ownKey: localKey, peerKey: peerKey, ownNonce: nonce, peerNonce: peerNonce)
    return MpJoin(
      backup: backup, addressId: addressId, receiverToken: nil, senderNonce: nonce,
      mac: MpTruncatedMac(leading: 8, of: hmac)
    ).write(role: .synAck, to: &writer)
  }

  /// Validate the final ACK's 160-bit proof: HMAC over the initiator's key
  /// order and nonces. Mismatch fails closed — the subflow never admits.
  public mutating func receiveAck(option body: PacketBytes?) {
    guard outcome == .proposed, peerNonce != nil else { return }
    outcome = verifiesAck(option: body) ? .joined : .failed
  }

  /// Validate retransmitted proofs after the responder has joined.
  func verifiesAck(option body: PacketBytes?) -> Bool {
    guard let body, let join = MpJoin.decode(body), join.mac.count == 20,
      let peerNonce
    else { return false }
    let expect = mpJoinHmac(
      ownKey: peerKey, peerKey: localKey, ownNonce: peerNonce, peerNonce: nonce)
    return MpTruncatedMac(leading: 20, of: expect) == join.mac
  }

  /// The initiator's advertised address id, for the session's removal
  /// signalling once MP_RST/ADD_ADDR composition lands.
  public var initiatorAddressId: UInt8 { peerAddressId }

  /// This responder's own address id — the one it advertises in the
  /// SYN/ACK. The session records it as the subflow's local id exactly as
  /// the peer will echo it in REMOVE_ADDR or MP_PRIO.
  public var responderAddressId: UInt8 { addressId }
}
