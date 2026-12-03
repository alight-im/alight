/// Decoded rv64 `scause`.  The interrupt bit is architectural bit 63 and the
/// code is the remaining low bits.  Unknown codes remain representable so a
/// dispatcher can reject them explicitly instead of collapsing them into a
/// wrong cause.
public struct RvTrapCause: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var isInterrupt: Bool { rawValue & (UInt64(1) << 63) != 0 }
  @_semantics("tarwin.context.any")
  public var code: UInt64 { rawValue & ~(UInt64(1) << 63) }

  @_semantics("tarwin.context.any")
  public static func exception(_ code: UInt64) -> RvTrapCause {
    RvTrapCause(rawValue: code & ~(UInt64(1) << 63))
  }

  @_semantics("tarwin.context.any")
  public static func interrupt(_ code: UInt64) -> RvTrapCause {
    RvTrapCause(rawValue: (code & ~(UInt64(1) << 63)) | (UInt64(1) << 63))
  }

  public static let instructionAddressMisaligned = RvTrapCause.exception(0)
  public static let instructionAccessFault = RvTrapCause.exception(1)
  public static let illegalInstruction = RvTrapCause.exception(2)
  public static let breakpoint = RvTrapCause.exception(3)
  public static let loadAddressMisaligned = RvTrapCause.exception(4)
  public static let loadAccessFault = RvTrapCause.exception(5)
  public static let storeAddressMisaligned = RvTrapCause.exception(6)
  public static let storeAccessFault = RvTrapCause.exception(7)
  public static let environmentCallFromU = RvTrapCause.exception(8)
  public static let environmentCallFromS = RvTrapCause.exception(9)
  public static let environmentCallFromVS = RvTrapCause.exception(10)
  public static let environmentCallFromM = RvTrapCause.exception(11)
  public static let instructionPageFault = RvTrapCause.exception(12)
  public static let loadPageFault = RvTrapCause.exception(13)
  public static let storePageFault = RvTrapCause.exception(15)
  public static let softwareCheck = RvTrapCause.exception(18)
  public static let hardwareError = RvTrapCause.exception(19)

  public static let supervisorSoftwareInterrupt = RvTrapCause.interrupt(1)
  public static let virtualSupervisorSoftwareInterrupt = RvTrapCause.interrupt(2)
  public static let machineSoftwareInterrupt = RvTrapCause.interrupt(3)
  public static let supervisorTimerInterrupt = RvTrapCause.interrupt(5)
  public static let virtualSupervisorTimerInterrupt = RvTrapCause.interrupt(6)
  public static let machineTimerInterrupt = RvTrapCause.interrupt(7)
  public static let supervisorExternalInterrupt = RvTrapCause.interrupt(9)
  public static let virtualSupervisorExternalInterrupt = RvTrapCause.interrupt(10)
  public static let machineExternalInterrupt = RvTrapCause.interrupt(11)
  public static let supervisorGuestExternalInterrupt = RvTrapCause.interrupt(12)
  public static let localCounterOverflowInterrupt = RvTrapCause.interrupt(13)

  @_semantics("tarwin.context.any")
  public var isEnvironmentCallFromUser: Bool {
    !isInterrupt && code == Self.environmentCallFromU.code
  }

  @_semantics("tarwin.context.any")
  public var isPageFault: Bool {
    !isInterrupt && (code == 12 || code == 13 || code == 15)
  }

  @_semantics("tarwin.context.any")
  public var isLoadPageFault: Bool { !isInterrupt && code == 13 }
  @_semantics("tarwin.context.any")
  public var isStorePageFault: Bool { !isInterrupt && code == 15 }
  @_semantics("tarwin.context.any")
  public var isInstructionPageFault: Bool { !isInterrupt && code == 12 }

  /// Access faults are device/physical-memory failures, never demand-page
  /// resolutions; misaligned faults are user or kernel execution errors.
  @_semantics("tarwin.context.any")
  public var isAccessFault: Bool {
    !isInterrupt && (code == 1 || code == 5 || code == 7)
  }

  /// Zicfiss/Zicfilp violations are reported through the software-check
  /// cause with a typed `stval`; the port does not collapse them into ordinary
  /// illegal instructions or memory faults.
  @_semantics("tarwin.context.any")
  public var isSoftwareCheck: Bool { !isInterrupt && code == 18 }
}

/// Type value carried in `stval` for a synchronous software-check exception
/// (cause 18). The CFI encodings distinguish forward-edge landing-pad faults
/// from backward-edge shadow-stack faults. Unknown values remain visible so
/// dispatch can fail closed instead of treating them as either CFI kind.
public struct RvSoftwareCheckType: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let forwardEdgeCFI = RvSoftwareCheckType(rawValue: 2)
  public static let backwardEdgeCFI = RvSoftwareCheckType(rawValue: 3)

  @_semantics("tarwin.context.any")
  public var isKnownCFIType: Bool { rawValue == 2 || rawValue == 3 }
  @_semantics("tarwin.context.any")
  public var isForwardEdgeCFI: Bool { rawValue == 2 }
  @_semantics("tarwin.context.any")
  public var isBackwardEdgeCFI: Bool { rawValue == 3 }
}
