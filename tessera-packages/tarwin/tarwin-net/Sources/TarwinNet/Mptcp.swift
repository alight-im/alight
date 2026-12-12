import TarwinNetIPv6
/// Multipath TCP v1 (RFC 8684) wire mechanics: the MP_CAPABLE handshake
/// option, key/token/IDSN derivation and the DSS data-sequence mapping.
/// ADD_ADDR, REMOVE_ADDR, MP_PRIO, MP_FAIL, MP_FASTCLOSE and the RFC 6356
/// coupled congestion control are implemented in the session/scheduler
/// layer. Nothing here allocates: options are written through a
/// `PacketWriter` and read from a `PacketBytes` view, and the HMACs they
/// carry are values (`MpTruncatedMac`).

/// SHA-256 derivations per RFC 8684 §3.1: the key hashes in network byte
/// order, the token is the most significant 32 bits, the IDSN the least
/// significant 64 bits of the same digest.
public func mptcpToken(_ key: UInt64) -> UInt32 {
  var hash = Sha256()
  hash.update(quad: key)
  return hash.finish().long(at: 0)
}
public func mptcpIdsn(_ key: UInt64) -> UInt64 {
  var hash = Sha256()
  hash.update(quad: key)
  return hash.finish().quad(at: 24)
}

/// Big-endian fields of an option body under a cursor: every read is
/// bounds-checked by `PacketBytes`, and a short body reads as nil.
private struct MpReader {
  let body: PacketBytes
  var at = 0
  init(_ body: PacketBytes) { self.body = body }
  mutating func take(_ octets: Int) -> UInt64? {
    guard octets <= body.count - at else { return nil }
    var value: UInt64 = 0
    var i = 0
    while i < octets {
      value = value << 8 | UInt64(body[at + i])
      i += 1
    }
    at += octets
    return value
  }
}
private func mpPut(_ value: UInt64, _ octets: Int, _ writer: inout PacketWriter) -> Bool {
  var shift = (octets - 1) * 8
  while shift >= 0 {
    guard writer.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) else { return false }
    shift -= 8
  }
  return true
}

/// The part of an HMAC-SHA256 an option carries: its leftmost 64 or 160
/// bits (MP_JOIN) or its rightmost 64 (ADD_ADDR), or nothing.
public struct MpTruncatedMac: Equatable, Sendable {
  public let count: Int
  let high: UInt64, middle: UInt64, low: UInt32
  public init() {
    count = 0
    high = 0
    middle = 0
    low = 0
  }
  /// The leftmost `count` octets of the digest: 8 or 20.
  public init(leading count: Int, of digest: Sha256Digest) {
    self.count = count >= 20 ? 20 : 8
    high = digest.quad(at: 0)
    middle = count >= 20 ? digest.quad(at: 8) : 0
    low = count >= 20 ? digest.long(at: 16) : 0
  }
  /// The rightmost 8 octets of the digest.
  public init(trailingOf digest: Sha256Digest) {
    count = 8
    high = digest.quad(at: 24)
    middle = 0
    low = 0
  }
  /// The octets as they stand on the wire; nil beyond 20.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count <= 20 else { return nil }
    var reader = MpReader(bytes)
    count = bytes.count
    high = (reader.take(min(8, bytes.count)) ?? 0) << UInt64(8 * (8 - min(8, bytes.count)))
    let second = min(8, max(0, bytes.count - 8))
    middle = second == 0 ? 0 : (reader.take(second) ?? 0) << UInt64(8 * (8 - second))
    let third = max(0, bytes.count - 16)
    low = third == 0 ? 0 : UInt32(truncatingIfNeeded: (reader.take(third) ?? 0) << UInt64(8 * (4 - third)))
  }
  public subscript(index: Int) -> UInt8 {
    if index < 8 { return UInt8(truncatingIfNeeded: high >> UInt64(56 - 8 * index)) }
    if index < 16 { return UInt8(truncatingIfNeeded: middle >> UInt64(56 - 8 * (index - 8))) }
    return UInt8(truncatingIfNeeded: low >> UInt32(24 - 8 * (index - 16)))
  }
  public func write(to writer: inout PacketWriter) -> Bool {
    var i = 0
    while i < count {
      guard writer.append(self[i]) else { return false }
      i += 1
    }
    return true
  }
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

  /// Write the option body (excluding kind/length) for the given packet
  /// role. Wire lengths: SYN 2 body octets (total 4), SYN/ACK 10 (12),
  /// ACK 18 (20), first-data ACK 20 or 22 (22/24 with checksum). False when
  /// the writer has no room.
  public func write(role: MpCapableRole, checksum: Bool, to writer: inout PacketWriter) -> Bool {
    guard writer.append(0x00 | (version & 0x0f)), writer.append(flags) else { return false }
    switch role {
    case .syn: return true
    case .synAck:
      if let senderKey { return mpPut(senderKey, 8, &writer) }
      return true
    case .ack, .ackWithData:
      if let senderKey, !mpPut(senderKey, 8, &writer) { return false }
      if let receiverKey, !mpPut(receiverKey, 8, &writer) { return false }
      if role == .ackWithData, let dataLevelLength {
        guard writer.append(word: dataLevelLength) else { return false }
        if checksum { return writer.append(word: dataChecksum ?? 0) }
      }
      return true
    }
  }

  /// Decode one option body. Returns nil on any wire violation: B=1, no
  /// crypto algorithm, trailing garbage, or a length inconsistent with the
  /// keys present.
  public static func decode(_ b: PacketBytes) -> MpCapable? {
    guard b.count == 2 || b.count == 10 || b.count == 18 || b.count == 20 || b.count == 22
    else { return nil }
    let version = b[0] & 0x0f
    let flags = b[1]
    // B=1 silently falls back per §3.1; crypto must name an algorithm.
    guard flags & flagExtensibility == 0, flags & 0x1f != 0 else { return nil }
    var reader = MpReader(b)
    reader.at = 2
    var sender: UInt64?
    var receiver: UInt64?
    var length: UInt16?
    var checksum: UInt16?
    if b.count >= 10 { sender = reader.take(8) }
    if b.count >= 18 { receiver = reader.take(8) }
    if b.count >= 20 { length = reader.take(2).map { UInt16(truncatingIfNeeded: $0) } }
    if b.count == 22 { checksum = reader.take(2).map { UInt16(truncatingIfNeeded: $0) } }
    return MpCapable(
      version: version, flags: flags, senderKey: sender, receiverKey: receiver,
      dataLevelLength: length, dataChecksum: checksum)
  }
}
/// Which packet of the handshake an MP_CAPABLE option is written for.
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
  public func write(ack64: Bool, dsn64: Bool, to writer: inout PacketWriter) -> Bool {
    var flags: UInt8 = 0
    if dataAck != nil { flags |= DssOption.flagAckPresent | (ack64 ? DssOption.flagAck64 : 0) }
    if dataSequence != nil {
      flags |= DssOption.flagMappingPresent | (dsn64 ? DssOption.flagDsn64 : 0)
    }
    if dataFin { flags |= DssOption.flagDataFin }
    // Subtype 0x2 in the high nibble.
    guard writer.append(0x20), writer.append(flags) else { return false }
    if let dataAck, !mpPut(dataAck, ack64 ? 8 : 4, &writer) { return false }
    if let dataSequence {
      guard mpPut(dataSequence, dsn64 ? 8 : 4, &writer),
        writer.append(long: subflowSequence ?? 0), writer.append(word: dataLevelLength ?? 0)
      else { return false }
      if let checksum { return writer.append(word: checksum) }
    }
    return true
  }

  /// Decode one DSS body (the two octets after kind/length included).
  /// `checksumNegotiated` decides whether the two final octets of a
  /// mapping parse as a checksum or the option is malformed. nil on any
  /// inconsistency: truncated fields, flags without content, padding.
  public static func decode(_ b: PacketBytes, checksumNegotiated: Bool) -> DssOption? {
    guard b.count >= 2, b[0] & 0xf0 == 0x20 else { return nil }
    let flags = b[1]
    // Reserved bits above F must be zero.
    guard flags & 0xe0 == 0 else { return nil }
    var reader = MpReader(b)
    reader.at = 2
    var ack: UInt64?
    if flags & DssOption.flagAckPresent != 0 {
      guard let v = reader.take(flags & DssOption.flagAck64 != 0 ? 8 : 4) else { return nil }
      ack = v
    }
    var dsn: UInt64?
    var ssn: UInt32?
    var length: UInt16?
    var sum: UInt16?
    if flags & DssOption.flagMappingPresent != 0 {
      guard let d = reader.take(flags & DssOption.flagDsn64 != 0 ? 8 : 4),
        let s = reader.take(4), let l = reader.take(2)
      else { return nil }
      dsn = d
      ssn = UInt32(truncatingIfNeeded: s)
      length = UInt16(truncatingIfNeeded: l)
      if checksumNegotiated {
        guard let c = reader.take(2) else { return nil }
        sum = UInt16(truncatingIfNeeded: c)
      }
    }
    guard reader.at == b.count else { return nil }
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
  ownKey: UInt64, peerKey: UInt64, ownNonce: UInt32, peerNonce: UInt32
) -> Sha256Digest {
  var mac = mpHmac(key1: ownKey, key2: peerKey)
  mac.update(long: ownNonce)
  mac.update(long: peerNonce)
  return mac.finish()
}

/// RFC 2104 HMAC keyed by the two concatenated keys, big-endian; the
/// caller feeds the message.
public func mpHmac(key1: UInt64, key2: UInt64) -> HmacSha256 {
  let key = (key1.bigEndian, key2.bigEndian)
  return withUnsafeBytes(of: key) { HmacSha256(key: PacketBytes($0)) }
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
  public let mac: MpTruncatedMac

  public init(
    backup: Bool, addressId: UInt8, receiverToken: UInt32?, senderNonce: UInt32?,
    mac: MpTruncatedMac
  ) {
    self.backup = backup
    self.addressId = addressId
    self.receiverToken = receiverToken
    self.senderNonce = senderNonce
    self.mac = mac
  }

  /// Write the option body (excluding kind/length). Wire totals with
  /// kind/length: SYN 12, SYN/ACK 16, ACK 24. False when the writer has no
  /// room.
  public func write(role: MpJoinRole, to writer: inout PacketWriter) -> Bool {
    switch role {
    case .syn:
      guard writer.append(0x10 | (backup ? 1 : 0)), writer.append(addressId) else { return false }
      if let receiverToken, !writer.append(long: receiverToken) { return false }
      if let senderNonce { return writer.append(long: senderNonce) }
      return true
    case .synAck:
      guard writer.append(0x10 | (backup ? 1 : 0)), writer.append(addressId), mac.write(to: &writer)
      else { return false }
      if let senderNonce { return writer.append(long: senderNonce) }
      return true
    case .ack:
      return writer.append(0x10) && writer.append(0) && mac.write(to: &writer)
    }
  }

  /// Decode one option body. Returns nil on any wire violation: wrong
  /// length for every role, subtype other than 1, nonzero reserved bits,
  /// or an HMAC width inconsistent with the role the length implies.
  /// Lengths are role-discriminating: 10 is always a SYN, 14 a SYN/ACK,
  /// 22 an ACK.
  public static func decode(_ b: PacketBytes) -> MpJoin? {
    guard b.count == 10 || b.count == 14 || b.count == 22 else { return nil }
    guard b[0] & 0xf0 == 0x10 else { return nil }
    if b.count == 22 {
      // ACK form: reserved twelve bits must be zero.
      guard b[0] & 0x0f == 0, b[1] == 0, let mac = b.slice(2, 20).flatMap({ MpTruncatedMac($0) })
      else { return nil }
      return MpJoin(backup: false, addressId: 0, receiverToken: nil, senderNonce: nil, mac: mac)
    }
    // SYN and SYN/ACK: three reserved bits above the backup bit.
    guard b[0] & 0x0e == 0 else { return nil }
    var reader = MpReader(b)
    reader.at = 2
    if b.count == 10 {
      guard let token = reader.take(4), let nonce = reader.take(4) else { return nil }
      return MpJoin(
        backup: b[0] & 1 != 0, addressId: b[1], receiverToken: UInt32(truncatingIfNeeded: token),
        senderNonce: UInt32(truncatingIfNeeded: nonce), mac: MpTruncatedMac())
    }
    reader.at = 10
    guard let mac = b.slice(2, 8).flatMap({ MpTruncatedMac($0) }), let nonce = reader.take(4)
    else { return nil }
    return MpJoin(
      backup: b[0] & 1 != 0, addressId: b[1], receiverToken: nil,
      senderNonce: UInt32(truncatingIfNeeded: nonce), mac: mac)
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
  public func write(to writer: inout PacketWriter) -> Bool {
    writer.append(0x80 | (transient ? 1 : 0)) && writer.append(reason)
  }
  /// Decode one option body. Reserved flag bits are ignored on receipt
  /// per §3.6; the subtype nibble is not.
  public static func decode(_ b: PacketBytes) -> MpTcpRst? {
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
  public func write(to writer: inout PacketWriter) -> Bool {
    writer.append(0x50 | (backup ? 1 : 0))
  }
  public static func decode(_ b: PacketBytes) -> MpPrio? {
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
  public let netAddress: NetAddress
  public let port: UInt16?
  public let mac: MpTruncatedMac
  public init(
    echoing: Bool, addressId: UInt8, address: NetAddress, port: UInt16?, mac: MpTruncatedMac
  ) {
    self.echoing = echoing
    self.addressId = addressId
    netAddress = address
    self.port = port
    self.mac = mac
  }
  public func write(to writer: inout PacketWriter) -> Bool {
    guard writer.append(0x30 | (echoing ? 1 : 0)), writer.append(addressId),
      writer.append(netAddress)
    else { return false }
    if let port, !writer.append(word: port) { return false }
    return echoing || mac.write(to: &writer)
  }
  /// Decode one option body. Valid lengths are exactly the combinations
  /// the wire allows: 4- or 16-octet address, port present or absent,
  /// HMAC present (E=0) or absent (E=1). The HMAC bit must agree with
  /// the length, or a middlebox is rewriting options. Bits 1–3 of the
  /// flag octet are reserved: the wire requires senders to zero them and
  /// receivers to ignore them, so their presence changes nothing here —
  /// forward compatibility is exactly what they are reserved for.
  public static func decode(_ b: PacketBytes) -> MpAddAddr? {
    guard b.count >= 6, b[0] & 0xf0 == 0x30 else { return nil }
    let echoing = b[0] & 1 != 0
    // After the flag octet and the address ID: the address, optionally
    // the port, and the HMAC exactly when E=0. What remains must shape
    // as v4/v6 with or without the two port octets — nothing else is wire.
    let rest = b.count - 2 - (echoing ? 0 : 8)
    let addrLen: Int
    let hasPort: Bool
    switch rest {
    case 4:
      addrLen = 4
      hasPort = false
    case 6:
      addrLen = 4
      hasPort = true
    case 16:
      addrLen = 16
      hasPort = false
    case 18:
      addrLen = 16
      hasPort = true
    default: return nil
    }
    guard let address = NetAddress(b, at: 2, family: addrLen == 4 ? .v4 : .v6) else { return nil }
    let portEnd = 2 + addrLen + (hasPort ? 2 : 0)
    let port: UInt16? =
      hasPort ? UInt16(b[portEnd - 2]) << 8 | UInt16(b[portEnd - 1]) : nil
    var mac = MpTruncatedMac()
    if !echoing {
      guard let carried = b.slice(b.count - 8, 8).flatMap({ MpTruncatedMac($0) }) else { return nil }
      mac = carried
    }
    return MpAddAddr(echoing: echoing, addressId: b[1], address: address, port: port, mac: mac)
  }
}

/// The HMAC authenticating an ADD_ADDR: keyed exactly as MP_JOIN, but
/// the message is the wire content preceding the HMAC — address ID,
/// address, port (zero-filled when absent) — and the truncation takes
/// the rightmost 64 bits of the digest.
public func mpAddAddrHmac(
  ownKey: UInt64, peerKey: UInt64, addressId: UInt8, address: NetAddress, port: UInt16?
) -> MpTruncatedMac {
  var mac = mpHmac(key1: ownKey, key2: peerKey)
  mac.update(addressId)
  mac.update(address)
  mac.update(word: port ?? 0)
  return MpTruncatedMac(trailingOf: mac.finish())
}

/// The REMOVE_ADDR option (RFC 8684 §3.4.2, Figure 13): subtype 4, a
/// fully reserved low nibble, then one or more address IDs: as many as a
/// TCP option can hold beside its kind, length and subtype octets.
public struct MpRemoveAddr: Equatable {
  public static var capacity: Int { 37 }
  public private(set) var count = 0
  private var ids = InlineArray<37, UInt8>(repeating: 0)
  public init() {}
  /// False when the option is full.
  public mutating func append(_ id: UInt8) -> Bool {
    guard count < MpRemoveAddr.capacity else { return false }
    ids[count] = id
    count += 1
    return true
  }
  public subscript(index: Int) -> UInt8 { ids[index] }
  /// Whether the wire identifier list carries `id`. The list is at most
  /// thirty-seven octets, so a direct scan is exact and constant-sized.
  public func contains(_ id: UInt8) -> Bool {
    var index = 0
    while index < count {
      if ids[index] == id { return true }
      index += 1
    }
    return false
  }
  public static func == (a: MpRemoveAddr, b: MpRemoveAddr) -> Bool {
    guard a.count == b.count else { return false }
    var i = 0
    while i < a.count {
      if a.ids[i] != b.ids[i] { return false }
      i += 1
    }
    return true
  }
  public func write(to writer: inout PacketWriter) -> Bool {
    guard writer.append(0x40) else { return false }
    var i = 0
    while i < count {
      guard writer.append(ids[i]) else { return false }
      i += 1
    }
    return true
  }
  public static func decode(_ b: PacketBytes) -> MpRemoveAddr? {
    guard b.count >= 2, b[0] == 0x40 else { return nil }
    var option = MpRemoveAddr()
    var i = 1
    while i < b.count {
      guard option.append(b[i]) else { return nil }
      i += 1
    }
    return option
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
  public func write(to writer: inout PacketWriter) -> Bool {
    writer.append(0x60) && writer.append(0) && mpPut(dataSequence, 8, &writer)
  }
  public static func decode(_ b: PacketBytes) -> MpFail? {
    guard b.count == 10, b[0] == 0x60, b[1] == 0 else { return nil }
    var reader = MpReader(b)
    reader.at = 2
    return reader.take(8).map { MpFail(dataSequence: $0) }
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
  public func write(to writer: inout PacketWriter) -> Bool {
    writer.append(0x70) && writer.append(0) && mpPut(receiverKey, 8, &writer)
  }
  public static func decode(_ b: PacketBytes) -> MpFastClose? {
    guard b.count == 10, b[0] == 0x70, b[1] == 0 else { return nil }
    var reader = MpReader(b)
    reader.at = 2
    return reader.take(8).map { MpFastClose(receiverKey: $0) }
  }
}

/// The DSS checksum of RFC 8684 §3.3.1: the standard TCP checksum over
/// the pseudo-header of Figure 10 — the 64-bit DSN irrespective of wire
/// width, the 32-bit subflow sequence, the data-level length and two
/// zero octets — followed by the covered payload. Additive per the RFC:
/// segment checksums may be summed before adding the pseudo-header's.
public func mpDssChecksum(
  dsn: UInt64, subflowSequence: UInt32, dataLevelLength: UInt16, payload: PacketBytes
) -> UInt16 {
  // The pseudo-header is sixteen octets, so the payload starts on a word
  // boundary and sums as it stands.
  var sum: UInt32 = 0
  var shift: UInt64 = 48
  while true {
    sum += UInt32(truncatingIfNeeded: dsn >> shift) & 0xffff
    if shift == 0 { break }
    shift -= 16
  }
  sum += (subflowSequence >> 16) + (subflowSequence & 0xffff) + UInt32(dataLevelLength)
  sum = (sum >> 16) + (sum & 0xffff)
  sum = sumBytes(payload, 0, payload.count, sum)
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
  /// Restore a machine carried as scalar state in owner memory (decision
  /// NET-123): the table holds the decisions already taken, and the machine
  /// is reconstructed exactly where the pipe mutates it.
  init(restoring role: Role, confirmed: Bool, closed: Bool) {
    self.role = role
    self.confirmed = confirmed
    self.closed = closed
  }
  /// The scalar state a table carries, exactly as `restoring` reads it.
  var carriedRole: Role { role }
  var carriedConfirmed: Bool { confirmed }
  var carriedClosed: Bool { closed }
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
