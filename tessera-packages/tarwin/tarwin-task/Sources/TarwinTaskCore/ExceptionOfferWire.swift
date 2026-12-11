/// Routing lane named by one public `TarwinException/offer`. Thread and
/// process lanes must name the exact faulting object; a job lane names one
/// ancestor job selected by routing, and the system crash handler has no
/// subject word.
public enum ExceptionOfferLane: Equatable, Sendable {
  case thread(threadKoid: UInt64)
  case process(processKoid: UInt64)
  case job(jobKoid: UInt64)
  case systemCrashHandler

  var number: UInt32 {
    switch self {
    case .thread: 1
    case .process: 2
    case .job: 3
    case .systemCrashHandler: 4
    }
  }

  var subject: UInt64 {
    switch self {
    case .thread(let koid): koid
    case .process(let koid): koid
    case .job(let koid): koid
    case .systemCrashHandler: 0
    }
  }

  /// The lane subject facts that make the offer unambiguous before either
  /// side can interpret it. Job ancestry itself remains routing evidence
  /// outside this codec, so a job lane needs only a nonzero subject here.
  func isCanonical(threadKoid: UInt64, processKoid: UInt64) -> Bool {
    switch self {
    case .thread(let koid): koid != 0 && koid == threadKoid
    case .process(let koid): koid != 0 && koid == processKoid
    case .job(let koid): koid != 0
    case .systemCrashHandler: true
    }
  }
}

/// One validated exception offer. Scalars are copied by validation. Register
/// and backtrace words remain in the caller-owned channel bytes and are
/// decoded individually in little-endian order without allocation.
public struct ExceptionOfferWireMessage: Equatable, Sendable {
  public let kind: SynchronousFaultKind
  /// Exact TIR runtime diagnostic field, zero when the cause carries none.
  public let runtimeCode: UInt32
  public let exchange: UInt64
  public let lane: ExceptionOfferLane
  public let threadKoid: UInt64
  public let processKoid: UInt64
  public let faultingAddress: UInt64
  public let registerCount: Int
  public let backtraceCount: Int
  public let byteCount: Int
  let registerOffset: Int
  let backtraceOffset: Int

  public func registerWord(in bytes: UnsafeRawBufferPointer, at index: Int) -> UInt64? {
    guard index >= 0, index < registerCount, bytes.count == byteCount else { return nil }
    return ExceptionOfferWire.loadUInt64(bytes, at: registerOffset + index * 8)
  }

  public func backtraceWord(in bytes: UnsafeRawBufferPointer, at index: Int) -> UInt64? {
    guard index >= 0, index < backtraceCount, bytes.count == byteCount else { return nil }
    return ExceptionOfferWire.loadUInt64(bytes, at: backtraceOffset + index * 8)
  }
}

public enum ExceptionOfferWireParseIssue: Equatable, Sendable {
  case handlesPresent(count: Int)
  case messageTooShort(count: Int)
  case messageTooLong(count: Int)
  case zeroExchange
  case ordinalMismatch(expected: UInt64, actual: UInt64)
  case flagsMismatch(expected: UInt32, actual: UInt32)
  case interfaceVersionMismatch(expected: UInt32, actual: UInt32)
  case invalidCause(number: UInt32, runtimeCode: UInt32)
  case nonzeroPadding(offset: Int, value: UInt32)
  case zeroThreadKoid
  case zeroProcessKoid
  case invalidLane(number: UInt32, subject: UInt64)
  case laneSubjectMismatch(number: UInt32, subject: UInt64, expected: UInt64)
  case invalidRegisterCount(UInt64)
  case truncatedBacktraceCount
  case invalidBacktraceCount(UInt64)
  case trailingBytes(expectedEnd: Int, actualEnd: Int)
}

public enum ExceptionOfferWireParseAssessment: Equatable, Sendable {
  case valid(ExceptionOfferWireMessage)
  case refused(ExceptionOfferWireParseIssue)
}

public enum ExceptionOfferWireWriteIssue: Equatable, Sendable {
  case zeroExchange
  case nonCanonicalCause
  case zeroThreadKoid
  case zeroProcessKoid
  case invalidLane
  case emptyRegisters
  case registerWidthMismatch(expected: Int, actual: Int)
  case messageTooLarge(byteCount: UInt64)
  case outputTooSmall(required: Int, actual: Int)
}

public enum ExceptionOfferWireWriteOutcome: Equatable, Sendable {
  case written(Int)
  case refused(ExceptionOfferWireWriteIssue)
}

/// Canonical kernel codec of the public `TarwinException/offer` channel
/// event. The offer uses channel wire format v1: its nonzero transaction is
/// the never-reused exception exchange that `debugAnswerException` later
/// names, flags contain only the event bit, interface version is 202612 and
/// no handles travel with the message. Its fixed layout is:
///
/// | Offset | Type | Meaning |
/// |---|---|---|
/// | 0 | u64 | nonzero exception exchange / transaction |
/// | 8 | u64 | ordinal 0x79fe613341f7a5fa |
/// | 16 | u32 | event flag value 4 |
/// | 20 | u32 | interface version 202612 |
/// | 24 | u32 | public synchronous-fault cause number |
/// | 28 | u32 | lane number, one through four |
/// | 32 | u32 | exact TIR runtime diagnostic or zero |
/// | 36 | u32 | zero padding |
/// | 40 | u64 | nonzero faulting-thread koid |
/// | 48 | u64 | nonzero faulting-process koid |
/// | 56 | u64 | faulting address |
/// | 64 | u64 | lane subject, zero only for the system crash handler |
/// | 72 | u64 | nonzero register word count |
/// | 80 | u64[] | public crash-register words |
/// | ... | u64 | backtrace word count |
/// | ... | u64[] | backtrace words ending exactly at the message end |
public enum ExceptionOfferWire {
  public static let maximumByteCount = 65_536
  public static let fixedHeaderByteCount = 80
  public static let interfaceVersion: UInt32 = 202_612
  public static let ordinal: UInt64 = 0x79fe_6133_41f7_a5fa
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

  /// Exact byte count of an offer with these vector widths, or nil when the
  /// shape cannot be a canonical channel message.
  public static func byteCount(registerCount: Int, backtraceCount: Int) -> Int? {
    guard registerCount > 0, backtraceCount >= 0,
      registerCount <= maximumByteCount / 8, backtraceCount <= maximumByteCount / 8
    else { return nil }
    let registerBytes = UInt64(registerCount) * 8
    let backtraceBytes = UInt64(backtraceCount) * 8
    let total = UInt64(88) + registerBytes + backtraceBytes
    guard total <= UInt64(maximumByteCount) else { return nil }
    return Int(total)
  }

  private static func saturatedByteCount(registerCount: Int, backtraceCount: Int) -> UInt64 {
    var total = UInt64(88)
    let registerWords = UInt64(registerCount)
    if registerWords > (UInt64.max - total) / 8 { return .max }
    total += registerWords * 8
    let backtraceWords = UInt64(backtraceCount)
    if backtraceWords > (UInt64.max - total) / 8 { return .max }
    total += backtraceWords * 8
    return total
  }

  /// Write one complete canonical offer. Validation is total before byte one:
  /// malformed scalar authority, lane inconsistency, vector shape, wire size
  /// and output capacity all refuse without mutating the destination. The
  /// output may be a larger fixed channel buffer; the returned count is the
  /// exact message extent.
  @discardableResult
  private static func writeValidated(
    exchange: UInt64,
    kind: SynchronousFaultKind,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64,
    faultingAddress: UInt64,
    registerCount: Int,
    registerWord: (Int) -> UInt64,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionOfferWireWriteOutcome {
    guard exchange != 0 else { return .refused(.zeroExchange) }
    guard SynchronousFaultReportWire.isCanonical(kind) else { return .refused(.nonCanonicalCause) }
    guard threadKoid != 0 else { return .refused(.zeroThreadKoid) }
    guard processKoid != 0 else { return .refused(.zeroProcessKoid) }
    guard lane.isCanonical(threadKoid: threadKoid, processKoid: processKoid)
    else { return .refused(.invalidLane) }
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

    storeUInt64(exchange, into: output, at: 0)
    storeUInt64(ordinal, into: output, at: 8)
    storeUInt32(eventFlags, into: output, at: 16)
    storeUInt32(interfaceVersion, into: output, at: 20)
    storeUInt32(SynchronousFaultReportWire.number(of: kind), into: output, at: 24)
    storeUInt32(lane.number, into: output, at: 28)
    storeUInt32(SynchronousFaultReportWire.runtimeCode(of: kind), into: output, at: 32)
    storeUInt32(0, into: output, at: 36)
    storeUInt64(threadKoid, into: output, at: 40)
    storeUInt64(processKoid, into: output, at: 48)
    storeUInt64(faultingAddress, into: output, at: 56)
    storeUInt64(lane.subject, into: output, at: 64)
    storeUInt64(UInt64(registerCount), into: output, at: 72)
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

  /// Write one complete canonical offer from words already known to be the
  /// public debugger vector. This architecture-neutral primitive does not
  /// reinterpret a kernel diagnostic snapshot.
  @discardableResult
  public static func write(
    exchange: UInt64,
    kind: SynchronousFaultKind,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64,
    faultingAddress: UInt64,
    registers: UnsafeBufferPointer<UInt64>,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionOfferWireWriteOutcome {
    writeValidated(
      exchange: exchange, kind: kind, lane: lane,
      threadKoid: threadKoid, processKoid: processKoid,
      faultingAddress: faultingAddress,
      registerCount: registers.count, registerWord: { registers[$0] },
      backtrace: backtrace, into: output)
  }

  /// Write an offer from an ISA-typed public vector. The vector type carries
  /// width and debugger-order evidence across producer boundaries; a raw
  /// kernel diagnostic snapshot is never accepted merely because its width is
  /// numerically equal.
  @discardableResult
  public static func write(
    exchange: UInt64,
    kind: SynchronousFaultKind,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64,
    faultingAddress: UInt64,
    registers vector: PublicCrashRegisterVector,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionOfferWireWriteOutcome {
    writeValidated(
      exchange: exchange, kind: kind, lane: lane,
      threadKoid: threadKoid, processKoid: processKoid,
      faultingAddress: faultingAddress,
      registerCount: vector.wordCount, registerWord: { vector.word(at: $0) ?? 0 },
      backtrace: backtrace, into: output)
  }

  /// Write an offer whose typed public vector must belong to the faulting
  /// process's ISA. ISA mismatch refuses before byte one for the same
  /// validation-total reason as every other malformed offer.
  @discardableResult
  public static func write(
    exchange: UInt64,
    kind: SynchronousFaultKind,
    isa: TaskISA,
    lane: ExceptionOfferLane,
    threadKoid: UInt64,
    processKoid: UInt64,
    faultingAddress: UInt64,
    registers vector: PublicCrashRegisterVector,
    backtrace: UnsafeBufferPointer<UInt64>,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionOfferWireWriteOutcome {
    guard vector.isa == isa else {
      return .refused(
        .registerWidthMismatch(
          expected: PublicCrashRegisterShape.wordCount(for: isa), actual: vector.wordCount))
    }
    return write(
      exchange: exchange, kind: kind, lane: lane,
      threadKoid: threadKoid, processKoid: processKoid,
      faultingAddress: faultingAddress,
      registers: vector, backtrace: backtrace,
      into: output)
  }

  /// Validate one complete copied channel message. `handleCount` is the exact
  /// handle-vector length carried beside the bytes; exception offers carry no
  /// handles. Parsing reads no byte outside `bytes` and produces no partial
  /// offer.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer, handleCount: Int = 0
  ) -> ExceptionOfferWireParseAssessment {
    guard handleCount == 0 else { return .refused(.handlesPresent(count: handleCount)) }
    guard bytes.count >= fixedHeaderByteCount else {
      return .refused(.messageTooShort(count: bytes.count))
    }
    guard bytes.count <= maximumByteCount else { return .refused(.messageTooLong(count: bytes.count)) }

    let exchange = loadUInt64(bytes, at: 0)
    guard exchange != 0 else { return .refused(.zeroExchange) }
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
    let causeNumber = loadUInt32(bytes, at: 24)
    let laneNumber = loadUInt32(bytes, at: 28)
    let runtimeCode = loadUInt32(bytes, at: 32)
    guard let kind = SynchronousFaultReportWire.decode(
      number: causeNumber, runtimeCode: runtimeCode)
    else {
      return .refused(.invalidCause(number: causeNumber, runtimeCode: runtimeCode))
    }
    let padding = loadUInt32(bytes, at: 36)
    guard padding == 0 else { return .refused(.nonzeroPadding(offset: 36, value: padding)) }
    let threadKoid = loadUInt64(bytes, at: 40)
    guard threadKoid != 0 else { return .refused(.zeroThreadKoid) }
    let processKoid = loadUInt64(bytes, at: 48)
    guard processKoid != 0 else { return .refused(.zeroProcessKoid) }
    let faultingAddress = loadUInt64(bytes, at: 56)
    let subject = loadUInt64(bytes, at: 64)

    let lane: ExceptionOfferLane
    switch (laneNumber, subject != 0) {
    case (1, true):
      guard subject == threadKoid else {
        return .refused(
          .laneSubjectMismatch(number: laneNumber, subject: subject, expected: threadKoid))
      }
      lane = .thread(threadKoid: subject)
    case (2, true):
      guard subject == processKoid else {
        return .refused(
          .laneSubjectMismatch(number: laneNumber, subject: subject, expected: processKoid))
      }
      lane = .process(processKoid: subject)
    case (3, true):
      lane = .job(jobKoid: subject)
    case (4, false):
      lane = .systemCrashHandler
    default:
      return .refused(.invalidLane(number: laneNumber, subject: subject))
    }

    let registerCount64 = loadUInt64(bytes, at: 72)
    guard registerCount64 != 0,
      registerCount64 <= UInt64((bytes.count - fixedHeaderByteCount) / 8)
    else { return .refused(.invalidRegisterCount(registerCount64)) }
    let registerCount = Int(registerCount64)
    let registerEnd = fixedHeaderByteCount + registerCount * 8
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
      ExceptionOfferWireMessage(
        kind: kind, runtimeCode: runtimeCode, exchange: exchange, lane: lane,
        threadKoid: threadKoid, processKoid: processKoid,
        faultingAddress: faultingAddress,
        registerCount: registerCount, backtraceCount: backtraceCount,
        byteCount: bytes.count,
        registerOffset: fixedHeaderByteCount, backtraceOffset: backtraceOffset))
  }
}
