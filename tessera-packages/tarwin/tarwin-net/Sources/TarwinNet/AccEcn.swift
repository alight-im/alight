/// RFC 9768 Accurate ECN feedback: negotiation, the ACE field and the
/// packet counters. Wire bit layout: AE is the low bit of TCP header byte
/// 12 (the former NS flag), CWR is 0x80 and ECE is 0x40 of byte 13. The
/// 3-bit ACE field reads (AE << 2) | (CWR << 1) | ECE on segments with
/// SYN=0 after negotiation. The kinds-172/174 byte-counter TCP option is
/// implemented below; the ACE field remains the per-packet feedback path
/// while byte counters disambiguate per-byte marking where option space
/// carries them.

public enum IpEcn: UInt8, Equatable {
  case notEct = 0
  case ect1 = 1
  case ect0 = 2
  case ce = 3
}

/// Extract the IP-ECN field: low two bits of the IPv4 TOS byte or the IPv6
/// traffic class (the low nibble of the first byte plus high nibble of the
/// second — the field straddles both).
public func ipEcn(_ packet: [UInt8]) -> IpEcn? {
  guard !packet.isEmpty else { return nil }
  if packet[0] >> 4 == 4 {
    guard packet.count >= 20 else { return nil }
    return IpEcn(rawValue: packet[1] & 3)
  }
  if packet[0] >> 4 == 6 {
    guard packet.count >= 40 else { return nil }
    // Traffic class low nibble is byte 1's high nibble; ECN is its low two
    // bits — byte 1 bits 4-5.
    return IpEcn(rawValue: (packet[1] >> 4) & 3)
  }
  return nil
}

/// TCP flag constants for the ECN bits, split across the two header bytes.
public enum TcpEcnBit {
  public static let ae: UInt8 = 0x01  // byte 12, formerly NS
  public static let cwr: UInt8 = 0x80  // byte 13
  public static let ece: UInt8 = 0x40  // byte 13
}

/// The 3-bit field value from its component bits.
public func aceValue(ae: Bool, cwr: Bool, ece: Bool) -> UInt8 {
  return (ae ? 4 : 0) | (cwr ? 2 : 0) | (ece ? 1 : 0)
}

public enum AccEcnMode: Equatable {
  /// Both half-connections in AccECN mode; the associated value is the
  /// IP-ECN field the peer observed on the SYN it received.
  case accurate(synMark: IpEcn)
  case classic
  case notEcn
  /// (AE,CWR,ECE) = (1,0,1) is reserved; RFC 9768 forward-compatibility
  /// treats the connection as not ECN-capable.
  case broken
}

public enum AccEcnNegotiation {
  /// Table 2: the client always requests with (AE,CWR,ECE) = (1,1,1).
  public static let clientSynAce: UInt8 = 0b111

  /// Table 2 client decode of the SYN/ACK's three flags.
  public static func clientMode(synAckAce: UInt8) -> AccEcnMode {
    switch synAckAce {
    case 0b010: return .accurate(synMark: .notEct)
    case 0b011: return .accurate(synMark: .ect1)
    case 0b100: return .accurate(synMark: .ect0)
    case 0b110: return .accurate(synMark: .ce)
    case 0b001: return .classic
    case 0b000: return .notEcn
    case 0b111: return .broken
    default: return .broken  // 0b101 reserved: forward-compatible fallback
    }
  }

  /// Table 2 server side: the SYN/ACK's ACE field, or nil when the server
  /// must not offer ECN at all. `accurate` is the server's own capability.
  /// The reply to an AccECN SYN reflects the IP-ECN field that arrived on
  /// the SYN; classic and absent requests get RFC 3168 or no-ECN answers.
  public static func serverAnswer(synAce: UInt8, synMark: IpEcn, accurate: Bool) -> UInt8 {
    if accurate {
      switch synAce {
      case 0b111:
        switch synMark {
        case .notEct: return 0b010
        case .ect1: return 0b011
        case .ect0: return 0b100
        case .ce: return 0b110
        }
      case 0b011: return 0b001  // classic client: RFC 3168 answer
      default: return 0b000
      }
    }
    return synAce == 0b011 || synAce == 0b111 ? 0b000 : 0b000
  }
}

/// Table 3: handshake encoding of the ACK of the SYN/ACK, feeding back the
/// SYN/ACK's own IP-ECN field. The server uses Table 4 to infer it.
public func accEcnHandshakeAce(_ synAckMark: IpEcn) -> UInt8 {
  switch synAckMark {
  case .notEct: return 0b010
  case .ect1: return 0b011
  case .ect0: return 0b100
  case .ce: return 0b110
  }
}

/// The Data Receiver half: counts CE-marked Acceptable packets. Control
/// packets and retransmissions count; a pure SYN never does. The client's
/// once-only rule caps CE-marked SYN/ACKs at a single increment.
public struct AccEcnReceiver: Equatable {
  public internal(set) var cep = 5
  private var synAckCeCounted = false
  public init() {}

  /// A post-handshake CE-marked packet arrived (any segment with SYN=0,
  /// or a SYN/ACK retransmission in established state — never a pure SYN).
  public mutating func cePacket() {
    cep &+= 1
  }

  /// Client side only: a CE mark in the IP-ECN field of a SYN/ACK. At
  /// most one increment no matter how many retransmissions arrive.
  public mutating func ceSynAck() {
    guard !synAckCeCounted else { return }
    synAckCeCounted = true
    cep &+= 1
  }

  /// The ACE field value to encode on the next ACK with SYN=0.
  public var ace: UInt8 { UInt8(cep & 7) }
}

/// The Data Sender half: tracks the peer's r.cep through the ACE field,
/// per RFC 9768 §3.2.2.2 and the Appendix A.2.1 safety algorithm without
/// the AccECN option. Returned deltas feed congestion control.
public struct AccEcnSender: Equatable {
  public internal(set) var cep = 5
  public init() {}

  /// Decode one ACK's ACE field. `newlyAckedBytes` and `newlyAckedTime`
  /// implement the superseded-ACK test: both zero means the ACK carries no
  /// new information and its feedback must be ignored. Returns the number
  /// of newly reported CE marks, or nil for a superseded ACK. In SYN-RCVD
  /// the server uses `serverHandshake` instead.
  public mutating func decode(ace: UInt8, newlyAckedBytes: Int, newlyAckedTime: Bool, mss: Int)
    -> Int?
  {
    guard newlyAckedBytes > 0 || newlyAckedTime, mss > 0 else { return nil }
    let minimum = (Int(ace) + 8 - Int(cep & 7)) & 7
    // Ultra-conservative wrap test: assume full-sized segments marked at
    // 100% for the span this ACK covers. Floor-mod keeps the arithmetic
    // correct when the span is smaller than the minimum increment.
    let packets = newlyAckedBytes / mss
    let span = packets - minimum
    let mod = ((span % 8) + 8) % 8
    let delta = max(minimum, packets - mod)
    cep += delta
    return delta
  }

  /// Table 4: in SYN-RCVD a pure ACK with no SACK blocks carries the
  /// handshake encoding, not a counter. Returns the inferred IP-ECN field
  /// of the server's SYN/ACK and sets s.cep accordingly; nil means the
  /// encoding disables CE feedback (ACE zeroed, note 1) and the caller
  /// must treat the half-connection as not ECN-capable. CE inference moves
  /// s.cep to 6 exactly once.
  public mutating func serverHandshake(ace: UInt8) -> IpEcn?? {
    switch ace {
    case 0b000: return .some(nil)
    case 0b010:
      cep = 5
      return .some(.notEct)
    case 0b011:
      cep = 5
      return .some(.ect1)
    case 0b100:
      cep = 5
      return .some(.ect0)
    case 0b110:
      cep = 6
      return .some(.ce)
    default:
      // 0b001, 0b101, 0b111: unused or mangled encodings — s.cep stays 5.
      cep = 5
      return .some(nil)
    }
  }
}

/// RFC 9768 AccECN TCP option, kinds 172 (order 0) and 174 (order 1).
/// Fields are present in wire-prefix order; nil means the field was not
/// carried in this occurrence. Values are the low 24 bits of the echoed
/// receiver byte counters.
public struct AccEcnOption: Equatable {
  public let order: UInt8
  public let e0b: UInt32?
  public let ceb: UInt32?
  public let e1b: UInt32?
  public init(order: UInt8, e0b: UInt32?, ceb: UInt32?, e1b: UInt32?) {
    self.order = order
    self.e0b = e0b
    self.ceb = ceb
    self.e1b = e1b
  }
}

private func be24(_ value: UInt32) -> [UInt8] {
  [UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
}

private func readBe24(_ bytes: ArraySlice<UInt8>, _ at: Int) -> UInt32 {
  UInt32(bytes[at]) << 16 | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2])
}

/// Full length-11 AccECN option. Sending all three fields is always valid;
/// truncation is an optimization, never a requirement.
func accEcnOptionBytes(order: UInt8, e0b: UInt32, ceb: UInt32, e1b: UInt32) -> [UInt8] {
  let first = order == 1 ? be24(e1b) : be24(e0b)
  let last = order == 1 ? be24(e0b) : be24(e1b)
  return [order == 1 ? 174 : 172, 11] + first + be24(ceb) + last
}

/// Decode one option body (the bytes after kind/length). RFC forward
/// compatibility consumes every whole 24-bit field the length carries and
/// treats a trailing partial field as padding.
func decodeAccEcnOption(kind: UInt8, body: ArraySlice<UInt8>) -> AccEcnOption? {
  guard kind == 172 || kind == 174 else { return nil }
  let order: UInt8 = kind == 172 ? 0 : 1
  var fields: [UInt32] = []
  var at = body.startIndex
  while at + 2 < body.endIndex {
    fields.append(readBe24(body, at))
    at += 3
  }
  guard !fields.isEmpty else { return AccEcnOption(order: order, e0b: nil, ceb: nil, e1b: nil) }
  if order == 0 {
    return AccEcnOption(
      order: order, e0b: fields.count > 0 ? fields[0] : nil,
      ceb: fields.count > 1 ? fields[1] : nil, e1b: fields.count > 2 ? fields[2] : nil)
  }
  return AccEcnOption(
    order: order, e0b: fields.count > 2 ? fields[2] : nil,
    ceb: fields.count > 1 ? fields[1] : nil, e1b: fields.count > 0 ? fields[0] : nil)
}

/// Data Receiver byte counters. ECT(0)/ECT(1) start at one and CE at zero
/// exactly as RFC 9768 §3.2.1 requires; only TCP payload octets count.
public struct AccEcnByteReceiver: Equatable {
  public internal(set) var e0b: UInt64 = 1
  public internal(set) var ceb: UInt64 = 0
  public internal(set) var e1b: UInt64 = 1
  private var pendingE0 = false, pendingCe = false, pendingE1 = false
  var hasPendingFeedback: Bool { pendingE0 || pendingCe || pendingE1 }
  public init() {}

  public mutating func data(_ mark: IpEcn, bytes: Int) {
    guard bytes > 0 else { return }
    switch mark {
    case .ect0:
      e0b += UInt64(bytes)
      pendingE0 = true
    case .ce:
      ceb += UInt64(bytes)
      pendingCe = true
    case .ect1:
      e1b += UInt64(bytes)
      pendingE1 = true
    case .notEct:
      break
    }
  }

  /// A full option when any counter has advanced since the last emitted
  /// feedback, or when force owes the handshake path-traversal probe.
  func option(force: Bool) -> [UInt8]? {
    guard force || pendingE0 || pendingCe || pendingE1 else { return nil }
    return accEcnOptionBytes(
      order: 0, e0b: UInt32(e0b & 0xff_ffff), ceb: UInt32(ceb & 0xff_ffff),
      e1b: UInt32(e1b & 0xff_ffff))
  }

  mutating func noteOptionSent() {
    pendingE0 = false
    pendingCe = false
    pendingE1 = false
  }
}

/// Data Sender byte-counter tracker. Decode uses forward modulo-2^24
/// arithmetic independently for every field present in the option.
public struct AccEcnByteSender: Equatable {
  public internal(set) var e0b: UInt64 = 1
  public internal(set) var ceb: UInt64 = 0
  public internal(set) var e1b: UInt64 = 1
  public init() {}

  private func forward(_ field: UInt32, _ current: UInt64) -> UInt64 {
    let divisor: UInt64 = 1 << 24
    return (UInt64(field) + divisor - current % divisor) % divisor
  }

  public mutating func decode(
    _ option: AccEcnOption, newlyAckedBytes: Int, newlyAckedTime: Bool
  ) -> (e0Bytes: UInt64?, ceBytes: UInt64?, e1Bytes: UInt64?)? {
    guard newlyAckedBytes > 0 || newlyAckedTime else { return nil }
    var e0: UInt64?, ce: UInt64?, e1: UInt64?
    if let field = option.e0b {
      let delta = forward(field, e0b)
      e0b += delta
      e0 = delta
    }
    if let field = option.ceb {
      let delta = forward(field, ceb)
      ceb += delta
      ce = delta
    }
    if let field = option.e1b {
      let delta = forward(field, e1b)
      e1b += delta
      e1 = delta
    }
    return (e0, ce, e1)
  }
}
