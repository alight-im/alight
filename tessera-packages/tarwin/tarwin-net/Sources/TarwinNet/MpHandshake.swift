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

  public init(key: UInt64, requireChecksum: Bool = false) {
    localKey = key
    self.requireChecksum = requireChecksum
  }

  private var synFlags: UInt8 {
    MpCapable.flagHmacSha256 | (requireChecksum ? MpCapable.flagChecksum : 0)
  }

  /// MP_CAPABLE body for the SYN: version 1, HMAC-SHA256 proposed, no keys.
  public func synOptionBody() -> [UInt8] {
    MpCapable(version: 1, flags: synFlags, senderKey: nil, receiverKey: nil, dataLevelLength: nil)
      .encode(role: .syn, checksum: false)
  }

  /// Validate the responder's SYN/ACK option. Absent or invalid means
  /// fallback; a valid answer fixes the negotiated flags and captures the
  /// responder's key. Idempotent once decided.
  public mutating func receiveSynAck(_ body: ArraySlice<UInt8>?) {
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
    outcome = .capable(checksum: MpCapableNegotiation.checksumRequired(ackFlags: flags))
  }

  /// MP_CAPABLE body for the third handshake segment: both keys, the
  /// negotiated flags. nil unless negotiation completed.
  public func ackOptionBody() -> [UInt8]? {
    guard case .capable = outcome, let peerKey, let ackFlags else { return nil }
    return MpCapable(
      version: 1, flags: ackFlags, senderKey: localKey, receiverKey: peerKey,
      dataLevelLength: nil
    ).encode(role: .ack, checksum: false)
  }

  /// Key derivations, meaningful only once negotiated.
  public var localIdsn: UInt64? {
    guard case .capable = outcome else { return nil }
    return TarwinNet.mptcpIdsn(localKey, sha256: TarwinNet.sha256)
  }
  public var peerIdsn: UInt64? {
    guard case .capable = outcome, let peerKey else { return nil }
    return TarwinNet.mptcpIdsn(peerKey, sha256: TarwinNet.sha256)
  }
  public var localToken: UInt32? {
    guard case .capable = outcome else { return nil }
    return TarwinNet.mptcpToken(localKey, sha256: TarwinNet.sha256)
  }
  public var peerToken: UInt32? {
    guard case .capable = outcome, let peerKey else { return nil }
    return TarwinNet.mptcpToken(peerKey, sha256: TarwinNet.sha256)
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
  public mutating func receiveSyn(_ body: ArraySlice<UInt8>?) {
    guard outcome == .proposed else { return }
    guard let body, let offer = MpCapable.decode(body), offer.version == 1,
      offer.senderKey == nil, offer.receiverKey == nil,
      offer.flags & MpCapable.flagHmacSha256 != 0
    else {
      outcome = .fallback
      return
    }
    synFlags = offer.flags
  }

  /// MP_CAPABLE body for the SYN/ACK: this host's key, HMAC-SHA256 chosen,
  /// checksum bit when either side requires it.
  public func synAckOptionBody() -> [UInt8]? {
    guard let synFlags, outcome == .proposed else { return nil }
    var flags = MpCapable.flagHmacSha256
    if synFlags & MpCapable.flagChecksum != 0 { flags |= MpCapable.flagChecksum }
    return MpCapable(
      version: 1, flags: flags, senderKey: localKey, receiverKey: nil, dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
  }

  /// Validate the final ACK's echo: both keys present, the receiver key
  /// exactly ours, flags consistent with the negotiation. Anything else
  /// falls back — the connection is plain TCP from here.
  public mutating func receiveAck(_ body: ArraySlice<UInt8>?) {
    guard outcome == .proposed, synFlags != nil else { return }
    guard let body, let confirm = MpCapable.decode(body),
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

  private var synAckFlags: UInt8 {
    var flags = MpCapable.flagHmacSha256
    if let synFlags, synFlags & MpCapable.flagChecksum != 0 { flags |= MpCapable.flagChecksum }
    return flags
  }

  public var localIdsn: UInt64? {
    guard case .capable = outcome else { return nil }
    return TarwinNet.mptcpIdsn(localKey, sha256: TarwinNet.sha256)
  }
  public var peerIdsn: UInt64? {
    guard case .capable = outcome, let peerKey else { return nil }
    return TarwinNet.mptcpIdsn(peerKey, sha256: TarwinNet.sha256)
  }
  public var localToken: UInt32? {
    guard case .capable = outcome else { return nil }
    return TarwinNet.mptcpToken(localKey, sha256: TarwinNet.sha256)
  }
  public var peerToken: UInt32? {
    guard case .capable = outcome, let peerKey else { return nil }
    return TarwinNet.mptcpToken(peerKey, sha256: TarwinNet.sha256)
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
  private var responderHmac: [UInt8]?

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

  public func synOptionBody() -> [UInt8] {
    MpJoin(
      backup: backup, addressId: addressId, receiverToken: peerToken, senderNonce: nonce,
      truncatedHmac: []
    ).encode(role: .syn)
  }

  /// Validate the SYN/ACK: the truncated HMAC must be exactly the proof
  /// over both keys and nonces in the responder's order (key-B, key-A,
  /// nonce-B, nonce-A per RFC 8684 §3.2). The responder's nonce is captured
  /// for the ACK's own proof.
  public mutating func receiveSynAck(_ body: ArraySlice<UInt8>?) {
    guard outcome == .proposed else { return }
    guard let body, let reply = MpJoin.decode(body), reply.truncatedHmac.count == 8,
      let peerNonce = reply.senderNonce
    else {
      outcome = .failed
      return
    }
    // Responder proof: HMAC(key=(B,A), msg=(nonce-B, nonce-A)) — here the
    // responder is key-B/own and we are key-A/peer from its perspective.
    let expect = mpJoinHmac(
      ownKey: peerKey, peerKey: localKey, ownNonce: peerNonce, peerNonce: nonce,
      sha256: TarwinNet.sha256)
    guard expect.count >= 8, Array(expect[0..<8]) == reply.truncatedHmac else {
      outcome = .failed
      return
    }
    responderHmac = reply.truncatedHmac
    outcome = .joined(peerNonce: peerNonce)
  }

  /// The final ACK: HMAC(key=(A,B), msg=(nonce-A, nonce-B)) truncated to
  /// 160 bits — the initiator's proof.
  public func ackOptionBody() -> [UInt8]? {
    guard case .joined(let peerNonce) = outcome else { return nil }
    let hmac = mpJoinHmac(
      ownKey: localKey, peerKey: peerKey, ownNonce: nonce, peerNonce: peerNonce,
      sha256: TarwinNet.sha256)
    guard hmac.count >= 20 else { return nil }
    return MpJoin(
      backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
      truncatedHmac: Array(hmac[0..<20])
    ).encode(role: .ack)
  }
}
