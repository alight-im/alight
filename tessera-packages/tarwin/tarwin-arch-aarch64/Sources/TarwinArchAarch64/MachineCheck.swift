/// The exception-delivered half of aarch64 machine checks and memory errors
/// (Tarwin section 18.5). RAS error records say which physical page is
/// damaged; the exception syndrome says how the error reached execution. This
/// file decodes the two architected exception forms without deciding policy:
/// ownership lookup, counting, retirement, termination and panic remain the
/// composition's, as they are for `armMemoryErrorAction`.

/// The architected asynchronous error type of an SError exception
/// (`ESR_ELx.ISS.AET`). Reserved encodings are preserved rather than treated
/// as a known containability class.
public struct ArmAsynchronousErrorType: Equatable, Sendable {
  public let rawValue: UInt8

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  /// UC: the error cannot be contained.
  public static let uncontainable = Self(rawValue: 0)
  /// UEU: an uncorrected error from which execution is unrecoverable.
  public static let unrecoverable = Self(rawValue: 1)
  /// UEO: an uncorrected error after which execution can be restarted.
  public static let restartable = Self(rawValue: 2)
  /// UER: an uncorrected error software may be able to recover.
  public static let recoverable = Self(rawValue: 3)
  /// CE: a corrected error.
  public static let corrected = Self(rawValue: 6)

  @_semantics("tarwin.context.any")
  public var isArchitecturallyDefined: Bool { rawValue <= 3 || rawValue == 6 }
  @_semantics("tarwin.context.any")
  public var isCorrected: Bool { rawValue == 6 }
  /// Every architected uncorrected encoding. Containability decides whether
  /// execution can continue; correction state decides the memory-error action.
  @_semantics("tarwin.context.any")
  public var isUncorrected: Bool { rawValue <= 3 }
}

/// What an SError syndrome says about the error.
public enum ArmSErrorKind: Equatable, Sendable {
  /// The syndrome follows the architected encoding and carries this AET.
  case architected(ArmAsynchronousErrorType)
  /// `IDS` is set: all implementation-specific syndrome bits are preserved.
  case implementationDefined(UInt32)
  /// `AET` is a reserved encoding; its three bits are preserved.
  case reserved(UInt8)
}

/// The ISS of an exception whose class is SError.
public struct ArmSErrorSyndrome: Equatable, Sendable {
  /// ESR ISS bits 24 to 0 exactly as read.
  public let iss: UInt32

  /// Nil unless `syndrome` is a well-formed SError syndrome. Future ISS2
  /// definitions are not guessed at: a nonzero ISS2 makes this decoder refuse
  /// the value rather than silently drop evidence.
  @_semantics("tarwin.context.any")
  public init?(syndrome: ArmExceptionSyndrome) {
    guard syndrome.exceptionClass == .sError, !syndrome.hasReservedBits,
      syndrome.syndrome2 == 0
    else { return nil }
    iss = syndrome.syndrome
  }

  /// IDS: bits 23 to 0 are implementation defined rather than the architected
  /// AET encoding.
  @_semantics("tarwin.context.any")
  public var implementationDefined: Bool { iss & (1 << 24) != 0 }

  /// The raw AET field. It is meaningful only when `implementationDefined` is
  /// false.
  @_semantics("tarwin.context.any")
  public var asynchronousErrorType: ArmAsynchronousErrorType {
    ArmAsynchronousErrorType(rawValue: UInt8((iss >> 10) & 7))
  }

  @_semantics("tarwin.context.any")
  public var kind: ArmSErrorKind {
    if implementationDefined { return .implementationDefined(iss) }
    let type = asynchronousErrorType
    return type.isArchitecturallyDefined ? .architected(type) : .reserved(type.rawValue)
  }
}

/// A synchronous external abort or parity/ECC error, decoded from the shared
/// instruction/data-abort fault-status encoding.
public struct ArmExternalMemoryAbort: Equatable, Sendable {
  /// The translation-table walk level when the error was met on a walk;
  /// nil when it was met on the access itself.
  public let tableWalkLevel: Int?
  /// True for the synchronous parity/ECC encodings, false for the external
  /// abort encodings.
  public let parityOrECC: Bool
  /// Whether the excepting access was an instruction fetch.
  public let instructionFetch: Bool

  @_semantics("tarwin.context.any")
  public init(tableWalkLevel: Int?, parityOrECC: Bool, instructionFetch: Bool) {
    self.tableWalkLevel = tableWalkLevel
    self.parityOrECC = parityOrECC
    self.instructionFetch = instructionFetch
  }
}

public enum ArmMemoryErrorKind: Equatable, Sendable {
  case synchronousExternalAbort(ArmExternalMemoryAbort)
  case sError(ArmSErrorKind)
}

/// Memory-error exception evidence. `fromUser` is the vector's exception
/// level fact, not an ownership decision: user memory ownership of a physical
/// page still has to be proved by trusted reverse mappings before section
/// 18.5 permits termination instead of panic.
public struct ArmMemoryErrorException: Equatable, Sendable {
  public let kind: ArmMemoryErrorKind
  public let fromUser: Bool

  @_semantics("tarwin.context.any")
  public init(kind: ArmMemoryErrorKind, fromUser: Bool) {
    self.kind = kind
    self.fromUser = fromUser
  }
}

/// Decode the exception forms section 18.5 handles. Nil means the exception
/// is not memory-error evidence: an ordinary translation or permission fault
/// (section 13.5), an interrupt, a system call, a debug exception or a
/// malformed syndrome.
///
/// The synchronous forms are the architected external-abort and parity/ECC
/// fault statuses (`0x10`, `0x14` plus walk level, `0x18`, and `0x1c` plus
/// walk level). Other abort statuses are memory-manager faults or fatal
/// translation inconsistencies, not machine checks.
@_semantics("tarwin.context.any")
public func armMemoryErrorException(
  slot: ArmExceptionVectorSlot, syndrome: ArmExceptionSyndrome
) -> ArmMemoryErrorException? {
  guard !syndrome.hasReservedBits else { return nil }

  if slot == .currentSP0SError || slot == .currentSPxSError || slot == .lowerA64SError
    || slot == .lowerA32SError
  {
    guard let sError = ArmSErrorSyndrome(syndrome: syndrome) else { return nil }
    return ArmMemoryErrorException(kind: .sError(sError.kind), fromUser: slot.isLowerEL)
  }

  let fromUser: Bool
  let fetch: Bool
  switch slot {
  case .lowerA64Sync:
    guard syndrome.exceptionClass == .instructionAbortLower
      || syndrome.exceptionClass == .dataAbortLower
    else { return nil }
    fromUser = true
    fetch = syndrome.exceptionClass == .instructionAbortLower
  case .currentSP0Sync, .currentSPxSync:
    guard syndrome.exceptionClass == .instructionAbortCurrent
      || syndrome.exceptionClass == .dataAbortCurrent
    else { return nil }
    fromUser = false
    fetch = syndrome.exceptionClass == .instructionAbortCurrent
  default:
    return nil
  }

  let status = UInt8(syndrome.syndrome & 0x3f)
  var tableWalkLevel: Int? = nil
  var parityOrECC = false
  if status == 0x10 {
    // External abort on the access.
  } else if status >= 0x14 && status <= 0x17 {
    tableWalkLevel = Int(status - 0x14)
  } else if status == 0x18 {
    parityOrECC = true
  } else if status >= 0x1c && status <= 0x1f {
    parityOrECC = true
    tableWalkLevel = Int(status - 0x1c)
  } else {
    return nil
  }
  return ArmMemoryErrorException(
    kind: .synchronousExternalAbort(
      ArmExternalMemoryAbort(
        tableWalkLevel: tableWalkLevel, parityOrECC: parityOrECC,
        instructionFetch: fetch)),
    fromUser: fromUser)
}

/// How an aarch64 memory-error exception handler leaves the interrupted
/// context. Process termination itself is not done here: the composition
/// performs every `terminateUserMappings` action while it scans RAS records.
/// This outcome says only whether the interrupted program may be re-entered.
public enum ArmMachineCheckOutcome: Equatable, Sendable {
  /// Return to the interrupted program.
  case resume
  /// The interrupted user thread cannot continue: its process is terminated
  /// (reason `Crashed`, cause `MemoryError`) before any return to user mode.
  case terminateInterruptedThread
  /// The kernel was copying from or to the damaged user page: resume at the
  /// copy routine's fixup, so the copy fails (section 10.3).
  case copyFixup(UInt64)
  case panic
}

/// One memory-error exception on one CPU. The handler decodes the exception,
/// scans the RAS records that are valid at that time, notes each record's
/// `ArmMemoryErrorAction` after applying it, and finishes the scan before
/// asking for the outcome. The event is deliberately small and non-allocating:
/// ownership lookup, per-page corrected-error accounting, retirement and
/// process termination remain composition operations.
///
/// An uncorrected exception is survivable only after a valid record has shown
/// that the damaged memory is confined to user-only pages. Finishing the scan
/// without such evidence is fatal, even when the asynchronous error type says
/// execution could otherwise be restarted or recovered: nothing has proved
/// what was damaged. Reserved and implementation-defined syndromes are fatal
/// for the same reason; Tarwin does not guess containment from syndrome space
/// it does not architecturally understand.
public struct ArmMachineCheckEvent: Equatable, Sendable {
  public let exception: ArmMemoryErrorException
  public private(set) var fatal = false
  public private(set) var consumed = false
  private var containedUncorrectedMemoryError = false
  private var recordScanFinished = false

  @_semantics("tarwin.context.any")
  public init(exception: ArmMemoryErrorException) {
    self.exception = exception
    switch exception.kind {
    case .synchronousExternalAbort:
      // A precise external abort means the excepting access cannot complete.
      consumed = true
    case .sError(let kind):
      switch kind {
      case .architected(let type):
        if type == .uncontainable {
          fatal = true
        } else if type == .unrecoverable {
          consumed = true
        }
      case .implementationDefined, .reserved:
        fatal = true
      }
    }
  }

  /// Whether the exception is architected evidence of an uncorrected error.
  /// Synchronous external-abort and parity/ECC encodings are uncorrected by
  /// construction. Corrected SError is not; malformed asynchronous syndrome
  /// is already fatal rather than being counted here.
  @_semantics("tarwin.context.any")
  private var needsUncorrectedMemoryEvidence: Bool {
    switch exception.kind {
    case .synchronousExternalAbort:
      return true
    case .sError(.architected(let type)):
      return type.isUncorrected
    case .sError(.implementationDefined), .sError(.reserved):
      return false
    }
  }

  /// Note one RAS record's action after the composition has applied its
  /// counting, retirement and termination side effects. `panic` always wins.
  /// Only the action shape produced for an uncorrected error confined to
  /// user-only memory proves the uncorrected exception survivable.
  @_semantics("tarwin.context.any")
  public mutating func note(_ action: ArmMemoryErrorAction) {
    if action.panic { fatal = true }
    if action.retirePage && action.terminateUserMappings {
      containedUncorrectedMemoryError = true
    }
  }

  /// Finish the record scan. This is an explicit step so that forgetting to
  /// scan cannot be mistaken for a scan that found no records.
  @_semantics("tarwin.context.any")
  public mutating func finishRecordScan() {
    recordScanFinished = true
    if needsUncorrectedMemoryEvidence && !containedUncorrectedMemoryError {
      fatal = true
    }
  }

  /// Finish the record scan with the completeness reported by
  /// `armScanRASErrorRecords`. An incomplete scan is not evidence that every
  /// damaging record was found, even when one already observed record proved
  /// some user memory contained: a second kernel or unknown record may remain
  /// unread. Corrected-error polling may use the records already observed,
  /// but an exception outcome cannot rely on a partial scan.
  @_semantics("tarwin.context.any")
  public mutating func finishRecordScan(complete: Bool) {
    finishRecordScan()
    if !complete { fatal = true }
  }

  /// `instructionPointer` is the saved ELR of the interrupted program. An
  /// interrupted user program whose access cannot complete is terminated;
  /// kernel code in the same position may continue only at the exact fixup
  /// of the fault-recoverable user-copy access it was executing.
  @_semantics("tarwin.context.any")
  public func outcome(
    instructionPointer: UInt64, copyFaults: ArmExpectedUserCopyFaults
  ) -> ArmMachineCheckOutcome {
    if !recordScanFinished || fatal { return .panic }
    guard consumed else { return .resume }
    if exception.fromUser { return .terminateInterruptedThread }
    // Only a synchronous data abort proves that the interrupted ELR is the
    // architectural access whose copy table entry can recover the operation.
    // An asynchronous UER/UEO may resume outright; a UEU or an instruction
    // fetch does not prove that exact data access even when its ELR happens
    // to equal a copy-table symbol.
    guard case .synchronousExternalAbort(let abort) = exception.kind,
      !abort.instructionFetch,
      let fixup = copyFaults.fixup(for: instructionPointer)
    else { return .panic }
    return .copyFixup(fixup)
  }
}
