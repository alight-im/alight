// LibTessera.md section 20.2: the crash report the system writes to a
// channel registered with `Crash.setReporter`.

/// One decoded fatal-fault report. The report borrows the channel message's
/// bytes: its register and backtrace vectors are valid only while the buffer
/// passed to `init(wire:handles:)` is.
///
/// A report is unsolicited evidence, not an exception offer whose exchange a
/// handler answers. Its channel transaction word is therefore zero. The
/// report carries no handles, so passing the handle array read beside the
/// message is part of validation rather than convenience.
public struct CrashReport {
  /// Why the process is being terminated. Ordinary synchronous faults carry
  /// the exception cause that completed every exception lane unhandled;
  /// `memoryError` is the memory-termination cause Tarwin requires to remain
  /// distinguishable from a synchronous fault.
  public enum Cause: Equatable, Sendable {
    case exception(ExceptionReport.Cause)
    case memoryError

    /// The TIR runtime diagnostic carried by the packed reason word, when
    /// the cause has one. Memory termination has no runtime diagnostic.
    public var tirRuntimeCode: UInt16? {
      switch self {
      case .exception(let cause): cause.tirRuntimeCode
      case .memoryError: nil
      }
    }
  }

  /// The cause decoded from `reason`.
  public let cause: Cause
  /// LibTessera §20.2's single public reason word. Its low sixteen bits are
  /// the canonical cause code (fifteen for `memoryError`) and its high
  /// sixteen bits the TIR runtime code or zero. Keep this word when forwarding
  /// evidence: it is the exact wire form the system produced.
  public let reason: UInt32
  /// The faulting thread's immutable kernel-object identifier.
  public let threadKoid: UInt64
  public let faultingAddress: UInt64
  /// The architecture-neutral register snapshot, validated as a nonzero
  /// whole number of little-endian u64 words. Their order is the same order
  /// the architecture's crash collector uses for debugger registers.
  public let registers: ExceptionReport.WordVector
  public let backtrace: ExceptionReport.WordVector

  /// Interface version stamped on this train's crash-report event, as YYYYMM.
  public static let interfaceVersion: UInt32 = 202612

  /// The ordinal of `TarwinCrash/report` in channel wire format v1.
  public static var ordinal: UInt64 {
    MessageHeader.ordinal(service: "TarwinCrash", method: "report")
  }

  /// Decode and validate one canonical kernel crash report.
  ///
  /// Validation is exact rather than forgiving. The transaction must be zero,
  /// the ordinal, event flag and interface version must match, alignment
  /// padding must be zero, the thread identifier must be nonzero, the reason
  /// must be the one spelling of a known cause, registers must be a nonzero
  /// whole number of u64 words, both
  /// vectors must end exactly at the message end and the message must carry
  /// no handles. No bytes outside `bytes` are read, no allocation is made and
  /// no partial report is produced.
  public init?(wire bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<Handle>) {
    guard handles.isEmpty, bytes.count >= 64, bytes.count <= MessageEncoder.maximumBytes,
      bytes.baseAddress != nil,
      Wire.u64(bytes, 0) == 0,
      Wire.u64(bytes, 8) == Self.ordinal,
      Wire.u32(bytes, 16) == MessageFlags.event.rawValue,
      Wire.u32(bytes, 20) == Self.interfaceVersion,
      Wire.u32(bytes, 36) == 0
    else { return nil }

    let wireThreadKoid = Wire.u64(bytes, 24)
    guard wireThreadKoid != 0 else { return nil }

    reason = Wire.u32(bytes, 32)
    let lowCause = reason & 0xffff
    let tirCode = reason >> 16
    if lowCause == 15 {
      guard tirCode == 0 else { return nil }
      cause = .memoryError
    } else {
      guard let exception = ExceptionReport.Cause.wireDecoded(code: lowCause, tirCode: tirCode)
      else { return nil }
      cause = .exception(exception)
    }

    let registerBytes64 = Wire.u64(bytes, 48)
    guard registerBytes64 != 0, registerBytes64 & 7 == 0,
      registerBytes64 <= UInt64(bytes.count - 56)
    else { return nil }
    let registerBytes = Int(registerBytes64)
    let registerCount = registerBytes / 8
    let registerEnd = 56 + registerBytes
    guard registerEnd + 8 <= bytes.count else { return nil }
    let backtraceCount64 = Wire.u64(bytes, registerEnd)
    guard backtraceCount64 <= UInt64((bytes.count - registerEnd - 8) / 8) else { return nil }
    let backtraceCount = Int(backtraceCount64)
    let backtraceStart = registerEnd + 8
    let end = backtraceStart + backtraceCount * 8
    guard end == bytes.count else { return nil }

    let base = bytes.baseAddress!
    threadKoid = wireThreadKoid
    faultingAddress = Wire.u64(bytes, 40)
    registers = ExceptionReport.WordVector(
      bytes: UnsafeRawBufferPointer(start: base + 56, count: registerBytes),
      count: registerCount)
    backtrace = ExceptionReport.WordVector(
      bytes: UnsafeRawBufferPointer(start: base + backtraceStart, count: backtraceCount * 8),
      count: backtraceCount)
  }
}
