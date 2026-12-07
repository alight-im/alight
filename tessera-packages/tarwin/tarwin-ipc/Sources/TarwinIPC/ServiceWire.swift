/// The constants of the Tessera IPC wire format v1 (LibTessera §10.3)
/// that every service message shares. Generated encoders and decoders use
/// these operations rather than repeating byte order, alignment or header
/// validation at each method.
public enum ServiceWireFormat {
  /// Bytes of the fixed message header.
  public static var headerBytes: Int { 24 }
  /// The message answers a transaction.
  public static var responseFlag: UInt32 { 1 }
  /// The response body is exactly one structured Error.
  public static var errorFlag: UInt32 { 2 }
  /// The message is a one-way server event.
  public static var eventFlag: UInt32 { 4 }
  /// Every flag bit the wire format defines.
  public static var definedFlags: UInt32 { 7 }
  /// The handle-index value meaning no handle.
  public static var noHandle: UInt32 { 0xffff_ffff }

  /// Whether `alignment` is a natural field alignment admitted by the
  /// format: a power of two no larger than the eight-byte outer block.
  @inline(__always)
  public static func validAlignment(_ alignment: Int) -> Bool {
    alignment == 1 || alignment == 2 || alignment == 4 || alignment == 8
  }

  /// Bytes of padding before `offset` when the next field has `alignment`.
  /// Nil means the alignment is not one the format admits.
  @inline(__always)
  public static func padding(before offset: Int, alignment: Int) -> Int? {
    guard validAlignment(alignment), offset >= 0 else { return nil }
    return (alignment - (offset & (alignment - 1))) & (alignment - 1)
  }
}

/// Derive the service ordinal of one method or event: FNV-1a 64 over the
/// exact UTF-8 bytes `service`, one `/` byte and the exact UTF-8 bytes
/// `method` (LibTessera §10.3). The operation is bytewise and fixed-storage
/// because generated encoders use it in Embedded Swift without building a
/// temporary joined string. It is a pure hash of the wire spelling, not a
/// validation pass: declaration-name validity remains the Kira compiler's.
@_semantics("tarwin.context.any")
public func serviceWireOrdinal(
  service: UnsafeRawBufferPointer,
  method: UnsafeRawBufferPointer
) -> UInt64 {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for index in 0..<service.count {
    hash ^= unsafe UInt64(service[index])
    hash &*= 0x0000_0100_0000_01b3
  }
  hash ^= 47
  hash &*= 0x0000_0100_0000_01b3
  for index in 0..<method.count {
    hash ^= unsafe UInt64(method[index])
    hash &*= 0x0000_0100_0000_01b3
  }
  return hash
}

/// Compose the protocol CalVer word of LibTessera §10.3: decimal year then
/// two decimal month digits (`YYYYMM`, so 2026-10 is 202610). Nil means the
/// month is outside 1...12 or the decimal composition cannot be represented
/// in the header's u32 version field. A service still decides which versions
/// it knows; this helper owns only the canonical numeric spelling.
@_semantics("tarwin.context.any")
public func serviceWireProtocolVersion(year: UInt32, month: UInt32) -> UInt32? {
  guard (1...12).contains(month), year <= (UInt32.max - month) / 100 else { return nil }
  return year * 100 + month
}

/// Split a protocol CalVer word into its year and month when it is in the
/// canonical `YYYYMM` shape. Nil means the low two decimal digits are not a
/// month, so the word is not a CalVer version this helper can reason about.
@_semantics("tarwin.context.any")
public func serviceWireProtocolVersionParts(_ version: UInt32) -> (year: UInt32, month: UInt32)? {
  let month = version % 100
  guard (1...12).contains(month) else { return nil }
  return (version / 100, month)
}

/// The three low flag bits form one of four transport message shapes. Bits
/// above them are not transport routing data: they are preserved as
/// protocol-defined service wire data, exactly as the kernel's existing
/// transaction recognizers preserve them. Contradictory low bits and the
/// transaction rule of each shape remain malformed wire input.
public enum ServiceWireMessageKind: Equatable, Sendable {
  case request
  case response
  case errorResponse
  case event
}

/// One decoded or to-be-written fixed service message header.
public struct ServiceWireHeader: Equatable, Sendable {
  public let transaction: UInt64
  public let ordinal: UInt64
  public let flags: UInt32
  public let version: UInt32

  public init(transaction: UInt64, ordinal: UInt64, flags: UInt32, version: UInt32) {
    self.transaction = transaction
    self.ordinal = ordinal
    self.flags = flags
    self.version = version
  }

  /// The message shape these fields carry, or nil when they are not one
  /// exact wire header. A request or response has a nonzero transaction;
  /// an event has transaction zero, EVENT alone and no answer semantics.
  public var kind: ServiceWireMessageKind? {
    switch flags & ServiceWireFormat.definedFlags {
    case 0 where transaction != 0: return .request
    case 1 where transaction != 0: return .response
    case 3 where transaction != 0: return .errorResponse
    case 4 where transaction == 0: return .event
    default: return nil
    }
  }

  /// Whether this is exactly a request header.
  public var isRequest: Bool { kind == .request }
  /// Whether this is exactly a successful or error response header.
  public var isResponse: Bool { kind == .response || kind == .errorResponse }
  /// Whether this is exactly a one-way event header.
  public var isEvent: Bool { kind == .event }

  /// Write the header as exactly 24 little-endian bytes. False means the
  /// output is shorter than a header or the fields are not a legal message
  /// shape; nothing is written in either case.
  @_semantics("tarwin.context.any")
  public func write(into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard kind != nil, output.count >= ServiceWireFormat.headerBytes else { return false }
    unsafe serviceWirePut64(transaction, into: output, at: 0)
    unsafe serviceWirePut64(ordinal, into: output, at: 8)
    unsafe serviceWirePut32(flags, into: output, at: 16)
    unsafe serviceWirePut32(version, into: output, at: 20)
    return true
  }

  /// Parse exactly the fixed header at the start of `input`. At least the
  /// header must be present; trailing body bytes are the caller's. Nil means
  /// the low transport bits do not form one legal message shape or the
  /// transaction violates that shape's zero/nonzero rule. Protocol-defined
  /// high flag bits are preserved rather than treated as transport errors.
  @_semantics("tarwin.context.any")
  public init?(parsing input: UnsafeRawBufferPointer) {
    guard input.count >= ServiceWireFormat.headerBytes else { return nil }
    self.init(
      transaction: unsafe serviceWireUInt64(input, at: 0),
      ordinal: unsafe serviceWireUInt64(input, at: 8),
      flags: unsafe serviceWireUInt32(input, at: 16),
      version: unsafe serviceWireUInt32(input, at: 20))
    guard kind != nil else { return nil }
  }
}

@inline(__always)
private func serviceWireUInt16(_ input: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
  unsafe UInt16(input[offset]) | UInt16(input[offset + 1]) << 8
}

@inline(__always)
private func serviceWireUInt32(_ input: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  unsafe UInt32(input[offset]) | UInt32(input[offset + 1]) << 8
    | UInt32(input[offset + 2]) << 16 | UInt32(input[offset + 3]) << 24
}

@inline(__always)
private func serviceWireUInt64(_ input: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= unsafe UInt64(input[offset + index]) << UInt64(index * 8) }
  return value
}

@inline(__always)
private func serviceWirePut16(_ value: UInt16, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<2 {
    unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt16(index * 8))
  }
}

@inline(__always)
private func serviceWirePut32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<4 {
    unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

@inline(__always)
private func serviceWirePut64(_ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
  for index in 0..<8 {
    unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

/// The offset at which bytes stop being well-formed UTF-8, or nil when the
/// whole buffer is well-formed. For a truncated or structurally invalid
/// sequence this is the sequence's first byte; for a bad continuation byte it
/// is that byte. String fields are defined as UTF-8, and protocols that
/// report malformed text need the exact byte position rather than a Boolean.
@_semantics("tarwin.context.any")
public func serviceWireInvalidUTF8Offset(_ bytes: UnsafeRawBufferPointer) -> Int? {
  var index = 0
  while index < bytes.count {
    let first = unsafe bytes[index]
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
      let byte = unsafe bytes[index + continuation]
      guard byte & 0xC0 == 0x80 else { return index + continuation }
      code = (code << 6) | UInt32(byte & 0x3F)
    }
    guard code >= minimum, !(0xD800...0xDFFF).contains(code), code <= 0x10_FFFF
    else { return index }
    index += continuationCount + 1
  }
  return nil
}

/// Whether bytes are well-formed UTF-8. Validating in the shared cursor keeps
/// a byte string outside the contract from becoming a String value in
/// generated decoding.
@_semantics("tarwin.context.any")
private func serviceWireValidUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
  unsafe serviceWireInvalidUTF8Offset(bytes) == nil
}

/// Length of the longest well-formed UTF-8 prefix of `bytes` no longer than
/// `maximumCount`, or nil when a malformed sequence begins inside that
/// prefix. A scalar split only by the byte limit is left out whole rather
/// than transmitted as malformed UTF-8; bytes after the limit are not
/// inspected. Generated encoders use this when a protocol imposes a byte
/// limit on a String field, so truncation can never split a scalar.
@_semantics("tarwin.context.any")
public func serviceWireUTF8PrefixCount(
  _ bytes: UnsafeRawBufferPointer, maximumCount: Int
) -> Int? {
  let limit = min(bytes.count, maximumCount)
  var index = 0
  var accepted = 0
  while index < limit {
    let first = unsafe bytes[index]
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
    if end > limit {
      // A scalar cut off by the caller's buffer end is malformed input; one
      // cut only by the transmission limit is left out whole.
      if end > bytes.count { return nil }
      break
    }
    for continuation in 1...continuationCount {
      let byte = unsafe bytes[index + continuation]
      guard byte & 0xC0 == 0x80 else { return nil }
      code = (code << 6) | UInt32(byte & 0x3F)
    }
    guard code >= minimum, !(0xD800...0xDFFF).contains(code), code <= 0x10_FFFF
    else { return nil }
    index = end
    accepted = end
  }
  return accepted
}

/// One decoded handle reference in a message body. `index` is nil exactly
/// for the wire's no-handle sentinel; non-nil indexes have already been
/// validated against the transport-delivered handle array count.
public struct ServiceWireHandleReference: Equatable, Sendable {
  public let index: UInt32?

  public init(index: UInt32?) { self.index = index }
}

/// A fixed-storage writer for one message body. The position is relative to
/// the first body byte; because the fixed header is 24 bytes, body offsets
/// have the same alignment they have in the whole message. Operations return
/// false on malformed geometry or insufficient output storage. Bytes already
/// written to caller scratch are not a publication by themselves: generated
/// code publishes only after every operation has succeeded.
///
/// The writer implements the mechanical rules of §10.3: natural alignment
/// capped at eight bytes with canonical zero padding, little-endian scalars,
/// counts as u64, inline counted elements padded to eight, optional presence
/// as exactly 0 or 1, handles staged in field order and referenced by their
/// u32 array index or `noHandle`, and a final eight-byte block boundary. It
/// intentionally knows no protocol ordinals or generated types;
/// method-specific ordering stays in generated code where it belongs.
@safe
public struct ServiceWireWriter {
  private let output: UnsafeMutableRawBufferPointer
  private let handles: UnsafeMutableBufferPointer<UInt64>?
  public private(set) var position: Int
  /// Handles staged in field order. They remain owned by the caller until
  /// the finished message is entered into a channel write.
  public private(set) var handleCount: Int

  @_semantics("tarwin.context.any")
  public init(
    into output: UnsafeMutableRawBufferPointer,
    handles: UnsafeMutableBufferPointer<UInt64>? = nil
  ) {
    unsafe self.output = output
    unsafe self.handles = unsafe handles
    self.position = 0
    self.handleCount = 0
  }

  public var remaining: Int { unsafe output.count - position }

  /// Advance to the next `alignment` boundary, writing zero padding.
  @_semantics("tarwin.context.any")
  public mutating func align(to alignment: Int) -> Bool {
    guard let padding = ServiceWireFormat.padding(before: position, alignment: alignment),
      padding <= remaining
    else { return false }
    for index in 0..<padding { unsafe output[position + index] = 0 }
    position += padding
    return true
  }

  /// Copy a fixed-size nested structure or scalar image at its natural
  /// alignment. The input must already be in wire byte order; generated code
  /// uses the typed scalar operations for values it has not encoded yet.
  @_semantics("tarwin.context.any")
  public mutating func writeFixed(_ bytes: UnsafeRawBufferPointer, alignment: Int) -> Bool {
    guard align(to: alignment), bytes.count <= remaining else { return false }
    if bytes.count != 0 {
      unsafe output.baseAddress!.advanced(by: position).copyMemory(
        from: bytes.baseAddress!, byteCount: bytes.count)
    }
    position += bytes.count
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func writeUInt8(_ value: UInt8) -> Bool {
    guard remaining >= 1 else { return false }
    unsafe output[position] = value
    position += 1
    return true
  }

  @_semantics("tarwin.context.any")
  public mutating func writeBool(_ value: Bool) -> Bool { writeUInt8(value ? 1 : 0) }

  /// Write one signed 8-bit integer in little-endian two's-complement form.
  @_semantics("tarwin.context.any")
  public mutating func writeInt8(_ value: Int8) -> Bool {
    writeUInt8(UInt8(bitPattern: value))
  }

  @_semantics("tarwin.context.any")
  public mutating func writeUInt16(_ value: UInt16) -> Bool {
    guard align(to: 2), remaining >= 2 else { return false }
    unsafe serviceWirePut16(value, into: output, at: position)
    position += 2
    return true
  }

  /// Write one u32 or enum value. All wire enums are u32.
  @_semantics("tarwin.context.any")
  public mutating func writeUInt32(_ value: UInt32) -> Bool {
    guard align(to: 4), remaining >= 4 else { return false }
    unsafe serviceWirePut32(value, into: output, at: position)
    position += 4
    return true
  }

  /// Write one signed 16-bit integer in little-endian two's-complement form.
  @_semantics("tarwin.context.any")
  public mutating func writeInt16(_ value: Int16) -> Bool {
    writeUInt16(UInt16(bitPattern: value))
  }

  /// Write one signed 32-bit integer in little-endian two's-complement form.
  @_semantics("tarwin.context.any")
  public mutating func writeInt32(_ value: Int32) -> Bool {
    writeUInt32(UInt32(bitPattern: value))
  }

  @_semantics("tarwin.context.any")
  public mutating func writeUInt64(_ value: UInt64) -> Bool {
    guard align(to: 8), remaining >= 8 else { return false }
    unsafe serviceWirePut64(value, into: output, at: position)
    position += 8
    return true
  }

  /// Write one signed 64-bit integer in little-endian two's-complement form.
  @_semantics("tarwin.context.any")
  public mutating func writeInt64(_ value: Int64) -> Bool {
    writeUInt64(UInt64(bitPattern: value))
  }

  /// Write the element count shared by String, Bytes and Vector fields.
  /// Element encoding is generated after this operation; when the last
  /// element is written, `endCountedElements` supplies the required padding.
  @_semantics("tarwin.context.any")
  public mutating func writeCount(_ count: UInt64) -> Bool { writeUInt64(count) }

  /// Open a Vector field after validating its machine count. A negative
  /// count is invalid input and fails the encoding instead of trapping in
  /// the unsigned conversion or becoming a hostile wire count. Generated
  /// code writes each element after this operation and then calls
  /// `endCountedElements`.
  @_semantics("tarwin.context.any")
  public mutating func beginVector(count elements: Int) -> Bool {
    guard elements >= 0 else { return false }
    return writeCount(UInt64(elements))
  }

  /// Close a Vector field's inline elements at the canonical eight-byte
  /// boundary. This is the vector spelling of `endCountedElements`, kept so
  /// generated encoders mirror the wire contract's begin/end structure.
  @_semantics("tarwin.context.any")
  public mutating func endVector() -> Bool { endCountedElements() }

  /// Pad the inline elements of a counted field to the eight-byte block.
  @_semantics("tarwin.context.any")
  public mutating func endCountedElements() -> Bool { align(to: 8) }

  /// Write a Bytes or String value as its count, inline bytes and padding.
  /// Strings are exactly their UTF-8 bytes; no terminator is represented.
  @_semantics("tarwin.context.any")
  public mutating func writeByteVector(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard writeCount(UInt64(bytes.count)), bytes.count <= remaining else { return false }
    if bytes.count != 0 {
      unsafe output.baseAddress!.advanced(by: position).copyMemory(
        from: bytes.baseAddress!, byteCount: bytes.count)
    }
    position += bytes.count
    return endCountedElements()
  }

  /// Write a String field. The bytes are validated as well-formed UTF-8
  /// before anything is published; malformed text bytes are not wire data.
  @_semantics("tarwin.context.any")
  public mutating func writeString(_ utf8: UnsafeRawBufferPointer) -> Bool {
    guard unsafe serviceWireValidUTF8(utf8) else { return false }
    return unsafe writeByteVector(utf8)
  }

  /// Write an Optional presence word. The value's encoding follows only
  /// when `present` is true; absent optionals carry no bytes beyond it.
  @_semantics("tarwin.context.any")
  public mutating func writeOptionalPresence(_ present: Bool) -> Bool {
    writeUInt64(present ? 1 : 0)
  }

  /// Write a handle reference as its index into the message's handle array.
  /// Nil is the wire's all-ones sentinel. The array itself is transport
  /// metadata and never appears in the body. This low-level operation is for
  /// generated code that has already staged its array; `writeHandle` is the
  /// operation that preserves field order mechanically.
  @_semantics("tarwin.context.any")
  public mutating func writeHandleIndex(_ index: UInt32?) -> Bool {
    writeUInt32(index ?? ServiceWireFormat.noHandle)
  }

  /// Stage one handle in the field-order transport array and write its body
  /// index. Nil writes the no-handle sentinel. A zero handle is invalid input
  /// rather than a capability, and exceeding the caller's array or the
  /// channel's 64-handle message limit fails before publication.
  @_semantics("tarwin.context.any")
  public mutating func writeHandle(_ handle: UInt64?) -> Bool {
    guard let handle else { return writeHandleIndex(nil) }
    guard handle != 0, let handles = unsafe self.handles,
      handleCount < handles.count, handleCount < 64
    else { return false }
    let index = handleCount
    guard writeHandleIndex(UInt32(index)) else { return false }
    unsafe handles[index] = handle
    handleCount += 1
    return true
  }

  /// Finish the body at its canonical eight-byte block boundary. The result
  /// is the body byte count to publish, including zero padding. Nil means the
  /// padding did not fit or an alignment rule was violated; the scratch bytes
  /// are not a publishable message.
  @_semantics("tarwin.context.any")
  public mutating func finish() -> Int? {
    align(to: 8) ? position : nil
  }

  /// Write one exact structured Error body. False includes an inexact error
  /// as well as insufficient space: malformed errors are never made wire data.
  @_semantics("tarwin.context.any")
  public mutating func writeError(_ error: ServiceWireError) -> Bool {
    guard error.isWireExact else { return false }
    let packed = UInt64(error.code) | UInt64(error.subsystem) << 32 | UInt64(error.flags) << 48
    return writeUInt64(packed) && writeUInt64(error.detail)
  }
}

/// A bounds-checked reader for one message body, symmetric with
/// `ServiceWireWriter`. Nil means the input is malformed or truncated.
/// Padding is skipped as data but required to be canonical zero, so a
/// logical message has exactly one wire spelling and padding cannot smuggle
/// bytes past a generated decoder.
@safe
public struct ServiceWireReader {
  private let input: UnsafeRawBufferPointer
  public private(set) var position: Int

  @_semantics("tarwin.context.any")
  public init(reading input: UnsafeRawBufferPointer) {
    unsafe self.input = input
    self.position = 0
  }

  public var remaining: Int { unsafe input.count - position }
  public var atEnd: Bool { unsafe input.count == position }

  @_semantics("tarwin.context.any")
  public mutating func align(to alignment: Int) -> Bool {
    guard let padding = ServiceWireFormat.padding(before: position, alignment: alignment),
      padding <= remaining
    else { return false }
    // Canonical wire padding is zero. Accepting nonzero padding would give
    // one logical message more than one spelling and hide bytes the sender
    // may have meant as data.
    for index in 0..<padding {
      if unsafe input[position + index] != 0 { return false }
    }
    position += padding
    return true
  }

  /// Read a fixed-size nested structure or scalar image at its natural
  /// alignment. The returned slice shares the input's lifetime and is never
  /// copied or retained by the reader.
  @_semantics("tarwin.context.any")
  public mutating func readFixed(byteCount: Int, alignment: Int) -> UnsafeRawBufferPointer? {
    guard byteCount >= 0, align(to: alignment), byteCount <= remaining else { return nil }
    let start = position
    position += byteCount
    return unsafe UnsafeRawBufferPointer(
      start: input.baseAddress?.advanced(by: start), count: byteCount)
  }

  @_semantics("tarwin.context.any")
  public mutating func readUInt8() -> UInt8? {
    guard remaining >= 1 else { return nil }
    let value = unsafe input[position]
    position += 1
    return value
  }

  /// Read a Bool. Only the encoding's exact zero and one are booleans; any
  /// other byte is malformed input rather than a truthy value.
  @_semantics("tarwin.context.any")
  public mutating func readBool() -> Bool? {
    guard let byte = readUInt8(), byte <= 1 else { return nil }
    return byte == 1
  }

  /// Read one little-endian two's-complement signed 8-bit integer.
  @_semantics("tarwin.context.any")
  public mutating func readInt8() -> Int8? {
    guard let value = readUInt8() else { return nil }
    return Int8(bitPattern: value)
  }

  @_semantics("tarwin.context.any")
  public mutating func readUInt16() -> UInt16? {
    guard align(to: 2), remaining >= 2 else { return nil }
    let value = unsafe serviceWireUInt16(input, at: position)
    position += 2
    return value
  }

  /// Read one little-endian two's-complement signed 16-bit integer.
  @_semantics("tarwin.context.any")
  public mutating func readInt16() -> Int16? {
    guard let value = readUInt16() else { return nil }
    return Int16(bitPattern: value)
  }

  @_semantics("tarwin.context.any")
  public mutating func readUInt32() -> UInt32? {
    guard align(to: 4), remaining >= 4 else { return nil }
    let value = unsafe serviceWireUInt32(input, at: position)
    position += 4
    return value
  }

  /// Read one little-endian two's-complement signed 32-bit integer.
  @_semantics("tarwin.context.any")
  public mutating func readInt32() -> Int32? {
    guard let value = readUInt32() else { return nil }
    return Int32(bitPattern: value)
  }

  @_semantics("tarwin.context.any")
  public mutating func readUInt64() -> UInt64? {
    guard align(to: 8), remaining >= 8 else { return nil }
    let value = unsafe serviceWireUInt64(input, at: position)
    position += 8
    return value
  }

  /// Read one little-endian two's-complement signed 64-bit integer.
  @_semantics("tarwin.context.any")
  public mutating func readInt64() -> Int64? {
    guard let value = readUInt64() else { return nil }
    return Int64(bitPattern: value)
  }

  /// Read the count of a String, Bytes or Vector field. Generated decoders
  /// additionally apply the element bound their protocol defines before
  /// allocating or iterating; the wire reader proves only representation.
  @_semantics("tarwin.context.any")
  public mutating func readCount() -> UInt64? { readUInt64() }

  /// Read a Vector element count already bounded by the smallest encoding
  /// one element can have. This is the hostile-count rule of the user-side
  /// decoder: a count that cannot physically fit in the remaining message is
  /// malformed before generated code loops or allocates for it.
  @_semantics("tarwin.context.any")
  public mutating func beginVector(minimumElementSize: Int) -> Int? {
    readVectorCount(minimumElementSize: minimumElementSize)
  }

  /// Read a Vector element count already bounded by the smallest encoding
  /// one element can have. This is the hostile-count rule of the user-side
  /// decoder: a count that cannot physically fit in the remaining message is
  /// malformed before generated code loops or allocates for it.
  @_semantics("tarwin.context.any")
  public mutating func readVectorCount(minimumElementSize: Int) -> Int? {
    guard minimumElementSize > 0, let count = readCount(), count <= UInt64(Int.max)
    else { return nil }
    guard Int(count) <= remaining / minimumElementSize else { return nil }
    return Int(count)
  }

  /// Skip the padding after a counted field's inline elements.
  @_semantics("tarwin.context.any")
  public mutating func endCountedElements() -> Bool { align(to: 8) }

  /// Close a Vector field's inline elements, the reader spelling of
  /// `endCountedElements`.
  @_semantics("tarwin.context.any")
  public mutating func endVector() -> Bool { endCountedElements() }

  /// Read a Bytes or String value as a slice of the input. The count must
  /// fit in machine memory and in the remaining message, and the inline
  /// element padding must be present. The slice excludes that padding.
  @_semantics("tarwin.context.any")
  public mutating func readByteVector() -> UnsafeRawBufferPointer? {
    guard let count = readCount(), count <= UInt64(Int.max), Int(count) <= remaining
    else { return nil }
    let start = position
    let byteCount = Int(count)
    position += byteCount
    guard endCountedElements() else { return nil }
    return unsafe UnsafeRawBufferPointer(
      start: input.baseAddress?.advanced(by: start), count: byteCount)
  }

  /// Read an Optional presence word. Only 0 and 1 are legal; nil means
  /// malformed input, while the tuple's Boolean is the presence itself.
  @_semantics("tarwin.context.any")
  public mutating func readOptionalPresence() -> Bool? {
    guard let word = readUInt64(), word <= 1 else { return nil }
    return word == 1
  }

  /// Read a String field as a borrowing UTF-8 byte slice. Malformed UTF-8 is
  /// malformed wire input, not a string with replacement characters.
  @_semantics("tarwin.context.any")
  public mutating func readString() -> UnsafeRawBufferPointer? {
    guard let bytes = unsafe readByteVector(), unsafe serviceWireValidUTF8(bytes) else { return nil }
    return unsafe bytes
  }

  /// Read a handle reference and validate it against the number of handles
  /// the transport delivered with the message. The result is nil for
  /// malformed input; otherwise the reference's `index` is nil exactly for
  /// the no-handle sentinel. This keeps a body index from naming a handle
  /// that was never moved with the message.
  @_semantics("tarwin.context.any")
  public mutating func readHandleIndex(handleCount: Int) -> ServiceWireHandleReference? {
    guard let raw = readUInt32() else { return nil }
    if raw == ServiceWireFormat.noHandle { return ServiceWireHandleReference(index: nil) }
    guard handleCount >= 0, UInt64(raw) < UInt64(handleCount) else { return nil }
    return ServiceWireHandleReference(index: raw)
  }

  /// Finish the body at its canonical eight-byte block boundary and require
  /// that no trailing bytes remain. New method ordinals, not unversioned
  /// trailing fields, are the protocol's extension mechanism.
  @_semantics("tarwin.context.any")
  public mutating func finish() -> Bool { align(to: 8) && atEnd }

  /// Read one structured Error body and require the exact ownership, flag
  /// and detail contract of the error wire type.
  @_semantics("tarwin.context.any")
  public mutating func readError() -> ServiceWireError? {
    guard let packed = readUInt64(), let detail = readUInt64() else { return nil }
    let error = ServiceWireError(
      code: UInt32(truncatingIfNeeded: packed),
      subsystem: UInt16(truncatingIfNeeded: packed >> 32),
      flags: UInt16(truncatingIfNeeded: packed >> 48),
      detail: detail)
    return error.isWireExact ? error : nil
  }
}
