/// aarch64 exception class (ESR_ELx.EC), kept as a raw representation because
/// newly assigned architecture classes must remain visible to a dispatcher
/// instead of being collapsed into an incorrect fallback.
public struct ArmExceptionClass: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let unknown = ArmExceptionClass(rawValue: 0x00)
  public static let trappedWait = ArmExceptionClass(rawValue: 0x01)
  public static let simdFloatingPointAccess = ArmExceptionClass(rawValue: 0x07)
  public static let pointerAuthentication = ArmExceptionClass(rawValue: 0x09)
  public static let branchTarget = ArmExceptionClass(rawValue: 0x0d)
  public static let illegalExecutionState = ArmExceptionClass(rawValue: 0x0e)
  public static let svc32 = ArmExceptionClass(rawValue: 0x11)
  public static let hvc32 = ArmExceptionClass(rawValue: 0x12)
  public static let smc32 = ArmExceptionClass(rawValue: 0x13)
  public static let svc64 = ArmExceptionClass(rawValue: 0x15)
  public static let hvc64 = ArmExceptionClass(rawValue: 0x16)
  public static let smc64 = ArmExceptionClass(rawValue: 0x17)
  public static let systemInstruction64 = ArmExceptionClass(rawValue: 0x18)
  public static let sveAccess = ArmExceptionClass(rawValue: 0x19)
  public static let eretTrap = ArmExceptionClass(rawValue: 0x1a)
  public static let floatingPointPointerAuthentication = ArmExceptionClass(rawValue: 0x1c)
  public static let smeAccess = ArmExceptionClass(rawValue: 0x1d)
  public static let instructionAbortLower = ArmExceptionClass(rawValue: 0x20)
  public static let instructionAbortCurrent = ArmExceptionClass(rawValue: 0x21)
  public static let pcAlignment = ArmExceptionClass(rawValue: 0x22)
  public static let dataAbortLower = ArmExceptionClass(rawValue: 0x24)
  public static let dataAbortCurrent = ArmExceptionClass(rawValue: 0x25)
  public static let spAlignment = ArmExceptionClass(rawValue: 0x26)
  public static let mopsException = ArmExceptionClass(rawValue: 0x27)
  public static let floatingPointException32 = ArmExceptionClass(rawValue: 0x28)
  public static let floatingPointException64 = ArmExceptionClass(rawValue: 0x2c)
  public static let guardedControlStack = ArmExceptionClass(rawValue: 0x2d)
  public static let sError = ArmExceptionClass(rawValue: 0x2f)
  public static let breakpointLower = ArmExceptionClass(rawValue: 0x30)
  public static let breakpointCurrent = ArmExceptionClass(rawValue: 0x31)
  public static let softwareStepLower = ArmExceptionClass(rawValue: 0x32)
  public static let softwareStepCurrent = ArmExceptionClass(rawValue: 0x33)
  public static let watchpointLower = ArmExceptionClass(rawValue: 0x34)
  public static let watchpointCurrent = ArmExceptionClass(rawValue: 0x35)
  public static let breakpointInstruction32 = ArmExceptionClass(rawValue: 0x38)
  public static let vectorCatch32 = ArmExceptionClass(rawValue: 0x3a)
  public static let breakpointInstruction64 = ArmExceptionClass(rawValue: 0x3c)
}

/// Decoded low bits of an aarch64 exception-syndrome register. The full raw
/// value is retained for diagnostics; interpreted fields never guess at bits
/// outside the architected EC/IL/ISS/ISS2 layout.
public struct ArmExceptionSyndrome: Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var exceptionClass: ArmExceptionClass {
    ArmExceptionClass(rawValue: UInt8((rawValue >> 26) & 0x3f))
  }

  /// IL is set for a trapped 32-bit instruction and clear for a 16-bit one.
  @_semantics("tarwin.context.any")
  public var instructionLength32: Bool { rawValue & (1 << 25) != 0 }
  @_semantics("tarwin.context.any")
  public var immediate16: UInt16 { UInt16(rawValue & 0xffff) }
  @_semantics("tarwin.context.any")
  public var syndrome: UInt32 { UInt32(rawValue & 0x1ff_ffff) }
  @_semantics("tarwin.context.any")
  public var syndrome2: UInt32 { UInt32((rawValue >> 32) & 0xff_ffff) }

  /// Bits above ISS2 are RES0 in the architected register. Nonzero bits mean
  /// the value did not come from a conforming exception entry and must not be
  /// interpreted as trusted syndrome data.
  @_semantics("tarwin.context.any")
  public var hasReservedBits: Bool { rawValue >> 56 != 0 }

  @_semantics("tarwin.context.any")
  public var isInstructionAbort: Bool {
    exceptionClass == .instructionAbortLower || exceptionClass == .instructionAbortCurrent
  }

  @_semantics("tarwin.context.any")
  public var isDataAbort: Bool {
    exceptionClass == .dataAbortLower || exceptionClass == .dataAbortCurrent
  }

  @_semantics("tarwin.context.any")
  public var isSupervisorCall: Bool {
    exceptionClass == .svc32 || exceptionClass == .svc64
  }

  @_semantics("tarwin.context.any")
  public var dataAbort: ArmDataAbortSyndrome? {
    isDataAbort ? ArmDataAbortSyndrome(syndrome: syndrome, syndrome2: syndrome2) : nil
  }
}

/// The fault-status encoding shared by instruction and data aborts. Level
/// interpretation is valid only for translation-table faults (codes 0x0...0xf).
public struct ArmFaultStatus: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  @_semantics("tarwin.context.any")
  public var translationTableLevel: Int? {
    rawValue <= 0x0f ? Int(rawValue & 3) : nil
  }

  @_semantics("tarwin.context.any")
  public var isAddressSizeFault: Bool { rawValue <= 0x03 }
  @_semantics("tarwin.context.any")
  public var isTranslationFault: Bool { (0x04...0x07).contains(rawValue) }
  @_semantics("tarwin.context.any")
  public var isAccessFlagFault: Bool { (0x08...0x0b).contains(rawValue) }
  @_semantics("tarwin.context.any")
  public var isPermissionFault: Bool { (0x0c...0x0f).contains(rawValue) }
  @_semantics("tarwin.context.any")
  public var isSynchronousTagCheckFault: Bool { rawValue == 0x11 }
  @_semantics("tarwin.context.any")
  public var isTLBConflictAbort: Bool { rawValue == 0x30 }
  @_semantics("tarwin.context.any")
  public var isUnsupportedAtomicUpdate: Bool { rawValue == 0x35 }
}

public enum ArmMemoryAccessWidth: UInt8, Equatable, Sendable {
  case byte = 0
  case halfword = 1
  case word = 2
  case doubleword = 3
}

/// ISS interpretation for an EL1/EL2 data abort. All fields preserve the
/// architected bits; `accessWidth` is exposed only when ISV says the access
/// size field is valid.
public struct ArmDataAbortSyndrome: Equatable, Sendable {
  public let syndrome: UInt32
  public let syndrome2: UInt32

  @_semantics("tarwin.context.any")
  public init(syndrome: UInt32, syndrome2: UInt32 = 0) {
    self.syndrome = syndrome
    self.syndrome2 = syndrome2
  }

  /// Inputs are fields already extracted from ESR. High bits are outside the
  /// architectural fields and are retained so diagnostics can reject a value
  /// that was not assembled as claimed.
  @_semantics("tarwin.context.any")
  public var hasOutOfRangeBits: Bool {
    syndrome & ~UInt32(0x1ff_ffff) != 0 || syndrome2 & ~UInt32(0xff_ffff) != 0
  }

  @_semantics("tarwin.context.any")
  public var instructionSyndromeValid: Bool { syndrome & (1 << 24) != 0 }

  @_semantics("tarwin.context.any")
  public var accessWidth: ArmMemoryAccessWidth? {
    guard instructionSyndromeValid else { return nil }
    return ArmMemoryAccessWidth(rawValue: UInt8((syndrome >> 22) & 3))
  }

  @_semantics("tarwin.context.any")
  public var signExtended: Bool { syndrome & (1 << 21) != 0 }
  @_semantics("tarwin.context.any")
  public var syndromeRegister: UInt8 { UInt8((syndrome >> 16) & 0x1f) }
  @_semantics("tarwin.context.any")
  public var sixtyFourBitRegister: Bool { syndrome & (1 << 15) != 0 }
  @_semantics("tarwin.context.any")
  public var acquireRelease: Bool { syndrome & (1 << 14) != 0 }
  @_semantics("tarwin.context.any")
  public var faultNotValid: Bool { syndrome & (1 << 10) != 0 }
  @_semantics("tarwin.context.any")
  public var externalAbort: Bool { syndrome & (1 << 9) != 0 }
  @_semantics("tarwin.context.any")
  public var cacheMaintenance: Bool { syndrome & (1 << 8) != 0 }
  @_semantics("tarwin.context.any")
  public var stageOneTranslationTableWalk: Bool { syndrome & (1 << 7) != 0 }
  @_semantics("tarwin.context.any")
  public var write: Bool { syndrome & (1 << 6) != 0 }

  // Data-abort ISS2 fields. These are zero when unsupported by the CPU or
  // invalid for the fault; they are never inferred.
  @_semantics("tarwin.context.any")
  public var hdbssFault: Bool { syndrome2 & (1 << 11) != 0 }
  @_semantics("tarwin.context.any")
  public var tagAccess: Bool { syndrome2 & (1 << 9) != 0 }
  @_semantics("tarwin.context.any")
  public var guardedControlStackAccess: Bool { syndrome2 & (1 << 8) != 0 }
  @_semantics("tarwin.context.any")
  public var overlay: Bool { syndrome2 & (1 << 6) != 0 }
  @_semantics("tarwin.context.any")
  public var dirtyBit: Bool { syndrome2 & (1 << 5) != 0 }
  @_semantics("tarwin.context.any")
  public var extendedSyndromeRegister: UInt8 { UInt8(syndrome2 & 0x1f) }

  @_semantics("tarwin.context.any")
  public var faultStatus: ArmFaultStatus {
    ArmFaultStatus(rawValue: UInt8(syndrome & 0x3f))
  }
}
