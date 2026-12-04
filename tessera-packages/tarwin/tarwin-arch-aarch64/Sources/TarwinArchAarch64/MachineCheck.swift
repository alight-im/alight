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
