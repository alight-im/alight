/// Fatal-fault report cause in the packed `TarwinCrash/report` reason word.
/// The low sixteen bits are the crash-report cause number and the high sixteen
/// bits are the TIR runtime diagnostic or zero. This numbering is the public
/// crash-report domain; it is deliberately not the `ExceptionMessageWire`
/// fault-kind numbering even though both describe the same machine faults.
public enum CrashReportCause: Equatable, Sendable {
  case exception(SynchronousFaultKind)
  case memoryError

  /// Whether this value has the one canonical reason spelling. Only a zero
  /// TIR trap code can make a constructible cause non-canonical.
  public var isCanonical: Bool {
    switch self {
    case .memoryError:
      true
    case .exception(let kind):
      SynchronousFaultReportWire.isCanonical(kind)
    }
  }

  /// The packed reason word, or nil when the cause has no canonical spelling.
  public var packedReason: UInt32? {
    guard isCanonical else { return nil }
    switch self {
    case .memoryError:
      return 15
    case .exception(let kind):
      return SynchronousFaultReportWire.number(of: kind)
        | (SynchronousFaultReportWire.runtimeCode(of: kind) << 16)
    }
  }

  /// Decode the one canonical spelling of a packed reason word. Unknown cause
  /// numbers and impossible cause/TIR combinations are malformed evidence,
  /// never repaired into a nearby cause.
  public static func decode(packedReason reason: UInt32) -> CrashReportCause? {
    let number = reason & 0xffff
    let runtime = reason >> 16
    guard number != 15 else {
      return runtime == 0 ? .memoryError : nil
    }
    guard let kind = SynchronousFaultReportWire.decode(number: number, runtimeCode: runtime)
    else { return nil }
    return .exception(kind)
  }
}

/// One validated crash report. Scalar fields are copied by validation. The
/// register and backtrace words remain transport bytes owned by the caller:
/// their accessors take the same exact message buffer and decode individual
/// little-endian words without allocation.
public struct CrashReportWireMessage: Equatable, Sendable {
  public let cause: CrashReportCause
  /// The exact packed reason word as it appeared on the wire.
  public let reason: UInt32
  public let threadKoid: UInt64
  public let faultingAddress: UInt64
  public let registerCount: Int
  public let backtraceCount: Int
  public let byteCount: Int
  let registerOffset: Int
  let backtraceOffset: Int

  /// Decode register word `index` from the validated message bytes. Nil when
  /// the index is outside the vector or `bytes` is not the exact message extent
  /// validation accepted.
  public func registerWord(in bytes: UnsafeRawBufferPointer, at index: Int) -> UInt64? {
    guard index >= 0, index < registerCount, bytes.count == byteCount else { return nil }
    return CrashReportWire.loadUInt64(bytes, at: registerOffset + index * 8)
  }

  /// Decode backtrace word `index` under the same exact-extent rule as
  /// `registerWord`.
  public func backtraceWord(in bytes: UnsafeRawBufferPointer, at index: Int) -> UInt64? {
    guard index >= 0, index < backtraceCount, bytes.count == byteCount else { return nil }
    return CrashReportWire.loadUInt64(bytes, at: backtraceOffset + index * 8)
  }
}

public enum CrashReportWireParseIssue: Equatable, Sendable {
  case handlesPresent(count: Int)
  case messageTooShort(count: Int)
  case messageTooLong(count: Int)
  case nonzeroTransaction(UInt64)
  case ordinalMismatch(expected: UInt64, actual: UInt64)
  case flagsMismatch(expected: UInt32, actual: UInt32)
  case interfaceVersionMismatch(expected: UInt32, actual: UInt32)
  case nonzeroPadding(offset: Int, value: UInt32)
  case zeroThreadKoid
  case invalidReason(UInt32)
  case invalidRegisterByteCount(UInt64)
  case truncatedBacktraceCount
  case invalidBacktraceCount(UInt64)
  case trailingBytes(expectedEnd: Int, actualEnd: Int)
}

public enum CrashReportWireParseAssessment: Equatable, Sendable {
  case valid(CrashReportWireMessage)
  case refused(CrashReportWireParseIssue)
}

public enum CrashReportWireWriteIssue: Equatable, Sendable {
  case nonCanonicalCause
  case zeroThreadKoid
  case emptyRegisters
  case registerWidthMismatch(expected: Int, actual: Int)
  case messageTooLarge(byteCount: UInt64)
  case outputTooSmall(required: Int, actual: Int)
}

public enum CrashReportWireWriteOutcome: Equatable, Sendable {
  case written(Int)
  case refused(CrashReportWireWriteIssue)
}

/// Canonical kernel codec of the `TarwinCrash/report` channel event. The
/// message is channel wire format v1: transaction zero, ordinal FNV-1a-64 of
/// `TarwinCrash/report`, event flag only, interface version 202612, packed
/// reason, nonzero faulting-thread koid, faulting address, a nonzero whole
/// u64 register byte vector, then a u64-counted backtrace word vector. It
/// carries no handles and no variable padding beyond the one zero u32 at
/// offset 36. The public layout is:
///
/// | Offset | Type | Meaning |
/// |---|---|---|
/// | 0 | u64 | zero transaction: this is unsolicited evidence |
/// | 8 | u64 | ordinal 0x440de9bc711032cc |
/// | 16 | u32 | event flag value 4 |
/// | 20 | u32 | interface version 202612 |
/// | 24 | u64 | nonzero faulting-thread koid |
/// | 32 | u32 | packed cause and TIR-runtime reason |
/// | 36 | u32 | zero padding |
/// | 40 | u64 | faulting address |
/// | 48 | u64 | nonzero register byte count, a multiple of eight |
/// | 56 | u64[] | register words in the machine's crash-report order |
/// | ... | u64 | backtrace word count |
/// | ... | u64[] | backtrace words ending exactly at the message end |
public enum CrashReportWire {
  public static let maximumByteCount = 65_536
  public static let fixedHeaderByteCount = 56
  public static let interfaceVersion: UInt32 = 202_612
  public static let ordinal: UInt64 = 0x440d_e9bc_7110_32cc
  public static let eventFlags: UInt32 = 4

  static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
  }

  static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
    }
    return value
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    for index in 0..<8 {
      output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  /// Exact byte count of a report with these vector widths, or nil when the
  /// shape cannot be a canonical channel message. A register vector is never
  /// empty; the backtrace may be empty.
  public static func byteCount(registerCount: Int, backtraceCount: Int) -> Int? {
    guard registerCount > 0, backtraceCount >= 0,
      registerCount <= maximumByteCount / 8, backtraceCount <= maximumByteCount / 8
    else { return nil }
    let registerBytes = UInt64(registerCount) * 8
    let backtraceBytes = UInt64(backtraceCount) * 8
    let total = UInt64(64) + registerBytes + backtraceBytes
    guard total <= UInt64(maximumByteCount) else { return nil }
    return Int(total)
  }

  /// The same size calculation saturated at `UInt64.max`, used only to report
  /// why an impossible vector shape was refused. It never drives indexing.
  private static func saturatedByteCount(registerCount: Int, backtraceCount: Int) -> UInt64 {
    var total = UInt64(64)
    let registerWords = UInt64(registerCount)
    if registerWords > (UInt64.max - total) / 8 { return .max }
    total += registerWords * 8
    let backtraceWords = UInt64(backtraceCount)
    if backtraceWords > (UInt64.max - total) / 8 { return .max }
    total += backtraceWords * 8
    return total
  }

  private static func writeValidated(
    cause: CrashReportCause,
    threadKoid: UInt64,
    faultingAddress: UInt64,
    registerCount: Int,
    registerWord: (Int) -> UInt64,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportWireWriteOutcome {
    guard let reason = cause.packedReason else { return .refused(.nonCanonicalCause) }
    guard threadKoid != 0 else { return .refused(.zeroThreadKoid) }
    guard registerCount > 0 else { return .refused(.emptyRegisters) }
    guard let total = byteCount(registerCount: registerCount, backtraceCount: backtrace.count)
    else {
      return .refused(
        .messageTooLarge(
          byteCount: saturatedByteCount(
            registerCount: registerCount, backtraceCount: backtrace.count)))
    }
    guard output.count >= total else {
      return .refused(.outputTooSmall(required: total, actual: output.count))
    }

    storeUInt64(0, into: output, at: 0)
    storeUInt64(ordinal, into: output, at: 8)
    storeUInt32(eventFlags, into: output, at: 16)
    storeUInt32(interfaceVersion, into: output, at: 20)
    storeUInt64(threadKoid, into: output, at: 24)
    storeUInt32(reason, into: output, at: 32)
    storeUInt32(0, into: output, at: 36)
    storeUInt64(faultingAddress, into: output, at: 40)
    storeUInt64(UInt64(registerCount * 8), into: output, at: 48)
    var cursor = fixedHeaderByteCount
    for index in 0..<registerCount {
      storeUInt64(registerWord(index), into: output, at: cursor)
      cursor += 8
    }
    storeUInt64(UInt64(backtrace.count), into: output, at: cursor)
    cursor += 8
    for word in backtrace {
      storeUInt64(word, into: output, at: cursor)
      cursor += 8
    }
    return .written(total)
  }

  /// Write one complete canonical report. Validation is total before byte one:
  /// cause, thread identity, register width, wire capacity and output capacity
  /// are all proved first, so a refusal leaves the output untouched. The output
  /// may be larger than the report because channel senders use fixed maximum
  /// buffers; the returned count is the exact message extent and bytes after it
  /// are not part of the message. This architecture-neutral primitive expects
  /// `registers` already to be the public debugger vector, not merely a buffer
  /// of matching width.
  @discardableResult
  public static func write(
    cause: CrashReportCause,
    threadKoid: UInt64,
    faultingAddress: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportWireWriteOutcome {
    writeValidated(
      cause: cause, threadKoid: threadKoid, faultingAddress: faultingAddress,
      registerCount: registers.count, registerWord: { registers[$0] },
      backtrace: backtrace, into: output)
  }

  /// Write a report from an ISA-typed public vector. The vector type carries
  /// the exact width and order proof across producer boundaries, so no raw
  /// diagnostic snapshot can be accepted merely because it has the same word
  /// count.
  @discardableResult
  public static func write(
    cause: CrashReportCause,
    threadKoid: UInt64,
    faultingAddress: UInt64,
    registers vector: PublicCrashRegisterVector,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportWireWriteOutcome {
    writeValidated(
      cause: cause, threadKoid: threadKoid, faultingAddress: faultingAddress,
      registerCount: vector.wordCount, registerWord: { vector.word(at: $0) ?? 0 },
      backtrace: backtrace, into: output)
  }

  /// Write one report for an exception cause. Register input remains the exact
  /// public crash-report vector produced by the machine's crash collector, not
  /// the larger kernel diagnostic exception snapshot: the two register sets are
  /// related evidence but are not the same contract.
  @discardableResult
  public static func write(
    exception kind: SynchronousFaultKind,
    threadKoid: UInt64,
    faultingAddress: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportWireWriteOutcome {
    write(
      cause: .exception(kind), threadKoid: threadKoid,
      faultingAddress: faultingAddress,
      registers: registers, backtrace: backtrace,
      into: output)
  }

  /// Write a report whose typed public vector must belong to the faulting
  /// process's ISA. ISA evidence is part of the same validation-total edge: a
  /// mismatch refuses before byte one rather than emitting a report whose
  /// typed user-side snapshot interpretation is absent by construction.
  @discardableResult
  public static func write(
    cause: CrashReportCause,
    isa: TaskISA,
    threadKoid: UInt64,
    faultingAddress: UInt64,
    registers vector: PublicCrashRegisterVector,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportWireWriteOutcome {
    guard vector.isa == isa else {
      return .refused(
        .registerWidthMismatch(
          expected: PublicCrashRegisterShape.wordCount(for: isa), actual: vector.wordCount))
    }
    return write(
      cause: cause, threadKoid: threadKoid, faultingAddress: faultingAddress,
      registers: vector, backtrace: backtrace, into: output)
  }

  /// Write the public crash report of terminal backing-failure evidence. The
  /// memory owner supplies no synchronous-fault kind or runtime diagnostic;
  /// this helper fixes the cause to `memoryError` while preserving the exact
  /// faulting address, public-width register vector and backtrace captured at
  /// the backing-failure boundary.
  @discardableResult
  public static func write(
    backingFailure evidence: BackingFailureEvidence,
    isa: TaskISA,
    threadKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> CrashReportWireWriteOutcome {
    write(
      cause: .memoryError,
      isa: isa,
      threadKoid: threadKoid,
      faultingAddress: evidence.faultingAddress,
      registers: evidence.registers,
      backtrace: evidence.backtrace,
      into: output)
  }

  /// Validate one complete copied channel message. `handleCount` is the exact
  /// handle-vector length carried beside the bytes; crash reports carry none.
  /// Parsing reads no byte outside `bytes` and produces no partial report.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer, handleCount: Int = 0
  ) -> CrashReportWireParseAssessment {
    guard handleCount == 0 else { return .refused(.handlesPresent(count: handleCount)) }
    guard bytes.count >= 64 else { return .refused(.messageTooShort(count: bytes.count)) }
    guard bytes.count <= maximumByteCount else { return .refused(.messageTooLong(count: bytes.count)) }

    let transaction = loadUInt64(bytes, at: 0)
    guard transaction == 0 else { return .refused(.nonzeroTransaction(transaction)) }
    let actualOrdinal = loadUInt64(bytes, at: 8)
    guard actualOrdinal == ordinal else {
      return .refused(.ordinalMismatch(expected: ordinal, actual: actualOrdinal))
    }
    let flags = loadUInt32(bytes, at: 16)
    guard flags == eventFlags else {
      return .refused(.flagsMismatch(expected: eventFlags, actual: flags))
    }
    let version = loadUInt32(bytes, at: 20)
    guard version == interfaceVersion else {
      return .refused(.interfaceVersionMismatch(expected: interfaceVersion, actual: version))
    }
    let threadKoid = loadUInt64(bytes, at: 24)
    guard threadKoid != 0 else { return .refused(.zeroThreadKoid) }
    let reason = loadUInt32(bytes, at: 32)
    guard let cause = CrashReportCause.decode(packedReason: reason) else {
      return .refused(.invalidReason(reason))
    }
    let padding = loadUInt32(bytes, at: 36)
    guard padding == 0 else { return .refused(.nonzeroPadding(offset: 36, value: padding)) }
    let faultingAddress = loadUInt64(bytes, at: 40)

    let registerBytes64 = loadUInt64(bytes, at: 48)
    guard registerBytes64 != 0, registerBytes64 & 7 == 0,
      registerBytes64 <= UInt64(bytes.count - fixedHeaderByteCount)
    else { return .refused(.invalidRegisterByteCount(registerBytes64)) }
    let registerBytes = Int(registerBytes64)
    let registerEnd = fixedHeaderByteCount + registerBytes
    guard registerEnd + 8 <= bytes.count else { return .refused(.truncatedBacktraceCount) }
    let backtraceCount64 = loadUInt64(bytes, at: registerEnd)
    guard backtraceCount64 <= UInt64((bytes.count - registerEnd - 8) / 8) else {
      return .refused(.invalidBacktraceCount(backtraceCount64))
    }
    let backtraceCount = Int(backtraceCount64)
    let backtraceOffset = registerEnd + 8
    let end = backtraceOffset + backtraceCount * 8
    guard end == bytes.count else {
      return .refused(.trailingBytes(expectedEnd: end, actualEnd: bytes.count))
    }

    return .valid(
      CrashReportWireMessage(
        cause: cause, reason: reason, threadKoid: threadKoid,
        faultingAddress: faultingAddress,
        registerCount: registerBytes / 8, backtraceCount: backtraceCount,
        byteCount: bytes.count,
        registerOffset: fixedHeaderByteCount, backtraceOffset: backtraceOffset))
  }
}
