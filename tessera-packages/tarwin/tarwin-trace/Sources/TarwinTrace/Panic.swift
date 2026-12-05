// Train-private panic format: commit byte, version, little-endian CPU-slot
// count:u16, length and CRC32 (little endian); payload TLVs: kind:u8, size:u32,
// bytes. The checksum covers the CPU count followed by the payload. The writer
// can only address the reserved region through the composition-provided accessors.
public enum PanicLayout {
  public static let header: UInt64 = 12
  public static let maxBytes: UInt64 = 1_048_576
  public static let committed: UInt8 = 0xa5
  public static let causeKind: UInt8 = 5
  public static let causeBytes: UInt64 = 12
  public static let causeRecordBytes: UInt64 = 5 + causeBytes
  public static let capturedStopSourceLowest: UInt8 = 1
  public static let capturedStopSourceHighest: UInt8 = 4
  public static let offlineStatus: UInt8 = 0xfe
  public static let unresponsiveStatus: UInt8 = 0xff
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
  guard let diagnostic = parseTarwinDiagnosticCode(
    length: PanicLayout.causeBytes,
    byte: { get(payload + $0) }
  ), diagnostic.area == .panic && diagnostic.response == .panicKernel
  else { return nil }
  return diagnostic
}

/// Return the cause of a complete committed panic record, or nil when any
/// committed-header, checksum, cause or TLV structure is invalid.
public func panicRecordCause(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> TarwinDiagnostic? {
  validatePanicRecord(capacity, get)?.cause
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

  /// Start a record for a machine with exactly `cpuCount` CPU slots. The
  /// count is part of the fixed header so validation can prove that the dense
  /// register/backtrace sequence accounts for every CPU without trusting an
  /// external machine description or a mutable runtime count.
  public mutating func begin(
    cpuCount: UInt64, _ put: (UInt64, UInt8) -> Void, _ persist: () -> Void
  ) -> Bool {
    if capacity < PanicLayout.header || cpuCount == 0 || cpuCount > 4096 { return false }
    put(0, 0)
    persist()
    put(1, 1)
    put(2, UInt8(cpuCount & 255))
    put(3, UInt8((cpuCount >> 8) & 255))
    cursor = PanicLayout.header
    // The checksum covers the CPU-count metadata as well as the TLV payload.
    // Without this, a two-byte header corruption could make a partial capture
    // look like a complete record for a smaller machine while the payload CRC
    // remained unchanged.
    crc = crcByte(crcByte(0xffff_ffff, UInt8(cpuCount & 255)), UInt8((cpuCount >> 8) & 255))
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

/// The fixed-format proof of a committed panic record, produced by one
/// validation pass. `tails` is where the record's log and trace tail payloads
/// are; `validatePanicRecordEvidence` proves their canonical contents before
/// evidence is archived or delivered.
public struct PanicRecordValidation: Sendable {
  public let length: UInt64
  public let cpuCount: UInt64
  public let cause: TarwinDiagnostic
  public let tails: PanicRecordTails
}

/// Validate a committed panic record. Bytes 2...3 of the fixed header carry
/// the little-endian CPU-slot count bound by the writer. Section 28.4
/// requires registers and a backtrace for every CPU, so a dense pair sequence
/// that stops before that count (or continues past it) is invalid even when
/// its checksum is internally consistent.
public func validatePanicRecord(
  _ capacity: UInt64, _ get: (UInt64) -> UInt8
) -> PanicRecordValidation? {
  if capacity < PanicLayout.header || get(0) != PanicLayout.committed || get(1) != 1 {
    return nil
  }
  let cpuCount = UInt64(get(2)) | (UInt64(get(3)) << 8)
  if cpuCount == 0 || cpuCount > 4096 { return nil }
  var length: UInt64 = 0
  var expected: UInt64 = 0
  var i: UInt64 = 0
  while i < 4 {
    length = length | (UInt64(get(4 + i)) << (i * 8))
    expected = expected | (UInt64(get(8 + i)) << (i * 8))
    i += 1
  }
  if length < PanicLayout.header + PanicLayout.causeRecordBytes || length > capacity
    || length > PanicLayout.maxBytes
  {
    return nil
  }
  guard let cause = panicDiagnosticAtHeader(get) else { return nil }
  var crc = crcByte(crcByte(0xffff_ffff, get(2)), get(3))
  i = PanicLayout.header
  while i < length {
    crc = crcByte(crc, get(i))
    i += 1
  }
  if UInt64(crc ^ 0xffff_ffff) != expected { return nil }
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
      if kind != 2 { return nil }
    } else if kind != 1 || nextCPU >= 4096 {
      return nil
    }
    guard let payloadLength = panicTLVLength(length, at: i, get) else { return nil }
    let payload = i + 5
    if kind == 1 {
      if payloadLength <= 4 || panicLittleEndian32(get, payload) != nextCPU { return nil }
      // PN-006's payload is one status byte followed by architecture
      // registers. A captured CPU has registers; the offline and
      // unresponsive markers are the whole evidence for that CPU and carry
      // no fake register bytes.
      let status = get(payload + 4)
      if status == PanicLayout.offlineStatus || status == PanicLayout.unresponsiveStatus {
        if payloadLength != 5 { return nil }
      } else if status >= PanicLayout.capturedStopSourceLowest
        && status <= PanicLayout.capturedStopSourceHighest
      {
        if payloadLength == 5 { return nil }
      } else {
        return nil
      }
      expectBacktrace = true
    } else {
      if payloadLength < 4 || (payloadLength - 4) % 8 != 0
        || panicLittleEndian32(get, payload) != nextCPU
      {
        return nil
      }
      expectBacktrace = false
      nextCPU += 1
    }
    i = payload + payloadLength
  }
  if expectBacktrace || nextCPU != cpuCount || i >= length || get(i) != 3 { return nil }
  guard let logLength = panicTLVLength(length, at: i, get) else { return nil }
  let logOffset = i + 5
  i += 5 + logLength
  if i >= length || get(i) != 4 { return nil }
  guard let traceLength = panicTLVLength(length, at: i, get) else { return nil }
  let traceOffset = i + 5
  i += 5 + traceLength
  guard i == length else { return nil }
  return PanicRecordValidation(
    length: length, cpuCount: cpuCount, cause: cause,
    tails: PanicRecordTails(
      logOffset: logOffset, logBytes: logLength,
      traceOffset: traceOffset, traceBytes: traceLength))
}

/// Validate a committed panic record and return its length, or zero when it
/// is invalid.
public func panicSize(_ capacity: UInt64, _ get: (UInt64) -> UInt8) -> UInt64 {
  validatePanicRecord(capacity, get)?.length ?? 0
}
