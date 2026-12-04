/// IPv4/IPv6 ECN codepoints. The transport input path extracts these from
/// the enclosing IP packet; TCP itself carries only accurate feedback.
public enum TcpIpEcn: UInt8, Equatable, Sendable {
  case notEct = 0
  case ect1 = 1
  case ect0 = 2
  case ce = 3
}

/// RFC 9768 Accurate ECN negotiation and feedback. The ACE field is the
/// three-bit encoding of AE (the former NS bit), CWR and ECE. During the
/// handshake its meaning is table-driven; after negotiation it is the low
/// three bits of the receiver's CE-packet counter.
public enum TcpAccurateEcn {
  /// A client requesting AccECN sends (AE,CWR,ECE) = 111 on its SYN.
  public static let clientSynAce: UInt8 = 0b111

  /// Compose the three-bit field from its wire bits.
  public static func ace(ae: Bool, cwr: Bool, ece: Bool) -> UInt8 {
    (ae ? 4 : 0) | (cwr ? 2 : 0) | (ece ? 1 : 0)
  }

  public enum Mode: Equatable, Sendable {
    /// Both half-connections use accurate feedback. The value is the IP
    /// ECN mark observed on the SYN/SYN-ACK being reported in negotiation.
    case accurate(synMark: TcpIpEcn)
    case classic
    case notEcn
    /// A reserved or mangled combination. RFC 9768 forward compatibility
    /// treats the connection as not ECN-capable rather than guessing.
    case broken
  }

  /// Table 2 client decode of the SYN/ACK's ACE field.
  public static func clientMode(synAckAce: UInt8) -> Mode {
    switch synAckAce {
    case 0b010: return .accurate(synMark: .notEct)
    case 0b011: return .accurate(synMark: .ect1)
    case 0b100: return .accurate(synMark: .ect0)
    case 0b110: return .accurate(synMark: .ce)
    case 0b001: return .classic
    case 0b000: return .notEcn
    default: return .broken
    }
  }

  /// Table 2 server answer. An accurate server reflects the IP mark that
  /// arrived on an AccECN SYN; a classic request receives the RFC 3168
  /// answer and every other request receives no ECN negotiation.
  public static func serverAnswer(synAce: UInt8, synMark: TcpIpEcn, accurate: Bool) -> UInt8 {
    guard accurate else { return 0 }
    switch synAce {
    case 0b111:
      switch synMark {
      case .notEct: return 0b010
      case .ect1: return 0b011
      case .ect0: return 0b100
      case .ce: return 0b110
      }
    case 0b011: return 0b001
    default: return 0
    }
  }

  /// Table 3 encoding of the ACK of a SYN/ACK: feedback for the IP mark
  /// the client observed on that SYN/ACK.
  public static func handshakeAce(synAckMark: TcpIpEcn) -> UInt8 {
    switch synAckMark {
    case .notEct: return 0b010
    case .ect1: return 0b011
    case .ect0: return 0b100
    case .ce: return 0b110
    }
  }
}

/// Data Receiver CE-packet counter. It begins at five as RFC 9768 requires;
/// control packets and retransmissions count, while a pure SYN never does.
/// A client increments at most once for CE-marked SYN/ACK retransmissions.
public struct AccurateEcnReceiver: Equatable, Sendable {
  public private(set) var cePackets: UInt64 = 5
  private var synAckCeCounted = false
  public init() {}

  public mutating func cePacket() {
    cePackets &+= 1
  }

  public mutating func ceSynAck() {
    guard !synAckCeCounted else { return }
    synAckCeCounted = true
    cePackets &+= 1
  }

  /// ACE value to put on the next ACK with SYN=0.
  public var ace: UInt8 { UInt8(cePackets & 7) }
}

/// Data Sender ACE decoder with RFC 9768's conservative wrap handling.
/// A superseded ACK (no newly acknowledged sequence space and no newer
/// timestamp) carries no feedback and returns nil.
public struct AccurateEcnSender: Equatable, Sendable {
  public private(set) var cePackets: UInt64 = 5
  public init() {}

  @discardableResult
  public mutating func decode(
    ace: UInt8, newlyAcknowledgedBytes: Int, timestampIsNewer: Bool,
    maximumSegmentSize: Int
  ) -> Int? {
    guard newlyAcknowledgedBytes > 0 || timestampIsNewer, maximumSegmentSize > 0
    else { return nil }
    let minimum = (Int(ace) + 8 - Int(cePackets & 7)) & 7
    let packets = newlyAcknowledgedBytes / maximumSegmentSize
    let span = packets - minimum
    let modulo = ((span % 8) + 8) % 8
    let delta = max(minimum, packets - modulo)
    cePackets += UInt64(delta)
    return delta
  }

  /// Table 4 server decode of the handshake ACK. `.some(nil)` means the
  /// encoding withdraws CE feedback; the outer nil is only a conveniences
  /// alias here because every wire ACE value has a defined disposition.
  public mutating func serverHandshake(ace: UInt8) -> TcpIpEcn?? {
    switch ace {
    case 0b010:
      cePackets = 5
      return .some(.notEct)
    case 0b011:
      cePackets = 5
      return .some(.ect1)
    case 0b100:
      cePackets = 5
      return .some(.ect0)
    case 0b110:
      cePackets = 6
      return .some(.ce)
    default:
      cePackets = 5
      return .some(nil)
    }
  }
}

/// RFC 9768 byte-counter option. Order 0 is kind 172 and order 1 kind
/// 174; fields are 24-bit low bits of the receiver byte counters. Nil
/// denotes a field absent from this occurrence.
public struct AccurateEcnOption: Equatable, Sendable {
  public var order: UInt8
  public var e0b: UInt32?
  public var ceb: UInt32?
  public var e1b: UInt32?

  public init(order: UInt8, e0b: UInt32?, ceb: UInt32?, e1b: UInt32?) {
    self.order = order
    self.e0b = e0b
    self.ceb = ceb
    self.e1b = e1b
  }

  private static func read24(_ bytes: UnsafeBufferPointer<UInt8>, _ at: Int) -> UInt32 {
    UInt32(bytes[at]) << 16 | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2])
  }

  /// Decode an option body (the bytes after kind and length). Every whole
  /// 24-bit field is consumed in the order the kind mandates; trailing
  /// partial bytes are forward-compatible padding.
  public static func decode(kind: UInt8, body: UnsafeBufferPointer<UInt8>) -> Self? {
    guard kind == 172 || kind == 174 else { return nil }
    let order: UInt8 = kind == 172 ? 0 : 1
    let fields = body.count / 3
    func field(_ index: Int) -> UInt32? {
      index < fields ? read24(body, index * 3) : nil
    }
    if order == 0 {
      return Self(order: order, e0b: field(0), ceb: field(1), e1b: field(2))
    }
    return Self(order: order, e0b: field(2), ceb: field(1), e1b: field(0))
  }

  /// Encode a full length-11 option. Returns zero when fewer than eleven
  /// bytes are available. Full-field emission is always legal; truncation
  /// is only a space optimization and is therefore left to callers that
  /// deliberately choose it.
  @discardableResult
  public func encode(into output: UnsafeMutableBufferPointer<UInt8>) -> Int {
    guard output.count >= 11 else { return 0 }
    output[0] = order == 1 ? 174 : 172
    output[1] = 11
    func write24(_ value: UInt32, at: Int) {
      output[at] = UInt8((value >> 16) & 0xff)
      output[at + 1] = UInt8((value >> 8) & 0xff)
      output[at + 2] = UInt8(value & 0xff)
    }
    let first = order == 1 ? (e1b ?? 0) : (e0b ?? 0)
    let third = order == 1 ? (e0b ?? 0) : (e1b ?? 0)
    write24(first, at: 2)
    write24(ceb ?? 0, at: 5)
    write24(third, at: 8)
    return 11
  }
}

/// Data Receiver payload byte counters. ECT(0) and ECT(1) start at one
/// and CE at zero exactly as RFC 9768 requires; only TCP payload octets
/// count. Pending bits remember whether feedback is owed since the last
/// emitted option.
public struct AccurateEcnByteReceiver: Equatable, Sendable {
  public private(set) var e0Bytes: UInt64 = 1
  public private(set) var ceBytes: UInt64 = 0
  public private(set) var e1Bytes: UInt64 = 1
  private var pendingE0 = false
  private var pendingCe = false
  private var pendingE1 = false

  public var hasPendingFeedback: Bool { pendingE0 || pendingCe || pendingE1 }
  public init() {}

  public mutating func data(mark: TcpIpEcn, bytes: Int) {
    guard bytes > 0 else { return }
    switch mark {
    case .ect0:
      e0Bytes += UInt64(bytes)
      pendingE0 = true
    case .ce:
      ceBytes += UInt64(bytes)
      pendingCe = true
    case .ect1:
      e1Bytes += UInt64(bytes)
      pendingE1 = true
    case .notEct:
      break
    }
  }

  public func option(order: UInt8 = 0) -> AccurateEcnOption {
    AccurateEcnOption(
      order: order,
      e0b: UInt32(e0Bytes & 0xff_ffff),
      ceb: UInt32(ceBytes & 0xff_ffff),
      e1b: UInt32(e1Bytes & 0xff_ffff))
  }

  public mutating func noteOptionSent() {
    pendingE0 = false
    pendingCe = false
    pendingE1 = false
  }
}

/// Data Sender byte-counter tracker. Deltas use independent forward
/// modulo-2^24 arithmetic for every field present in the option, and a
/// superseded ACK consumes nothing.
public struct AccurateEcnByteSender: Equatable, Sendable {
  public private(set) var e0Bytes: UInt64 = 1
  public private(set) var ceBytes: UInt64 = 0
  public private(set) var e1Bytes: UInt64 = 1
  public init() {}

  private static func forward(_ field: UInt32, current: UInt64) -> UInt64 {
    let modulus: UInt64 = 1 << 24
    return (UInt64(field) + modulus - current % modulus) % modulus
  }

  @discardableResult
  public mutating func decode(
    _ option: AccurateEcnOption,
    newlyAcknowledgedBytes: Int,
    timestampIsNewer: Bool
  ) -> (e0: UInt64?, ce: UInt64?, e1: UInt64?)? {
    guard newlyAcknowledgedBytes > 0 || timestampIsNewer else { return nil }
    var e0: UInt64?
    var ce: UInt64?
    var e1: UInt64?
    if let field = option.e0b {
      let delta = Self.forward(field, current: e0Bytes)
      e0Bytes += delta
      e0 = delta
    }
    if let field = option.ceb {
      let delta = Self.forward(field, current: ceBytes)
      ceBytes += delta
      ce = delta
    }
    if let field = option.e1b {
      let delta = Self.forward(field, current: e1Bytes)
      e1Bytes += delta
      e1 = delta
    }
    return (e0, ce, e1)
  }
}
