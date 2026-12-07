import TarwinObject

/// Interface version stamped on kernel-produced crash reports. It is the
/// channel wire-format contract date (YYYYMM), not a deployment setting.
public let crashReportWireInterfaceVersion: UInt32 = 202612

/// FNV-1a ordinal of the qualified event name `TarwinCrash/report`, derived
/// exactly as service ordinals are derived by channel wire format v1.
// Invariant: the string is compile-time constant UTF-8 and the arithmetic is
// deliberately wrapping, so no input or host state can change the result.
public func crashReportWireOrdinal() -> UInt64 {
  let service = StaticString("TarwinCrash/report")
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  var index = 0
  while index < service.utf8CodeUnitCount {
    let byte = unsafe service.utf8Start[index]
    hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
    index += 1
  }
  return hash
}

/// The cause carried by a crash report. Ordinary synchronous-fault crashes
/// wrap the exception cause that ended unhandled; `memoryError` is the
/// user-process termination cause required by Tarwin §18.5, which is not a
/// synchronous-fault lane and therefore is not part of `ExceptionCause`.
public enum CrashReportCause: Equatable, Sendable {
  case exception(ExceptionCause)
  case memoryError
}

/// The low sixteen bits are the canonical cause code (the same codes as the
/// exception wire for exception causes, fifteen for memory errors); the high
/// sixteen bits are the TIR runtime code, or zero when absent. This preserves
/// both facts in the single `reason: u32` field LibTessera §20.2 defines.
// Invariant: only canonical cause/TIR combinations are produced; arithmetic
// is fixed-width bit selection.
public func crashReportReasonCode(_ cause: CrashReportCause) -> UInt32 {
  switch cause {
  case .exception(let exception):
    return exceptionCauseCode(exception) | UInt32(exception.tirRuntimeCode ?? 0) << 16
  case .memoryError:
    return 15
  }
}

// Invariant: bit selection only; validation of the combination is
// `exceptionCause`'s exact table.
func crashReportCause(reason: UInt32) -> CrashReportCause? {
  let code = reason & 0xffff
  let tirCode = reason >> 16
  if code == 15 { return tirCode == 0 ? .memoryError : nil }
  guard let cause = exceptionCause(code: code, tirCode: tirCode) else { return nil }
  return .exception(cause)
}

/// The decoded form of one kernel crash report. Its vectors borrow the
/// channel message bytes and are valid only while those bytes are.
@safe
public struct CrashReportWireMessage {
  public let cause: CrashReportCause
  public let threadKoid: UInt64
  public let faultingAddress: UInt64
  /// The report's `registers: Bytes`, validated as whole little-endian u64
  /// register words because every architecture's crash-register layout is a
  /// sequence of those words.
  public let registers: ExceptionWireVector
  public let backtrace: ExceptionWireVector
}

/// Exact serialized length of a crash report with these vector lengths in
/// words, or nil when they are impossible for a canonical report (no
/// architectural register word or a negative count) or cannot fit the §16.1
/// maximum channel message. The 64 bytes before vector elements are the
/// 24-byte channel header, the thread/reason/fault scalar field block
/// (including its alignment padding),
/// and the two vector count words. Register bytes are whole u64 words, so no
/// additional byte padding occurs in the canonical kernel representation.
public func crashReportWireByteCount(registers: Int, backtrace: Int) -> Int? {
  guard registers > 0, backtrace >= 0 else { return nil }
  let (registerBytes, registerOverflow) = registers.multipliedReportingOverflow(by: 8)
  let (backtraceBytes, backtraceOverflow) = backtrace.multipliedReportingOverflow(by: 8)
  let (vectors, vectorOverflow) = registerBytes.addingReportingOverflow(backtraceBytes)
  let (total, totalOverflow) = vectors.addingReportingOverflow(64)
  guard !registerOverflow, !backtraceOverflow, !vectorOverflow, !totalOverflow,
    total <= 65_536
  else { return nil }
  return total
}

/// Encode one crash report as the kernel's canonical `TarwinCrash/report`
/// channel wire-format-v1 event. The transaction word is zero because the
/// report is unsolicited evidence, not an exchange the crashing process can
/// answer. `out` receives exactly the returned byte count. Nil means malformed
/// evidence (no thread, no registers, or a zero TIR trap code) or insufficient
/// output storage.
///
/// The body follows LibTessera §20.2's `CrashReport` declaration order:
/// thread, reason, fault address, register bytes and backtrace words. The
/// reason is the packed cause/TIR representation documented on
/// `crashReportReasonCode`. Register bytes are the architecture-neutral
/// little-endian u64 register words already carried by `ExceptionMessage`;
/// the architecture collector owns their order. The encoding performs one
/// bounded pass and allocates nothing.
// Invariant: every store is preceded by the total-size guard, and each offset
// is a constant or derived from counts included in that guard. The input
// message owns or pins its register/backtrace storage for the call.
public func encodeCrashReport(
  _ message: borrowing ExceptionMessage, cause: CrashReportCause,
  into out: UnsafeMutableRawBufferPointer
) -> Int? {
  guard message.threadKoid != 0, message.processKoid != 0
  else { return nil }
  if case .exception(.tirTrap(let code)) = cause, code == 0 { return nil }
  return unsafe encodeCrashReportFields(
    threadKoid: message.threadKoid, faultingAddress: message.faultingAddress,
    registers: message.registers, backtrace: message.backtrace, cause: cause, into: out)
}

/// Encode the MemoryError report of one terminated process. This is the
/// §18.5 form of the same wire event: the retired system physical page is
/// the report's faulting address and the cause is exactly `memoryError`.
// Invariant: as `encodeCrashReport`.
public func encodeMemoryErrorCrashReport(
  _ evidence: borrowing MemoryErrorCrashEvidence, into out: UnsafeMutableRawBufferPointer
) -> Int? {
  return unsafe encodeCrashReportFields(
    threadKoid: evidence.threadKoid, faultingAddress: evidence.retiredPage,
    registers: evidence.registers, backtrace: evidence.backtrace, cause: .memoryError,
    into: out)
}

// Invariant: every store is preceded by the total-size guard, and each
// offset is a constant or derived from counts included in that guard. The
// input buffers are pinned by the caller for the call.
private func encodeCrashReportFields(
  threadKoid: UInt64, faultingAddress: UInt64,
  registers: UnsafeBufferPointer<UInt64>, backtrace: UnsafeBufferPointer<UInt64>,
  cause: CrashReportCause, into out: UnsafeMutableRawBufferPointer
) -> Int? {
  guard !registers.isEmpty,
    let count = crashReportWireByteCount(
      registers: registers.count, backtrace: backtrace.count),
    out.count >= count, unsafe out.baseAddress != nil
  else { return nil }

  unsafe put64(0, into: out, at: 0)
  unsafe put64(crashReportWireOrdinal(), into: out, at: 8)
  unsafe put32(1 << 2, into: out, at: 16)
  unsafe put32(crashReportWireInterfaceVersion, into: out, at: 20)
  unsafe put64(threadKoid, into: out, at: 24)
  unsafe put32(crashReportReasonCode(cause), into: out, at: 32)
  unsafe put32(0, into: out, at: 36)
  unsafe put64(faultingAddress, into: out, at: 40)
  unsafe put64(UInt64(registers.count * 8), into: out, at: 48)
  var offset = 56
  var registerIndex = 0
  while registerIndex < registers.count {
    unsafe put64(registers[registerIndex], into: out, at: offset)
    registerIndex += 1
    offset += 8
  }
  unsafe put64(UInt64(backtrace.count), into: out, at: offset)
  offset += 8
  var frameIndex = 0
  while frameIndex < backtrace.count {
    unsafe put64(backtrace[frameIndex], into: out, at: offset)
    frameIndex += 1
    offset += 8
  }
  return offset
}

/// Convenience encoder for the ordinary unhandled-exception crash: its report
/// cause is the exception cause that completed the route unhandled.
// Invariant: as `encodeCrashReport`; this adds no second encoding.
public func encodeCrashReport(
  _ message: borrowing ExceptionMessage, into out: UnsafeMutableRawBufferPointer
) -> Int? {
  return unsafe encodeCrashReport(message, cause: .exception(message.cause), into: out)
}

/// Decode and validate one canonical kernel crash report. Validation is exact
/// rather than forgiving: the transaction is zero, the ordinal, event flag
/// and interface version match, alignment padding is zero, the reason has the
/// one spelling of a known cause, registers are a nonzero whole number of u64
/// words and both vectors end exactly at the message end. No bytes outside
/// `bytes` are read.
///
/// The result borrows `bytes`. Copy it before the channel message storage can
/// be reused.
// Invariant: `offset` never advances past `bytes.count` because every read is
// behind an explicit bounds guard. Vector base pointers are formed only after
// both their byte range and the backing buffer were proved.
public func decodeCrashReport(bytes: UnsafeRawBufferPointer) -> CrashReportWireMessage? {
  guard bytes.count >= 64, bytes.count <= 65_536, unsafe bytes.baseAddress != nil,
    unsafe load64(bytes, at: 0) == 0,
    unsafe load64(bytes, at: 8) == crashReportWireOrdinal(),
    unsafe load32(bytes, at: 16) == 1 << 2,
    unsafe load32(bytes, at: 20) == crashReportWireInterfaceVersion,
    unsafe load32(bytes, at: 36) == 0,
    let cause = crashReportCause(reason: unsafe load32(bytes, at: 32))
  else { return nil }

  let registerBytes64 = unsafe load64(bytes, at: 48)
  guard registerBytes64 != 0, registerBytes64 & 7 == 0,
    registerBytes64 <= UInt64(bytes.count - 56)
  else { return nil }
  let registerBytes = Int(registerBytes64)
  let registerCount = registerBytes / 8
  let registerEnd = 56 + registerBytes
  guard registerEnd + 8 <= bytes.count else { return nil }
  let backtraceCount64 = unsafe load64(bytes, at: registerEnd)
  guard backtraceCount64 <= UInt64((bytes.count - registerEnd - 8) / 8) else { return nil }
  let backtraceCount = Int(backtraceCount64)
  let backtraceStart = registerEnd + 8
  let end = backtraceStart + backtraceCount * 8
  guard end == bytes.count else { return nil }

  let base = bytes.baseAddress!
  return unsafe CrashReportWireMessage(
    cause: cause, threadKoid: unsafe load64(bytes, at: 24), faultingAddress: unsafe load64(bytes, at: 40),
    registers: ExceptionWireVector(
      bytes: unsafe UnsafeRawBufferPointer(start: base + 56, count: registerBytes),
      count: registerCount),
    backtrace: ExceptionWireVector(
      bytes: unsafe UnsafeRawBufferPointer(start: base + backtraceStart, count: backtraceCount * 8),
      count: backtraceCount))
}
