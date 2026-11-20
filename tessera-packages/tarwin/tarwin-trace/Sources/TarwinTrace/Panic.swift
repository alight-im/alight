// Train-private panic format: commit byte, version, two reserved bytes, length
// and CRC32 (little endian); payload TLVs: kind:u8, size:u32, bytes. The writer
// can only address the reserved region through the composition-provided accessors.
public enum PanicLayout {
  public static let header: UInt64 = 12
  public static let maxBytes: UInt64 = 1_048_576
  public static let committed: UInt8 = 0xa5
  public static let causeKind: UInt8 = 5
  public static let causeBytes: UInt64 = 12
  public static let causeRecordBytes: UInt64 = 5 + causeBytes
}

func asciiDigitValue(_ byte: UInt8) -> UInt16 {
  return byte >= 48 && byte <= 57 ? UInt16(byte - 48) : UInt16.max
}

func panicDiagnosticAtHeader(_ get: (UInt64) -> UInt8) -> TarwinDiagnostic? {
  if get(PanicLayout.header) != PanicLayout.causeKind { return nil }
  var declared: UInt64 = 0
  var index: UInt64 = 0
  while index < 4 {
    declared |= UInt64(get(PanicLayout.header + 1 + index)) << (index * 8)
    index += 1
  }
  if declared != PanicLayout.causeBytes { return nil }
  let payload = PanicLayout.header + 5
  var fixed: UInt64 = 0
  while fixed < 7 {
    let expected = TarwinDiagnostic.unexpectedKernelFault.codeByte(fixed)
    if get(payload + fixed) != expected { return nil }
    fixed += 1
  }
  guard let area = TarwinDiagnosticArea(rawValue: get(payload + 7)) else { return nil }
  let thousands = asciiDigitValue(get(payload + 8))
  let hundreds = asciiDigitValue(get(payload + 9))
  let tens = asciiDigitValue(get(payload + 10))
  let ones = asciiDigitValue(get(payload + 11))
  if thousands == UInt16.max || hundreds == UInt16.max || tens == UInt16.max
    || ones == UInt16.max
  {
    return nil
  }
  let number = thousands * 1000 + hundreds * 100 + tens * 10 + ones
  guard let diagnostic = tarwinDiagnostic(area: area, number: number),
    diagnostic.area == .panic && diagnostic.response == .panicKernel
  else { return nil }
  return diagnostic
}

/// Return the cause of a complete committed panic record, or nil when any
/// committed-header, checksum, cause or TLV structure is invalid.
public func panicRecordCause(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> TarwinDiagnostic? {
  if panicSize(capacity, get) == 0 { return nil }
  return panicDiagnosticAtHeader(get)
}
func panicLittleEndian32(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < 4 {
    value |= UInt64(get(at + index)) << (index * 8)
    index += 1
  }
  return value
}

func panicTLVLength(_ length: UInt64, at: UInt64, _ get: (UInt64) -> UInt8) -> UInt64? {
  if at > length || length - at < 5 { return nil }
  let declared = panicLittleEndian32(get, at + 1)
  return declared <= length - at - 5 ? declared : nil
}

func crcByte(_ initial: UInt32, _ byte: UInt8) -> UInt32 {
  var v = initial ^ UInt32(byte)
  var i: UInt64 = 0
  while i < 8 {
    v = (v & 1) == 0 ? v >> 1 : (v >> 1) ^ 0xedb8_8320
    i += 1
  }
  return v
}
public struct PanicWriter {
  public let capacity: UInt64
  public internal(set) var cursor: UInt64 = 0
  public internal(set) var crc: UInt32 = 0xffff_ffff
  public internal(set) var sealed: Bool = false

  public init(capacity: UInt64) {
    self.capacity = capacity
  }

  public mutating func begin(_ put: (UInt64, UInt8) -> Void, _ persist: () -> Void) -> Bool {
    if capacity < PanicLayout.header { return false }
    put(0, 0)
    persist()
    put(1, 1)
    put(2, 0)
    put(3, 0)
    cursor = PanicLayout.header
    crc = 0xffff_ffff
    sealed = false
    return true
  }
  private mutating func byte(_ data: UInt8, _ put: (UInt64, UInt8) -> Void) {
    put(cursor, data)
    crc = crcByte(crc, data)
    cursor += 1
  }
  public mutating func section(
    _ kind: UInt8, _ length: UInt64, _ get: (UInt64) -> UInt8,
    _ put: (UInt64, UInt8) -> Void
  ) -> Bool {
    let limit = capacity > PanicLayout.maxBytes ? PanicLayout.maxBytes : capacity
    if sealed || cursor < PanicLayout.header || cursor > limit || limit - cursor < 5
      || length > limit - cursor - 5 || kind == 0
    {
      return false
    }
    byte(kind, put)
    var i: UInt64 = 0
    while i < 4 {
      byte(UInt8((length >> (i * 8)) & 255), put)
      i += 1
    }
    i = 0
    while i < length {
      byte(get(i), put)
      i += 1
    }
    return true
  }
  public mutating func commit(_ put: (UInt64, UInt8) -> Void, _ persist: () -> Void) -> Bool {
    if cursor <= PanicLayout.header || sealed { return false }
    let digest = UInt64(crc ^ 0xffff_ffff)
    var i: UInt64 = 0
    while i < 4 {
      put(4 + i, UInt8((cursor >> (i * 8)) & 255))
      put(8 + i, UInt8((digest >> (i * 8)) & 255))
      i += 1
    }
    persist()
    put(0, PanicLayout.committed)
    persist()
    sealed = true
    return true
  }
}

public func panicSize(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> UInt64 {
  if capacity < PanicLayout.header || get(0) != PanicLayout.committed || get(1) != 1
    || get(2) != 0 || get(3) != 0
  {
    return 0
  }
  var length: UInt64 = 0
  var expected: UInt64 = 0
  var i: UInt64 = 0
  while i < 4 {
    length = length | (UInt64(get(4 + i)) << (i * 8))
    expected = expected | (UInt64(get(8 + i)) << (i * 8))
    i += 1
  }
  if length < PanicLayout.header + PanicLayout.causeRecordBytes || length > capacity
    || length > PanicLayout.maxBytes || panicDiagnosticAtHeader(get) == nil
  {
    return 0
  }
  var crc: UInt32 = 0xffff_ffff
  i = PanicLayout.header
  while i < length {
    crc = crcByte(crc, get(i))
    i += 1
  }
  if UInt64(crc ^ 0xffff_ffff) != expected { return 0 }
  i = PanicLayout.header + PanicLayout.causeRecordBytes

  // After the cause, the canonical capture order is repeating per-CPU pairs
  // (registers kind 1, backtrace kind 2 for the same zero-based CPU index),
  // then exactly one log tail (3) and one trace tail (4). This ordering is
  // part of the evidence format: the bitset of present kinds alone cannot
  // distinguish one complete all-CPU capture from a partial or reassembled
  // record with a correct checksum.
  var nextCPU: UInt64 = 0
  var expectBacktrace = false
  while i < length {
    let kind = get(i)
    if kind == 3 { break }
    if expectBacktrace {
      if kind != 2 { return 0 }
    } else if kind != 1 || nextCPU >= 4096 {
      return 0
    }
    guard let payloadLength = panicTLVLength(length, at: i, get) else { return 0 }
    let payload = i + 5
    if kind == 1 {
      if payloadLength <= 4 || panicLittleEndian32(get, payload) != nextCPU { return 0 }
      expectBacktrace = true
    } else {
      if payloadLength < 4 || (payloadLength - 4) % 8 != 0
        || panicLittleEndian32(get, payload) != nextCPU
      {
        return 0
      }
      expectBacktrace = false
      nextCPU += 1
    }
    i = payload + payloadLength
  }
  if expectBacktrace || nextCPU == 0 || i >= length || get(i) != 3 { return 0 }
  guard let logLength = panicTLVLength(length, at: i, get) else { return 0 }
  i += 5 + logLength
  if i >= length || get(i) != 4 { return 0 }
  guard let traceLength = panicTLVLength(length, at: i, get) else { return 0 }
  i += 5 + traceLength
  return i == length ? length : 0
}
