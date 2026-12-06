/// Wire-visible TCP flag bits, including the low nine bits of the header's
/// control field. In AccECN negotiation NS/CWR/ECE also carry the ACE
/// counter; transport policy interprets them, the codec only preserves them.
public struct TcpFlags: OptionSet, Equatable, Sendable {
  public var rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }

  public static let ns = TcpFlags(rawValue: 1 << 8)
  public static let cwr = TcpFlags(rawValue: 1 << 7)
  public static let ece = TcpFlags(rawValue: 1 << 6)
  public static let urg = TcpFlags(rawValue: 1 << 5)
  public static let ack = TcpFlags(rawValue: 1 << 4)
  public static let psh = TcpFlags(rawValue: 1 << 3)
  public static let rst = TcpFlags(rawValue: 1 << 2)
  public static let syn = TcpFlags(rawValue: 1 << 1)
  public static let fin = TcpFlags(rawValue: 1 << 0)
}

/// One decoded TCP option. A SACK option is flattened into one `.sackBlock`
/// value per block so consumers never index option bytes. Unknown options
/// expose their kind and encoded length, not a copied body.
public enum TcpOption: Equatable, Sendable {
  case end
  case noOperation
  case maximumSegmentSize(UInt16)
  case windowScale(UInt8)
  case sackPermitted
  case sackBlock(TcpSequenceRange)
  case timestamp(value: UInt32, echo: UInt32)
  case accurateEcn(AccurateEcnOption)
  /// A Fast Open option. Nil is the empty-cookie request; a value is the
  /// opaque cookie copied out of packet storage. Structurally invalid Fast
  /// Open lengths are ignored as unknown options, as RFC 7413 requires.
  case fastOpenCookie(TcpFastOpenCookieValue?)
  case unknown(kind: UInt8, length: Int)
  case malformed(kind: UInt8, length: Int)
}

/// A zero-copy validated view of one TCP segment. The view borrows the
/// packet bytes; callers own their lifetime. Initialization validates the
/// fixed header, data offset and option framing but not the checksum, which
/// needs the IP pseudo-header known only to the transport input path.
public struct TcpSegmentView: @unchecked Sendable {
  public let bytes: UnsafeBufferPointer<UInt8>
  public let dataOffset: Int

  public init?(bytes: UnsafeBufferPointer<UInt8>) {
    guard bytes.count >= 20 else { return nil }
    let offset = Int(bytes[12] >> 4) * 4
    guard offset >= 20, offset <= bytes.count else { return nil }
    var at = 20
    // Validate option TLV framing before exposing the segment. Kind 0 and 1
    // are single-byte options; every other kind has a length including its
    // own two bytes. A malformed length terminates validation failure rather
    // than being rounded or ignored.
    while at < offset {
      let kind = bytes[at]
      if kind == 0 { break }
      if kind == 1 {
        at += 1
        continue
      }
      guard at + 1 < offset else { return nil }
      let length = Int(bytes[at + 1])
      guard length >= 2, at + length <= offset else { return nil }
      // Known fixed-layout options are validated semantically as well as
      // by TLV framing. A malformed known option makes the whole header
      // unusable; unknown options remain forward-compatible and are skipped
      // when their own length is self-consistent.
      switch kind {
      case 2: guard length == 4 else { return nil }
      case 3: guard length == 3 else { return nil }
      case 4: guard length == 2 else { return nil }
      case 5: guard length >= 10, (length - 2) % 8 == 0 else { return nil }
      case 8: guard length == 10 else { return nil }
      case 172, 174: guard length >= 5 else { return nil }
      default: break
      }
      at += length
    }
    self.bytes = bytes
    self.dataOffset = offset
  }

  private func u16(_ at: Int) -> UInt16 {
    UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
  }
  private func u32(_ at: Int) -> UInt32 {
    UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
      | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
  }

  public var sourcePort: UInt16 { u16(0) }
  public var destinationPort: UInt16 { u16(2) }
  public var sequence: TcpSequenceNumber { TcpSequenceNumber(u32(4)) }
  public var acknowledgment: TcpSequenceNumber { TcpSequenceNumber(u32(8)) }
  public var flags: TcpFlags {
    TcpFlags(rawValue: UInt16(bytes[12] & 1) << 8 | UInt16(bytes[13]))
  }
  public var window: UInt16 { u16(14) }
  public var checksum: UInt16 { u16(16) }
  public var urgentPointer: UInt16 { u16(18) }
  public var payload: UnsafeBufferPointer<UInt8> {
    UnsafeBufferPointer(
      start: bytes.baseAddress!.advanced(by: dataOffset), count: bytes.count - dataOffset)
  }
  public var options: UnsafeBufferPointer<UInt8> {
    UnsafeBufferPointer(
      start: bytes.baseAddress!.advanced(by: 20), count: dataOffset - 20)
  }

  /// Sequence space occupied by payload plus SYN and FIN. ACK/RST flags do
  /// not consume sequence numbers.
  public var sequenceLength: Int {
    payload.count + (flags.contains(.syn) ? 1 : 0) + (flags.contains(.fin) ? 1 : 0)
  }
  public var sequenceRange: TcpSequenceRange {
    TcpSequenceRange(start: sequence, length: sequenceLength)
  }

  public func makeOptionIterator() -> TcpOptionIterator {
    TcpOptionIterator(bytes: options)
  }
}

public struct TcpOptionIterator: IteratorProtocol {
  private let bytes: UnsafeBufferPointer<UInt8>
  private var at = 0
  private var sackBytesLeft = 0

  init(bytes: UnsafeBufferPointer<UInt8>) { self.bytes = bytes }

  private func u32(_ at: Int) -> UInt32 {
    UInt32(bytes[at]) << 24 | UInt32(bytes[at + 1]) << 16
      | UInt32(bytes[at + 2]) << 8 | UInt32(bytes[at + 3])
  }

  public mutating func next() -> TcpOption? {
    while true {
      if sackBytesLeft > 0 {
        guard at + 8 <= bytes.count else {
          sackBytesLeft = 0
          return .malformed(kind: 5, length: bytes.count - at)
        }
        let block = TcpSequenceRange(
          start: TcpSequenceNumber(u32(at)), end: TcpSequenceNumber(u32(at + 4)))
        at += 8
        sackBytesLeft -= 8
        return .sackBlock(block)
      }
      guard at < bytes.count else { return nil }
      let kind = bytes[at]
      if kind == 0 {
        at = bytes.count
        return .end
      }
      if kind == 1 {
        at += 1
        return .noOperation
      }
      guard at + 1 < bytes.count else { return nil }
      let length = Int(bytes[at + 1])
      guard length >= 2, at + length <= bytes.count else { return nil }
      let start = at
      at += length
      switch kind {
      case 2:
        if length == 4 {
          return .maximumSegmentSize(UInt16(bytes[start + 2]) << 8 | UInt16(bytes[start + 3]))
        }
      case 3:
        if length == 3 { return .windowScale(bytes[start + 2]) }
      case 4:
        if length == 2 { return .sackPermitted }
      case 5:
        if length >= 10, (length - 2) % 8 == 0 {
          at = start + 2
          sackBytesLeft = length - 2
          continue
        }
      case 8:
        if length == 10 { return .timestamp(value: u32(start + 2), echo: u32(start + 6)) }
      case 172, 174:
        if length >= 2 {
          let body = UnsafeBufferPointer(
            start: bytes.baseAddress!.advanced(by: start + 2), count: length - 2)
          if let accurate = AccurateEcnOption.decode(kind: kind, body: body) {
            return .accurateEcn(accurate)
          }
        }
      case 34:
        // RFC 7413: the option is length 2 (a cookie request) or carries
        // an even 4...16-byte cookie, making the whole TLV even and at
        // most 18 bytes. Other lengths are syntactically framed but not
        // Fast Open evidence; ignore them exactly as unknown options.
        if length == 2 {
          return .fastOpenCookie(nil)
        }
        if length >= 6, length <= 18, length % 2 == 0 {
          let body = UnsafeBufferPointer(
            start: bytes.baseAddress!.advanced(by: start + 2), count: length - 2)
          if let cookie = TcpFastOpenCookieValue(body) {
            return .fastOpenCookie(cookie)
          }
        }
        return .unknown(kind: kind, length: length)
      default:
        return .unknown(kind: kind, length: length)
      }
      return .malformed(kind: kind, length: length)
    }
  }
}

/// Options a header writer emits. SACK blocks appear after timestamps in
/// wire order; every option is padded with NOPs to a four-byte boundary as
/// TCP implementations conventionally emit them.
public struct TcpHeaderOptions: Equatable, Sendable {
  public static func == (left: Self, right: Self) -> Bool {
    left.maximumSegmentSize == right.maximumSegmentSize
      && left.windowScale == right.windowScale
      && left.sackPermitted == right.sackPermitted
      && left.timestamp?.value == right.timestamp?.value
      && left.timestamp?.echo == right.timestamp?.echo
      && left.accurateEcn == right.accurateEcn
      && left.fastOpen == right.fastOpen
      && left.sacks == right.sacks
  }

  public var maximumSegmentSize: UInt16?
  public var windowScale: UInt8?
  public var sackPermitted = false
  public var timestamp: (value: UInt32, echo: UInt32)?
  public var accurateEcn: AccurateEcnOption?
  /// RFC 7413 Fast Open option. It is meaningful on SYNs; non-SYN use is
  /// composition misuse rather than a wire encoding distinction.
  public var fastOpen: TcpFastOpenOption?
  public var sacks = TcpSackSet()

  public init() {}

  public var encodedLength: Int {
    var length = 0
    if maximumSegmentSize != nil { length += 4 }
    if windowScale != nil { length += 4 }
    if sackPermitted { length += 4 }
    if timestamp != nil { length += 12 }
    if accurateEcn != nil { length += 12 }
    if let fastOpen { length += 4 * ((2 + fastOpen.bodyBytes + 3) / 4) }
    if sacks.count > 0 { length += 4 * ((2 + sacks.count * 8 + 3) / 4) }
    return length
  }
}

/// Write one TCP header and copy its payload. Returns the whole segment
/// length, or nil when the destination is too small or the options exceed
/// TCP's forty-byte option space. The checksum field is written as supplied;
/// use `TcpInternetChecksum` over the pseudo-header and final bytes.
@discardableResult
public func tcpWriteSegment(
  into output: UnsafeMutableBufferPointer<UInt8>,
  sourcePort: UInt16,
  destinationPort: UInt16,
  sequence: TcpSequenceNumber,
  acknowledgment: TcpSequenceNumber,
  flags: TcpFlags,
  window: UInt16,
  urgentPointer: UInt16 = 0,
  options: TcpHeaderOptions = TcpHeaderOptions(),
  checksum: UInt16 = 0,
  payload: UnsafeBufferPointer<UInt8>
) -> Int? {
  let optionBytes = options.encodedLength
  guard optionBytes <= 40, optionBytes % 4 == 0 else { return nil }
  let dataOffset = 20 + optionBytes
  guard output.count >= dataOffset + payload.count else { return nil }

  func put16(_ at: Int, _ value: UInt16) {
    output[at] = UInt8(value >> 8)
    output[at + 1] = UInt8(value & 0xff)
  }
  func put32(_ at: Int, _ value: UInt32) {
    output[at] = UInt8(value >> 24)
    output[at + 1] = UInt8((value >> 16) & 0xff)
    output[at + 2] = UInt8((value >> 8) & 0xff)
    output[at + 3] = UInt8(value & 0xff)
  }

  put16(0, sourcePort)
  put16(2, destinationPort)
  put32(4, sequence.rawValue)
  put32(8, acknowledgment.rawValue)
  output[12] = UInt8((dataOffset / 4) << 4) | UInt8((flags.rawValue >> 8) & 1)
  output[13] = UInt8(flags.rawValue & 0xff)
  put16(14, window)
  put16(16, checksum)
  put16(18, urgentPointer)

  var at = 20
  func optionPadding(toMultipleOf alignment: Int) {
    while (at - 20) % alignment != 0 {
      output[at] = 1
      at += 1
    }
  }
  if let mss = options.maximumSegmentSize {
    output[at] = 2
    output[at + 1] = 4
    put16(at + 2, mss)
    at += 4
  }
  if let scale = options.windowScale {
    output[at] = 3
    output[at + 1] = 3
    output[at + 2] = scale
    at += 3
    optionPadding(toMultipleOf: 4)
  }
  if options.sackPermitted {
    output[at] = 4
    output[at + 1] = 2
    at += 2
    optionPadding(toMultipleOf: 4)
  }
  if let timestamp = options.timestamp {
    output[at] = 8
    output[at + 1] = 10
    put32(at + 2, timestamp.value)
    put32(at + 6, timestamp.echo)
    at += 10
    optionPadding(toMultipleOf: 4)
  }
  if let accurate = options.accurateEcn {
    output[at] = accurate.order == 1 ? 174 : 172
    output[at + 1] = 11
    func put24(_ value: UInt32, at: Int) {
      output[at] = UInt8((value >> 16) & 0xff)
      output[at + 1] = UInt8((value >> 8) & 0xff)
      output[at + 2] = UInt8(value & 0xff)
    }
    let first = accurate.order == 1 ? (accurate.e1b ?? 0) : (accurate.e0b ?? 0)
    let third = accurate.order == 1 ? (accurate.e0b ?? 0) : (accurate.e1b ?? 0)
    put24(first, at: at + 2)
    put24(accurate.ceb ?? 0, at: at + 5)
    put24(third, at: at + 8)
    at += 11
    optionPadding(toMultipleOf: 4)
  }
  if let fastOpen = options.fastOpen {
    output[at] = 34
    output[at + 1] = UInt8(2 + fastOpen.bodyBytes)
    at += 2
    if case .cookie(let cookie) = fastOpen {
      // encodedLength proved the room before the fixed-header writer ran.
      _ = cookie.write(into: output, at: &at)
    }
    optionPadding(toMultipleOf: 4)
  }
  if options.sacks.count > 0 {
    let length = 2 + options.sacks.count * 8
    output[at] = 5
    output[at + 1] = UInt8(length)
    at += 2
    for i in 0..<options.sacks.count {
      guard let block = options.sacks[i] else { continue }
      put32(at, block.start.rawValue)
      put32(at + 4, block.end.rawValue)
      at += 8
    }
    optionPadding(toMultipleOf: 4)
  }
  while at < dataOffset {
    output[at] = 0
    at += 1
  }
  if payload.count > 0 {
    output.baseAddress!.advanced(by: dataOffset).update(from: payload.baseAddress!, count: payload.count)
  }
  return dataOffset + payload.count
}

/// Incremental Internet checksum over logically concatenated spans. Odd
/// byte boundaries carry into the next span exactly as RFC 1071 requires;
/// no temporary concatenation is needed for zero-copy transmit.
public struct TcpInternetChecksum: Equatable, Sendable {
  private var sum: UInt64 = 0
  private var pendingHigh: UInt8?

  public init() {}

  private mutating func add(_ word: UInt64) {
    sum += word
    sum = (sum & 0xffff) + (sum >> 16)
  }

  public mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) {
    guard let base = bytes.baseAddress, bytes.count > 0 else { return }
    var index = 0
    if let high = pendingHigh {
      add(UInt64(high) << 8 | UInt64(base[0]))
      pendingHigh = nil
      index = 1
    }
    while index + 1 < bytes.count {
      add(UInt64(base[index]) << 8 | UInt64(base[index + 1]))
      index += 2
    }
    if index < bytes.count { pendingHigh = base[index] }
  }

  public mutating func appendUInt16(_ value: UInt16) {
    var pair: (UInt8, UInt8) = (UInt8(value >> 8), UInt8(value & 0xff))
    withUnsafeBytes(of: &pair) { raw in
      append(UnsafeBufferPointer(start: raw.baseAddress!.assumingMemoryBound(to: UInt8.self), count: 2))
    }
  }

  public mutating func appendUInt32(_ value: UInt32) {
    appendUInt16(UInt16(value >> 16))
    appendUInt16(UInt16(value & 0xffff))
  }

  /// IPv4 pseudo-header: source, destination, zero/protocol and TCP length.
  public mutating func appendIPv4PseudoHeader(
    source: UnsafeBufferPointer<UInt8>, destination: UnsafeBufferPointer<UInt8>, tcpLength: Int
  ) {
    guard source.count == 4, destination.count == 4 else { return }
    append(source)
    append(destination)
    appendUInt16(UInt16(6))
    appendUInt16(UInt16(truncatingIfNeeded: tcpLength))
  }

  /// IPv6 pseudo-header: source, destination, upper-layer length and next
  /// header. The caller supplies the final next-header value after any
  /// extension headers.
  public mutating func appendIPv6PseudoHeader(
    source: UnsafeBufferPointer<UInt8>, destination: UnsafeBufferPointer<UInt8>, tcpLength: Int,
    nextHeader: UInt8 = 6
  ) {
    guard source.count == 16, destination.count == 16 else { return }
    append(source)
    append(destination)
    appendUInt32(UInt32(tcpLength))
    appendUInt16(0)
    appendUInt16(UInt16(nextHeader))
  }

  public func finish() -> UInt16 {
    var copy = self
    if let high = copy.pendingHigh {
      copy.add(UInt64(high) << 8)
      copy.pendingHigh = nil
    }
    var folded = copy.sum
    while folded >> 16 != 0 { folded = (folded & 0xffff) + (folded >> 16) }
    return ~UInt16(folded & 0xffff)
  }
}
