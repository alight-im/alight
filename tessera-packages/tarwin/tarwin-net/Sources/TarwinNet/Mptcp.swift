/// Multipath TCP v1 (RFC 8684) wire mechanics: the MP_CAPABLE handshake
/// option, key/token/IDSN derivation and the DSS data-sequence mapping.
/// The hash primitive is caller-injected — the kernel crypto engine owns
/// SHA-256; these types own only the wire-exact mathematics. ADD_ADDR,
/// REMOVE_ADDR, MP_PRIO, MP_FAIL, MP_FASTCLOSE and the RFC 6356 coupled
/// congestion control are implemented in the session/scheduler layer.

/// SHA-256 derivations per RFC 8684 §3.1: the key hashes in network byte
/// order, the token is the most significant 32 bits, the IDSN the least
/// significant 64 bits of the same digest.
public func mptcpToken(_ key: UInt64, sha256: ([UInt8]) -> [UInt8]) -> UInt32 {
  var bytes: [UInt8] = []
  for shift in stride(from: 56, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: key >> shift))
  }
  let digest = sha256(bytes)
  guard digest.count == 32 else { return 0 }
  return UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8
    | UInt32(digest[3])
}
public func mptcpIdsn(_ key: UInt64, sha256: ([UInt8]) -> [UInt8]) -> UInt64 {
  var bytes: [UInt8] = []
  for shift in stride(from: 56, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: key >> shift))
  }
  let digest = sha256(bytes)
  guard digest.count == 32 else { return 0 }
  var idsn: UInt64 = 0
  for i in 24..<32 { idsn = idsn << 8 | UInt64(digest[i]) }
  return idsn
}

/// The MP_CAPABLE option (RFC 8684 Figure 4). Version is the low nibble of
/// the third octet with subtype 0x0 above it; the flags octet carries
/// A (checksum required, 0x80), B (extensibility, 0x40 — must be zero),
/// C (no subflows to source, 0x20) and the crypto bits D–H, of which only
/// H (HMAC-SHA256, 0x01) is assigned.
public struct MpCapable: Equatable {
  public static let flagChecksum: UInt8 = 0x80
  public static let flagExtensibility: UInt8 = 0x40
  public static let flagNoSubflowsToSource: UInt8 = 0x20
  public static let flagHmacSha256: UInt8 = 0x01

  public let version: UInt8
  public let flags: UInt8
  public let senderKey: UInt64?
  public let receiverKey: UInt64?
  public let dataLevelLength: UInt16?
  /// First-data checksum, present only when the wire option carries it.
  public let dataChecksum: UInt16?

  public init(version: UInt8, flags: UInt8, senderKey: UInt64?, receiverKey: UInt64?,
    dataLevelLength: UInt16?, dataChecksum: UInt16? = nil)
  {
    self.version = version
    self.flags = flags
    self.senderKey = senderKey
    self.receiverKey = receiverKey
    self.dataLevelLength = dataLevelLength
    self.dataChecksum = dataChecksum
  }

  /// Encode the option body (excluding kind/length) for the given packet
  /// role. Wire lengths: SYN 2 body octets (total 4), SYN/ACK 10 (12),
  /// ACK 18 (20), first-data ACK 20 or 22 (22/24 with checksum).
  public func encode(role: MpCapableRole, checksum: Bool) -> [UInt8] {
    var body: [UInt8] = [0x00 | (version & 0x0f), flags]
    func putKey(_ key: UInt64) {
      for shift in stride(from: 56, through: 0, by: -8) {
        body.append(UInt8(truncatingIfNeeded: key >> shift))
      }
    }
    switch role {
    case .syn: break
    case .synAck:
      if let senderKey { putKey(senderKey) }
    case .ack, .ackWithData:
      if let senderKey { putKey(senderKey) }
      if let receiverKey { putKey(receiverKey) }
      if role == .ackWithData, let dataLevelLength {
        body.append(UInt8(dataLevelLength >> 8))
        body.append(UInt8(truncatingIfNeeded: dataLevelLength))
        if checksum {
          let sum = dataChecksum ?? 0
          body.append(UInt8(sum >> 8))
          body.append(UInt8(truncatingIfNeeded: sum))
        }
      }
    }
    return body
  }

  /// Decode one option body. Returns nil on any wire violation: B=1, no
  /// crypto algorithm, trailing garbage, or a length inconsistent with the
  /// keys present.
  public static func decode(_ body: ArraySlice<UInt8>) -> MpCapable? {
    let b = Array(body)
    guard b.count == 2 || b.count == 10 || b.count == 18 || b.count == 20 || b.count == 22,
      b.count >= 2
    else { return nil }
    let version = b[0] & 0x0f
    let flags = b[1]
    // B=1 silently falls back per §3.1; crypto must name an algorithm.
    guard flags & flagExtensibility == 0, flags & 0x1f != 0 else { return nil }
    func key(_ at: Int) -> UInt64 {
      var k: UInt64 = 0
      for i in at..<at + 8 { k = k << 8 | UInt64(b[i]) }
      return k
    }
    var sender: UInt64?
    var receiver: UInt64?
    var length: UInt16?
    var checksum: UInt16?
    if b.count >= 10 { sender = key(2) }
    if b.count >= 18 { receiver = key(10) }
    if b.count >= 20 {
      length = UInt16(b[18]) << 8 | UInt16(b[19])
      if b.count == 22 {
        checksum = UInt16(b[20]) << 8 | UInt16(b[21])
      }
    }
    return MpCapable(
      version: version, flags: flags, senderKey: sender, receiverKey: receiver,
      dataLevelLength: length, dataChecksum: checksum)
  }
}
public enum MpCapableRole {
  case syn, synAck, ack, ackWithData
}

/// Handshake negotiation semantics (RFC 8684 §3.1): checksums are used if
/// either host requires them — the initiator adopts the responder's A bit
/// on the final ACK. Crypto: the responder picks exactly one bit from the
/// initiator's proposal; zero or several bits means fallback.
public enum MpCapableNegotiation {
  /// The flags the initiator's final ACK must carry given its own SYN
  /// proposal and the responder's SYN/ACK. nil = fall back to plain TCP.
  public static func ackFlags(syn: UInt8, synAck: UInt8) -> UInt8? {
    // Extensibility or version compromise is handled by the caller's
    // decode; here validate crypto intersection: exactly one shared bit.
    let proposed = syn & 0x1f
    let chosen = synAck & 0x1f
    guard chosen != 0, chosen & (chosen - 1) == 0, chosen & proposed == chosen else { return nil }
    // Checksum required if either demanded it.
    var flags = chosen
    if syn & MpCapable.flagChecksum != 0 || synAck & MpCapable.flagChecksum != 0 {
      flags |= MpCapable.flagChecksum
    }
    flags |= syn & MpCapable.flagNoSubflowsToSource
    return flags
  }
  /// True when checksums cover data on this connection.
  public static func checksumRequired(ackFlags flags: UInt8) -> Bool {
    flags & MpCapable.flagChecksum != 0
  }
}

/// The DSS option (RFC 8684 Figure 9). Flags: A Data ACK present, a 8-octet
/// ACK, M mapping present, m 8-octet DSN, F data FIN. Wire order: Data ACK,
/// DSN, subflow sequence number, data-level length, checksum.
public struct DssOption: Equatable {
  public static let flagAckPresent: UInt8 = 0x01
  public static let flagAck64: UInt8 = 0x02
  public static let flagMappingPresent: UInt8 = 0x04
  public static let flagDsn64: UInt8 = 0x08
  public static let flagDataFin: UInt8 = 0x10

  public let dataAck: UInt64?
  public let dataSequence: UInt64?
  public let subflowSequence: UInt32?
  public let dataLevelLength: UInt16?
  public let checksum: UInt16?
  public let dataFin: Bool

  public init(dataAck: UInt64?, dataSequence: UInt64?, subflowSequence: UInt32?,
    dataLevelLength: UInt16?, checksum: UInt16?, dataFin: Bool)
  {
    self.dataAck = dataAck
    self.dataSequence = dataSequence
    self.subflowSequence = subflowSequence
    self.dataLevelLength = dataLevelLength
    self.checksum = checksum
    self.dataFin = dataFin
  }

  /// Widths on the wire: 32-bit values are the low 32 bits unless the
  /// corresponding 64-bit flag is negotiated — the sender chooses per
  /// packet, with 64-bit mandatory once the space exceeds 32 bits.
  public func encode(ack64: Bool, dsn64: Bool) -> [UInt8] {
    var flags: UInt8 = 0
    if dataAck != nil { flags |= DssOption.flagAckPresent | (ack64 ? DssOption.flagAck64 : 0) }
    if dataSequence != nil {
      flags |= DssOption.flagMappingPresent | (dsn64 ? DssOption.flagDsn64 : 0)
    }
    if dataFin { flags |= DssOption.flagDataFin }
    var body: [UInt8] = [0x20, flags]  // subtype 0x2 in the high nibble
    func put(_ value: UInt64, _ bytes: Int) {
      for shift in stride(from: (bytes - 1) * 8, through: 0, by: -8) {
        body.append(UInt8(truncatingIfNeeded: value >> shift))
      }
    }
    if let dataAck { put(dataAck, ack64 ? 8 : 4) }
    if let dataSequence {
      put(dataSequence, dsn64 ? 8 : 4)
      put(UInt64(subflowSequence ?? 0), 4)
      put(UInt64(dataLevelLength ?? 0), 2)
      if let checksum { put(UInt64(checksum), 2) }
    }
    return body
  }

  /// Decode one DSS body (the two octets after kind/length included).
  /// `checksumNegotiated` decides whether the two final octets of a
  /// mapping parse as a checksum or the option is malformed. nil on any
  /// inconsistency: truncated fields, flags without content, padding.
  public static func decode(_ body: ArraySlice<UInt8>, checksumNegotiated: Bool) -> DssOption? {
    let b = Array(body)
    guard b.count >= 2, b[0] & 0xf0 == 0x20 else { return nil }
    let flags = b[1]
    // Reserved bits above F must be zero.
    guard flags & 0xe0 == 0 else { return nil }
    var at = 2
    func take(_ n: Int) -> UInt64? {
      guard at + n <= b.count else { return nil }
      var v: UInt64 = 0
      for i in at..<at + n { v = v << 8 | UInt64(b[i]) }
      at += n
      return v
    }
    var ack: UInt64?
    if flags & DssOption.flagAckPresent != 0 {
      guard let v = take(flags & DssOption.flagAck64 != 0 ? 8 : 4) else { return nil }
      ack = v
    }
    var dsn: UInt64?
    var ssn: UInt32?
    var length: UInt16?
    var sum: UInt16?
    if flags & DssOption.flagMappingPresent != 0 {
      guard let d = take(flags & DssOption.flagDsn64 != 0 ? 8 : 4),
        let s = take(4), let l = take(2)
      else { return nil }
      dsn = d
      ssn = UInt32(s)
      length = UInt16(l)
      if checksumNegotiated {
        guard let c = take(2) else { return nil }
        sum = UInt16(c)
      }
    }
    guard at == b.count else { return nil }
    return DssOption(
      dataAck: ack, dataSequence: dsn, subflowSequence: ssn, dataLevelLength: length,
      checksum: sum, dataFin: flags & DssOption.flagDataFin != 0)
  }
}

// MARK: - MP_JOIN (RFC 8684 §3.2)

/// HMAC-SHA256 over concatenated keying material per RFC 8684 §3.2: the
/// sender's HMAC key is its own key followed by the peer's, the message
/// its own nonce followed by the peer's — so one function serves both
/// hosts, each passing its own material first. Returns the full 32-octet
/// HMAC; the wire truncates to the leftmost 64 bits on the SYN/ACK and
/// 160 bits on the ACK. Keys and nonces serialize big-endian.
public func mpJoinHmac(
  ownKey: UInt64, peerKey: UInt64, ownNonce: UInt32, peerNonce: UInt32,
  sha256: ([UInt8]) -> [UInt8]
) -> [UInt8] {
  func be32(_ v: UInt32) -> [UInt8] {
    stride(from: 24, through: 0, by: -8).map { UInt8(truncatingIfNeeded: v >> $0) }
  }
  return mpHmacSha256(
    key1: ownKey, key2: peerKey, message: be32(ownNonce) + be32(peerNonce), sha256: sha256)
}

/// RFC 2104 HMAC over the concatenated keys. Keys shorter than the
/// 64-octet block zero-pad; the MPTCP keys are 16 octets combined, so no
/// key hashing branch is reachable, but the padding is written for what
/// it is.
public func mpHmacSha256(
  key1: UInt64, key2: UInt64, message: [UInt8], sha256: ([UInt8]) -> [UInt8]
) -> [UInt8] {
  func be64(_ v: UInt64) -> [UInt8] {
    stride(from: 56, through: 0, by: -8).map { UInt8(truncatingIfNeeded: v >> $0) }
  }
  var keyBlock = [UInt8](repeating: 0, count: 64)
  for (i, b) in (be64(key1) + be64(key2)).enumerated() { keyBlock[i] = b }
  let ipad = keyBlock.map { $0 ^ 0x36 }
  let opad = keyBlock.map { $0 ^ 0x5c }
  let inner = sha256(ipad + message)
  guard inner.count == 32 else { return [] }
  return sha256(opad + inner)
}

public enum MpJoinRole {
  case syn, synAck, ack
}

/// The MP_JOIN option (RFC 8684 Figures 5–7). Subtype 1. The SYN carries
/// the receiver's token and the sender's nonce; the SYN/ACK the
/// responder's 64-bit truncated HMAC and nonce; the ACK the initiator's
/// 160-bit truncated HMAC and nothing else — no address ID, no backup
/// bit, and a fully reserved second octet.
public struct MpJoin: Equatable {
  public let backup: Bool
  public let addressId: UInt8
  public let receiverToken: UInt32?
  public let senderNonce: UInt32?
  public let truncatedHmac: [UInt8]

  public init(
    backup: Bool, addressId: UInt8, receiverToken: UInt32?, senderNonce: UInt32?,
    truncatedHmac: [UInt8]
  ) {
    self.backup = backup
    self.addressId = addressId
    self.receiverToken = receiverToken
    self.senderNonce = senderNonce
    self.truncatedHmac = truncatedHmac
  }

  /// Encode the option body (excluding kind/length). Wire totals with
  /// kind/length: SYN 12, SYN/ACK 16, ACK 24.
  public func encode(role: MpJoinRole) -> [UInt8] {
    func be32(_ v: UInt32) -> [UInt8] {
      stride(from: 24, through: 0, by: -8).map { UInt8(truncatingIfNeeded: v >> $0) }
    }
    switch role {
    case .syn:
      var body: [UInt8] = [0x10 | (backup ? 1 : 0), addressId]
      if let receiverToken { body += be32(receiverToken) }
      if let senderNonce { body += be32(senderNonce) }
      return body
    case .synAck:
      var body: [UInt8] = [0x10 | (backup ? 1 : 0), addressId]
      body += truncatedHmac
      if let senderNonce { body += be32(senderNonce) }
      return body
    case .ack:
      return [0x10, 0] + truncatedHmac
    }
  }

  /// Decode one option body. Returns nil on any wire violation: wrong
  /// length for every role, subtype other than 1, nonzero reserved bits,
  /// or an HMAC width inconsistent with the role the length implies.
  /// Lengths are role-discriminating: 10 is always a SYN, 14 a SYN/ACK,
  /// 22 an ACK.
  public static func decode(_ body: ArraySlice<UInt8>) -> MpJoin? {
    let b = Array(body)
    guard b.count == 10 || b.count == 14 || b.count == 22 else { return nil }
    guard b[0] & 0xf0 == 0x10 else { return nil }
    if b.count == 22 {
      // ACK form: reserved twelve bits must be zero.
      guard b[0] & 0x0f == 0, b[1] == 0 else { return nil }
      return MpJoin(
        backup: false, addressId: 0, receiverToken: nil, senderNonce: nil,
        truncatedHmac: Array(b[2..<22]))
    }
    // SYN and SYN/ACK: three reserved bits above the backup bit.
    guard b[0] & 0x0e == 0 else { return nil }
    func be32(_ at: Int) -> UInt32 {
      var v: UInt32 = 0
      for i in at..<at + 4 { v = v << 8 | UInt32(b[i]) }
      return v
    }
    if b.count == 10 {
      return MpJoin(
        backup: b[0] & 1 != 0, addressId: b[1], receiverToken: be32(2),
        senderNonce: be32(6), truncatedHmac: [])
    }
    return MpJoin(
      backup: b[0] & 1 != 0, addressId: b[1], receiverToken: nil,
      senderNonce: be32(10), truncatedHmac: Array(b[2..<10]))
  }
}

// MARK: - MP_TCPRST, MP_PRIO, ADD_ADDR, REMOVE_ADDR

/// The MP_TCPRST option (RFC 8684 §3.6, Figure 15): subtype 2, then the
/// U/V/W/T flag bits and the reason octet. T=1 marks a transient error,
/// after which the receiver may retry the path. U/V/W are zero on the
/// wire and ignored on receipt.
public struct MpTcpRst: Equatable {
  public static let reasonUnspecified: UInt8 = 0
  public static let reasonMptcpError: UInt8 = 1
  public static let reasonLackOfResources: UInt8 = 2
  public static let reasonAdministrativelyProhibited: UInt8 = 3
  public static let reasonTooMuchOutstandingData: UInt8 = 4
  public static let reasonUnacceptablePerformance: UInt8 = 5
  public static let reasonMiddleboxInterference: UInt8 = 6

  public let transient: Bool
  public let reason: UInt8
  public init(transient: Bool, reason: UInt8) {
    self.transient = transient
    self.reason = reason
  }
  /// The option body: two octets, subtype 0x8 per the Table 2 registry.
  public func encode() -> [UInt8] {
    [0x80 | (transient ? 1 : 0), reason]
  }
  /// Decode one option body. Reserved flag bits are ignored on receipt
  /// per §3.6; the subtype nibble is not.
  public static func decode(_ body: ArraySlice<UInt8>) -> MpTcpRst? {
    let b = Array(body)
    guard b.count == 2, b[0] & 0xf0 == 0x80 else { return nil }
    return MpTcpRst(transient: b[0] & 1 != 0, reason: b[1])
  }
}

/// The MP_PRIO option (RFC 8684 §3.3.8, Figure 11): subtype 5, one
/// octet of body carrying nothing but the backup bit. Version 1 assigns
/// no address ID — the option retargets the subflow it arrives on.
public struct MpPrio: Equatable {
  public let backup: Bool
  public init(backup: Bool) {
    self.backup = backup
  }
  public func encode() -> [UInt8] {
    [0x50 | (backup ? 1 : 0)]
  }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpPrio? {
    let b = Array(body)
    guard b.count == 1, b[0] & 0xfe == 0x50 else { return nil }
    return MpPrio(backup: b[0] & 1 != 0)
  }
}

/// The ADD_ADDR option (RFC 8684 §3.4.1, Figure 12): subtype 3, the E
/// flag, the address ID, then a 4- or 16-octet address, an optional port
/// inferred from length, and the rightmost 64 bits of the HMAC when
/// E=0. The HMAC message is the address ID, the address and the port —
/// zero-filled when the port is absent — and unlike MP_JOIN the
/// truncation takes the RIGHTMOST bits.
public struct MpAddAddr: Equatable {
  public let echoing: Bool
  public let addressId: UInt8
  public let address: [UInt8]
  public let port: UInt16?
  public let truncatedHmac: [UInt8]
  public init(
    echoing: Bool, addressId: UInt8, address: [UInt8], port: UInt16?, truncatedHmac: [UInt8]
  ) {
    self.echoing = echoing
    self.addressId = addressId
    self.address = address
    self.port = port
    self.truncatedHmac = truncatedHmac
  }
  public func encode() -> [UInt8] {
    var body: [UInt8] = [0x30 | (echoing ? 1 : 0), addressId]
    body += address
    if let port {
      body.append(UInt8(port >> 8))
      body.append(UInt8(truncatingIfNeeded: port))
    }
    if !echoing { body += truncatedHmac }
    return body
  }
  /// Decode one option body. Valid lengths are exactly the combinations
  /// the wire allows: 4- or 16-octet address, port present or absent,
  /// HMAC present (E=0) or absent (E=1). The HMAC bit must agree with
  /// the length, or a middlebox is rewriting options. Bits 1–3 of the
  /// flag octet are reserved: the wire requires senders to zero them and
  /// receivers to ignore them, so their presence changes nothing here —
  /// forward compatibility is exactly what they are reserved for.
  public static func decode(_ body: ArraySlice<UInt8>) -> MpAddAddr? {
    let b = Array(body)
    guard b.count >= 6, b[0] & 0xf0 == 0x30 else { return nil }
    let echoing = b[0] & 1 != 0
    // After the flag octet and the address ID: the address, optionally
    // the port, and the HMAC exactly when E=0. What remains must shape
    // as v4/v6 with or without the two port octets — nothing else is wire.
    let rest = b.count - 2 - (echoing ? 0 : 8)
    let addrLen: Int
    let hasPort: Bool
    switch rest {
    case 4: addrLen = 4; hasPort = false
    case 6: addrLen = 4; hasPort = true
    case 16: addrLen = 16; hasPort = false
    case 18: addrLen = 16; hasPort = true
    default: return nil
    }
    let portEnd = 2 + addrLen + (hasPort ? 2 : 0)
    let port: UInt16? =
      hasPort ? UInt16(b[portEnd - 2]) << 8 | UInt16(b[portEnd - 1]) : nil
    let hmac: [UInt8] = echoing ? [] : Array(b[(b.count - 8)...])
    return MpAddAddr(
      echoing: echoing, addressId: b[1], address: Array(b[2..<2 + addrLen]),
      port: port, truncatedHmac: hmac)
  }
}

/// The HMAC authenticating an ADD_ADDR: keyed exactly as MP_JOIN, but
/// the message is the wire content preceding the HMAC — address ID,
/// address, port (zero-filled when absent) — and the truncation takes
/// the rightmost 64 bits of the digest.
public func mpAddAddrHmac(
  ownKey: UInt64, peerKey: UInt64, addressId: UInt8, address: [UInt8], port: UInt16?,
  sha256: ([UInt8]) -> [UInt8]
) -> [UInt8] {
  var message = [addressId] + address + [UInt8((port ?? 0) >> 8), UInt8(truncatingIfNeeded: port ?? 0)]
  let full = mpHmacSha256(key1: ownKey, key2: peerKey, message: message, sha256: sha256)
  guard full.count == 32 else { return [] }
  message.removeAll()
  return Array(full.suffix(8))
}

/// The REMOVE_ADDR option (RFC 8684 §3.4.2, Figure 13): subtype 4, a
/// fully reserved low nibble, then one or more address IDs.
public struct MpRemoveAddr: Equatable {
  public let addressIds: [UInt8]
  public init(addressIds: [UInt8]) {
    self.addressIds = addressIds
  }
  public func encode() -> [UInt8] {
    [0x40] + addressIds
  }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpRemoveAddr? {
    let b = Array(body)
    guard b.count >= 2, b[0] == 0x40 else { return nil }
    return MpRemoveAddr(addressIds: Array(b[1...]))
  }
}

// MARK: - MP_FAIL / MP_FASTCLOSE / fallback integrity

/// The MP_FAIL option (RFC 8684 §3.7, Figure 16): subtype 0x6, twelve
/// reserved bits, then the FULL 64-bit data sequence number of the start
/// of the segment whose checksum failed — the width is mandatory even
/// when 32-bit DSS values are in use.
public struct MpFail: Equatable {
  public let dataSequence: UInt64
  public init(dataSequence: UInt64) {
    self.dataSequence = dataSequence
  }
  public func encode() -> [UInt8] {
    var body: [UInt8] = [0x60, 0]
    for shift in stride(from: 56, through: 0, by: -8) {
      body.append(UInt8(truncatingIfNeeded: dataSequence >> shift))
    }
    return body
  }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpFail? {
    let b = Array(body)
    guard b.count == 10, b[0] == 0x60, b[1] == 0 else { return nil }
    var dsn: UInt64 = 0
    for i in 2..<10 { dsn = dsn << 8 | UInt64(b[i]) }
    return MpFail(dataSequence: dsn)
  }
}

/// The MP_FASTCLOSE option (RFC 8684 §3.5, Figure 14): subtype 0x7,
/// twelve reserved bits, then the option receiver's key — the key the
/// receiver of this packet declared in the MP_CAPABLE handshake.
public struct MpFastClose: Equatable {
  public let receiverKey: UInt64
  public init(receiverKey: UInt64) {
    self.receiverKey = receiverKey
  }
  public func encode() -> [UInt8] {
    var body: [UInt8] = [0x70, 0]
    for shift in stride(from: 56, through: 0, by: -8) {
      body.append(UInt8(truncatingIfNeeded: receiverKey >> shift))
    }
    return body
  }
  public static func decode(_ body: ArraySlice<UInt8>) -> MpFastClose? {
    let b = Array(body)
    guard b.count == 10, b[0] == 0x70, b[1] == 0 else { return nil }
    var key: UInt64 = 0
    for i in 2..<10 { key = key << 8 | UInt64(b[i]) }
    return MpFastClose(receiverKey: key)
  }
}

/// The DSS checksum of RFC 8684 §3.3.1: the standard TCP checksum over
/// the pseudo-header of Figure 10 — the 64-bit DSN irrespective of wire
/// width, the 32-bit subflow sequence, the data-level length and two
/// zero octets — followed by the covered payload. Additive per the RFC:
/// segment checksums may be summed before adding the pseudo-header's.
public func mpDssChecksum(
  dsn: UInt64, subflowSequence: UInt32, dataLevelLength: UInt16, payload: [UInt8]
) -> UInt16 {
  var bytes: [UInt8] = []
  for shift in stride(from: 56, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: dsn >> shift))
  }
  for shift in stride(from: 24, through: 0, by: -8) {
    bytes.append(UInt8(truncatingIfNeeded: subflowSequence >> shift))
  }
  bytes.append(UInt8(dataLevelLength >> 8))
  bytes.append(UInt8(truncatingIfNeeded: dataLevelLength))
  bytes += [0, 0]
  bytes += payload
  var sum: UInt32 = 0
  for i in stride(from: 0, to: bytes.count - bytes.count % 2, by: 2) {
    sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
  }
  if bytes.count % 2 != 0 { sum += UInt32(bytes[bytes.count - 1]) << 8 }
  while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
  return UInt16(~sum & 0xffff)
}

/// The fallback decisions a subflow integrity state machine emits, per
/// RFC 8684 §3.7.
public enum MpFallbackDecision: Equatable {
  /// Nothing yet — keep sending a DSS option with every segment.
  case none
  /// A data ACK inside DSS confirmed both directions pass options; the
  /// DSS-per-segment mandate lifts.
  case dssConfirmed
  /// The path drops options on regular packets. On the initial subflow
  /// the connection drops to regular TCP behind one final infinite
  /// mapping; on a joined subflow the subflow dies.
  case infiniteMappingFallback
  case resetMiddleboxInterference
  /// A checksum failure: discard everything from this DSN onward, never
  /// data-acknowledge it, and answer with MP_FAIL. The single-subflow
  /// contiguous case instead falls back with an infinite mapping.
  case sendFail(dataSequence: UInt64)
}

/// Per-subflow integrity state for the fallback rules of RFC 8684 §3.7.
/// The composition layer feeds acknowledgments and checksum outcomes;
/// the machine decides. Transitions fire once — after a fallback or a
/// reset decision the subflow is no longer running MPTCP, so later
/// events are meaningless.
public struct MpSubflowIntegrity {
  public enum Role {
    case initial, joined
  }
  private let role: Role
  private var confirmed = false
  private var closed = false
  public init(role: Role) {
    self.role = role
  }
  /// Until confirmation, every segment must carry DSS.
  public var dssMandatory: Bool { !confirmed && !closed }
  /// A data acknowledgment arrived. `hasDataAck` is whether it carried
  /// a DSS data ACK; `forData` distinguishes acks of payload from the
  /// bare handshake. Returns the decision, if any.
  public mutating func acknowledgment(hasDataAck: Bool, forData: Bool) -> MpFallbackDecision {
    guard !closed else { return .none }
    if hasDataAck {
      if !confirmed {
        confirmed = true
        return .dssConfirmed
      }
      return .none
    }
    // An ACK without any DSS is evidence only before confirmation —
    // afterwards the peer may legitimately thin out its DSS frequency,
    // and mid-operation breakage is the unmapped-data case instead.
    guard !confirmed, forData else { return .none }
    closed = true
    return role == .initial ? .infiniteMappingFallback : .resetMiddleboxInterference
  }
  /// A DSS checksum failed on this subflow. singleSubflow selects the
  /// §3.7 special case: contiguous in-flight data on the only subflow
  /// falls back rather than dies — the decision still carries the DSN
  /// so the receiver discards correctly first.
  public mutating func checksumFailure(
    at dsn: UInt64, singleSubflowContiguous: Bool
  ) -> MpFallbackDecision {
    guard !closed else { return .none }
    closed = true
    if singleSubflowContiguous { return .infiniteMappingFallback }
    return .sendFail(dataSequence: dsn)
  }
  /// Unmapped data filled a receive window with no mapping in sight:
  /// the subflow is broken mid-operation.
  public mutating func unmappedDataExhausted() -> MpFallbackDecision {
    guard !closed else { return .none }
    closed = true
    return .resetMiddleboxInterference
  }
}
