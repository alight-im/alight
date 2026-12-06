// Channel wire format v1 (LibTessera.md section 10.3).
//
// Little-endian. A message is the 24-byte header followed by the body. Fixed
// fields sit at their natural alignment; every variable-length value (String,
// Bytes, Vector) is a u64 count followed by its elements, padded to the next
// 8-byte boundary. Optional<T> is a u64 presence word then T. A handle is a
// u32 index into the message's handle array, 0xFFFF_FFFF for none.

/// Canonical wire padding is zero. Checking it at the shared cursor keeps
/// malformed or ambiguously encoded bytes from becoming a second spelling of
/// one logical message.
@inline(__always)
func wirePaddingIsZero(_ bytes: UnsafeRawBufferPointer, from lower: Int, to upper: Int) -> Bool {
  for index in lower..<upper where bytes[index] != 0 { return false }
  return true
}

public struct MessageFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let response = MessageFlags(rawValue: 1 << 0)
  public static let error = MessageFlags(rawValue: 1 << 1)
  public static let event = MessageFlags(rawValue: 1 << 2)
}

public struct MessageHeader: Equatable, Sendable {
  public var transactionId: UInt64
  public var ordinal: UInt64
  public var flags: MessageFlags
  /// Interface version as YYYYMM.
  public var version: UInt32
  public static let byteCount = 24

  public init(transactionId: UInt64 = 0, ordinal: UInt64, flags: MessageFlags = MessageFlags(rawValue: 0), version: UInt32)
  {
    self.transactionId = transactionId
    self.ordinal = ordinal
    self.flags = flags
    self.version = version
  }

  public init?(wire b: UnsafeRawBufferPointer) {
    guard b.count >= Self.byteCount else { return nil }
    transactionId = Wire.u64(b, 0)
    ordinal = Wire.u64(b, 8)
    flags = MessageFlags(rawValue: Wire.u32(b, 16))
    version = Wire.u32(b, 20)
  }

  public func encode(into b: UnsafeMutableRawBufferPointer) {
    Wire.put(transactionId, b, 0)
    Wire.put(ordinal, b, 8)
    Wire.put(flags.rawValue, b, 16)
    Wire.put(version, b, 20)
  }

  /// A method's ordinal: FNV-1a 64 of "ServiceName/MethodName".
  public static func ordinal(service: StaticString, method: StaticString) -> UInt64 {
    let prime: UInt64 = 0x0000_0100_0000_01b3
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in UnsafeBufferPointer(start: service.utf8Start, count: service.utf8CodeUnitCount) {
      hash = (hash ^ UInt64(byte)) &* prime
    }
    hash = (hash ^ UInt64(UInt8(ascii: "/"))) &* prime
    for byte in UnsafeBufferPointer(start: method.utf8Start, count: method.utf8CodeUnitCount) {
      hash = (hash ^ UInt64(byte)) &* prime
    }
    return hash
  }

  public static func ordinal(_ qualified: UnsafeRawBufferPointer) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in qualified { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    return hash
  }
}

/// Writes a message into caller storage. Running out of room latches
/// `overflowed` and stops writing; `finish()` then reports `bufferTooSmall`,
/// so a sequence of puts needs one check, at the end.
public struct MessageEncoder {
  public let bytes: UnsafeMutableRawBufferPointer
  public let handles: UnsafeMutableBufferPointer<Handle>
  public private(set) var count = 0
  public private(set) var handleCount = 0
  public private(set) var overflowed = false

  /// Limits of one channel message (Tarwin.md section 32).
  public static let maximumBytes = 65_536
  public static let maximumHandles = 64
  public static let noHandle: UInt32 = 0xFFFF_FFFF

  public init(
    bytes: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<Handle> = UnsafeMutableBufferPointer(start: nil, count: 0),
    header: MessageHeader
  ) {
    self.bytes = bytes
    self.handles = handles
    if bytes.count >= MessageHeader.byteCount {
      header.encode(into: bytes)
      count = MessageHeader.byteCount
    } else {
      overflowed = true
    }
  }

  @inline(__always)
  private mutating func reserve(_ size: Int, alignment: Int) -> Int? {
    let start = (count + alignment - 1) & ~(alignment - 1)
    guard !overflowed, start + size <= bytes.count, start + size <= Self.maximumBytes else {
      overflowed = true
      return nil
    }
    for i in count..<start { bytes[i] = 0 }
    count = start + size
    return start
  }

  @inline(__always)
  public mutating func put<T: FixedWidthInteger>(_ value: T) {
    let size = MemoryLayout<T>.size
    if let at = reserve(size, alignment: size) { Wire.put(value, bytes, at) }
  }

  public mutating func put(_ value: Bool) { put(UInt8(value ? 1 : 0)) }

  /// Enumerations travel as u32.
  public mutating func putEnum(_ value: UInt32) { put(value) }

  /// String, Bytes and Vector<u8>: count, bytes, zero padding to 8.
  public mutating func put(bytes value: UnsafeRawBufferPointer) {
    put(UInt64(value.count))
    let padded = (value.count + 7) & ~7
    guard let at = reserve(padded, alignment: 8) else { return }
    if value.count != 0 {
      UnsafeMutableRawBufferPointer(rebasing: bytes[at..<at + value.count]).copyMemory(from: value)
    }
    for i in (at + value.count)..<(at + padded) { bytes[i] = 0 }
  }

  public mutating func put(string value: StaticString) {
    value.withUTF8Buffer { put(bytes: UnsafeRawBufferPointer($0)) }
  }

  /// A fixed-size record inlined at its natural eight-byte boundary, with
  /// no element count: the form fixed ABI records such as PowerInfo take in
  /// an event body. Canonical padding before the record is zero.
  public mutating func putFixed(bytes value: UnsafeRawBufferPointer) {
    guard let at = reserve(value.count, alignment: 8), value.count != 0 else { return }
    UnsafeMutableRawBufferPointer(rebasing: bytes[at..<at + value.count]).copyMemory(from: value)
  }

  /// Opens a Vector<T>: write the element count, then put each element,
  /// then `endVector()`. A negative count is invalid input; it is latched as
  /// an overflow so `finish()` refuses the message rather than trapping or
  /// emitting a huge wire count.
  public mutating func beginVector(count elements: Int) {
    guard elements >= 0 else {
      overflowed = true
      return
    }
    put(UInt64(elements))
  }

  /// Pads the elements of a vector to the 8-byte boundary.
  public mutating func endVector() { _ = reserve(0, alignment: 8) }

  /// Optional<T>: the presence word; put the value after `true`.
  public mutating func putPresence(_ present: Bool) { put(UInt64(present ? 1 : 0)) }

  /// Moves `handle` into the message's handle array and writes its index.
  public mutating func put(handle: Handle?) {
    guard let handle, handle.isValid else {
      put(Self.noHandle)
      return
    }
    guard handleCount < handles.count, handleCount < Self.maximumHandles else {
      overflowed = true
      return
    }
    handles[handleCount] = handle
    put(UInt32(handleCount))
    handleCount += 1
  }

  public mutating func put(error: TesseraError) {
    if let at = reserve(TesseraError.byteCount, alignment: 8) {
      error.encode(into: UnsafeMutableRawBufferPointer(rebasing: bytes[at..<at + 16]))
    }
  }

  /// The message length, padded to a whole 8-byte block.
  public mutating func finish() throws(TesseraError) -> Int {
    _ = reserve(0, alignment: 8)
    if overflowed { throw TesseraError(.bufferTooSmall) }
    return count
  }
}

/// Reads a message from caller storage. Every read is bounds-checked: a
/// short, misaligned or lying message throws `invalidArgument` and never
/// reads outside `bytes`.
public struct MessageDecoder {
  public let bytes: UnsafeRawBufferPointer
  public let handles: UnsafeBufferPointer<Handle>
  public let header: MessageHeader
  public private(set) var offset = MessageHeader.byteCount

  public init(
    bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<Handle> = UnsafeBufferPointer(start: nil, count: 0)
  ) throws(TesseraError) {
    guard let header = MessageHeader(wire: bytes) else { throw TesseraError(.invalidArgument) }
    self.bytes = bytes
    self.handles = handles
    self.header = header
  }

  public var remaining: Int { bytes.count - offset }

  @inline(__always)
  private mutating func take(_ size: Int, alignment: Int) throws(TesseraError) -> Int {
    let start = (offset &+ (alignment - 1)) & ~(alignment - 1)
    guard size >= 0, start >= offset, start <= bytes.count, size <= bytes.count - start,
      wirePaddingIsZero(bytes, from: offset, to: start)
    else {
      throw TesseraError(.invalidArgument)
    }
    offset = start + size
    return start
  }

  @inline(__always)
  public mutating func get<T: FixedWidthInteger>(_: T.Type = T.self) throws(TesseraError) -> T {
    let at = try take(MemoryLayout<T>.size, alignment: MemoryLayout<T>.size)
    return T(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: T.self))
  }

  public mutating func getBool() throws(TesseraError) -> Bool {
    let raw: UInt8 = try get()
    guard raw <= 1 else { throw TesseraError(.invalidArgument) }
    return raw == 1
  }

  /// A fixed-size record inlined at its natural eight-byte boundary, the
  /// mirror of `MessageEncoder.putFixed`. The result borrows the message.
  public mutating func getFixed(size: Int) throws(TesseraError) -> UnsafeRawBufferPointer {
    let at = try take(size, alignment: 8)
    return UnsafeRawBufferPointer(rebasing: bytes[at..<at + size])
  }

  /// Finishes a message whose body has been fully read: zero padding to the
  /// message's eight-byte boundary, then no trailing bytes. New ordinals,
  /// rather than unversioned trailing fields, are the protocol's extension
  /// mechanism.
  public mutating func finish() throws(TesseraError) {
    _ = try take(0, alignment: 8)
    guard offset == bytes.count else { throw TesseraError(.invalidArgument) }
  }

  /// A view into the message; valid as long as the message bytes are.
  public mutating func getBytes() throws(TesseraError) -> UnsafeRawBufferPointer {
    let count: UInt64 = try get()
    guard count <= UInt64(remaining) else { throw TesseraError(.invalidArgument) }
    let length = Int(count)
    guard length <= Int.max - 7 else { throw TesseraError(.invalidArgument) }
    let padded = (length + 7) & ~7
    let at = try take(padded, alignment: 8)
    guard wirePaddingIsZero(bytes, from: at + length, to: at + padded) else {
      throw TesseraError(.invalidArgument)
    }
    return UnsafeRawBufferPointer(rebasing: bytes[at..<at + length])
  }

  /// A String field as a borrowing view. Unlike Bytes, it must be
  /// well-formed UTF-8 before the caller may treat it as text.
  public mutating func getString() throws(TesseraError) -> UnsafeRawBufferPointer {
    let field = try getBytes()
    guard wireValidUTF8(field) else { throw TesseraError(.invalidArgument) }
    return field
  }

  /// The element count of a Vector<T>. `minimumElementSize` bounds the count
  /// by what the message could possibly hold, so a hostile count cannot
  /// drive a long loop.
  public mutating func beginVector(minimumElementSize: Int) throws(TesseraError) -> Int {
    let count: UInt64 = try get()
    guard minimumElementSize > 0, count <= UInt64(remaining / minimumElementSize) else {
      throw TesseraError(.invalidArgument)
    }
    return Int(count)
  }

  public mutating func endVector() throws(TesseraError) { _ = try take(0, alignment: 8) }

  public mutating func getPresence() throws(TesseraError) -> Bool {
    let raw: UInt64 = try get()
    guard raw <= 1 else { throw TesseraError(.invalidArgument) }
    return raw == 1
  }

  /// Nil for the "no handle" index.
  public mutating func getHandle() throws(TesseraError) -> Handle? {
    let index: UInt32 = try get()
    if index == MessageEncoder.noHandle { return nil }
    guard Int(index) < handles.count else { throw TesseraError(.invalidArgument) }
    return handles[Int(index)]
  }

  public mutating func getError() throws(TesseraError) -> TesseraError? {
    let at = try take(TesseraError.byteCount, alignment: 8)
    return TesseraError(wire: UnsafeRawBufferPointer(rebasing: bytes[at..<at + 16]))
  }

  /// For a reply: throws the carried error when the ERROR flag is set. An
  /// error reply's body is exactly one Error.
  public mutating func throwIfErrorReply() throws(TesseraError) {
    guard header.flags.contains(.error) else { return }
    guard remaining == TesseraError.byteCount, let error = try getError() else {
      throw TesseraError(.invalidArgument)
    }
    throw error
  }
}

/// Cursor over a standalone wire-format value (one that is not a channel
/// message and therefore has no 24-byte header). Device and grant listings
/// use this form: the output buffer is exactly the encoded Vector.
struct WireValueCursor {
  let bytes: UnsafeRawBufferPointer
  private(set) var offset = 0

  init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }

  var remaining: Int { bytes.count - offset }
  var atEnd: Bool { offset == bytes.count }

  @inline(__always)
  mutating func take(_ size: Int, alignment: Int) throws(TesseraError) -> Int {
    let start = (offset &+ (alignment - 1)) & ~(alignment - 1)
    guard size >= 0, start >= offset, start <= bytes.count, size <= bytes.count - start,
      wirePaddingIsZero(bytes, from: offset, to: start)
    else {
      throw TesseraError(.invalidArgument)
    }
    offset = start + size
    return start
  }

  @inline(__always)
  mutating func integer<T: FixedWidthInteger>(_: T.Type = T.self) throws(TesseraError) -> T {
    let at = try take(MemoryLayout<T>.size, alignment: MemoryLayout<T>.size)
    return T(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: T.self))
  }

  /// A String or Bytes field: count, bytes, zero padding to 8. The result
  /// borrows the input buffer.
  mutating func fieldBytes(utf8: Bool = false) throws(TesseraError) -> UnsafeRawBufferPointer {
    let count: UInt64 = try integer()
    guard count <= UInt64(remaining) else { throw TesseraError(.invalidArgument) }
    let length = Int(count)
    guard length <= Int.max - 7 else { throw TesseraError(.invalidArgument) }
    let padded = (length + 7) & ~7
    let at = try take(padded, alignment: 8)
    guard wirePaddingIsZero(bytes, from: at + length, to: at + padded) else {
      throw TesseraError(.invalidArgument)
    }
    let field = UnsafeRawBufferPointer(rebasing: bytes[at..<at + length])
    if utf8, !wireValidUTF8(field) { throw TesseraError(.invalidArgument) }
    return field
  }

  mutating func presence() throws(TesseraError) -> Bool {
    let raw: UInt64 = try integer()
    guard raw <= 1 else { throw TesseraError(.invalidArgument) }
    return raw == 1
  }

  mutating func beginVector(minimumElementSize: Int) throws(TesseraError) -> Int {
    let count: UInt64 = try integer()
    guard minimumElementSize > 0, count <= UInt64(remaining / minimumElementSize) else {
      throw TesseraError(.invalidArgument)
    }
    return Int(count)
  }

  mutating func align() throws(TesseraError) { _ = try take(0, alignment: 8) }
}

/// UTF-8 validation without copying the field into a String. The wire
/// format's String type is defined as UTF-8; accepting an invalid byte string
/// here would hand the caller a value outside the contract.
/// The offset at which `bytes` stops being well-formed UTF-8, or nil when
/// the whole buffer is well-formed. For a truncated or structurally invalid
/// sequence this is the sequence's first byte; for a bad continuation byte it
/// is that byte.
func wireInvalidUTF8Offset(_ bytes: UnsafeRawBufferPointer) -> Int? {
  var index = 0
  while index < bytes.count {
    let first = bytes[index]
    if first < 0x80 {
      index += 1
      continue
    }
    let continuationCount: Int
    var code: UInt32
    let minimum: UInt32
    switch first {
    case 0xC2...0xDF:
      continuationCount = 1
      code = UInt32(first & 0x1F)
      minimum = 0x80
    case 0xE0...0xEF:
      continuationCount = 2
      code = UInt32(first & 0x0F)
      minimum = 0x800
    case 0xF0...0xF4:
      continuationCount = 3
      code = UInt32(first & 0x07)
      minimum = 0x1_0000
    default:
      return index
    }
    guard continuationCount < bytes.count - index else { return index }
    for continuation in 1...continuationCount {
      let byte = bytes[index + continuation]
      guard byte & 0xC0 == 0x80 else { return index + continuation }
      code = (code << 6) | UInt32(byte & 0x3F)
    }
    guard code >= minimum, !(0xD800...0xDFFF).contains(code), code <= 0x10_FFFF else {
      return index
    }
    index += continuationCount + 1
  }
  return nil
}

func wireValidUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
  wireInvalidUTF8Offset(bytes) == nil
}

/// Length of the longest well-formed UTF-8 prefix of `bytes` no longer than
/// `maximumCount`, or nil when a malformed sequence begins inside that
/// prefix. A scalar split by the byte limit is left out whole rather than
/// transmitted as malformed UTF-8; bytes after the limit are not inspected.
func wireUTF8PrefixCount(_ bytes: UnsafeRawBufferPointer, maximumCount: Int) -> Int? {
  let limit = min(bytes.count, maximumCount)
  var index = 0
  var accepted = 0
  while index < limit {
    let first = bytes[index]
    if first < 0x80 {
      index += 1
      accepted = index
      continue
    }
    let continuationCount: Int
    var code: UInt32
    let minimum: UInt32
    switch first {
    case 0xC2...0xDF:
      continuationCount = 1
      code = UInt32(first & 0x1F)
      minimum = 0x80
    case 0xE0...0xEF:
      continuationCount = 2
      code = UInt32(first & 0x0F)
      minimum = 0x800
    case 0xF0...0xF4:
      continuationCount = 3
      code = UInt32(first & 0x07)
      minimum = 0x1_0000
    default:
      return nil
    }
    let end = index + continuationCount + 1
    // The scalar is split by the byte limit: it is not part of the prefix,
    // and bytes beyond that limit are irrelevant to what is sent.
    if end > limit {
      // A scalar cut off by the caller's buffer end is malformed input; one
      // cut only by the transmission limit is left out whole.
      if end > bytes.count { return nil }
      break
    }
    for continuation in 1...continuationCount {
      let byte = bytes[index + continuation]
      guard byte & 0xC0 == 0x80 else { return nil }
      code = (code << 6) | UInt32(byte & 0x3F)
    }
    guard code >= minimum, !(0xD800...0xDFFF).contains(code), code <= 0x10_FFFF else {
      return nil
    }
    index = end
    accepted = end
  }
  return accepted
}
