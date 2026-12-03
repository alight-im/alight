/// x64 exception vector numbers used by synchronous dispatch.  Values stay
/// raw rather than collapsing newly assigned architectural vectors into an
/// incorrect fallback.
public struct X64ExceptionVector: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let divideError = X64ExceptionVector(rawValue: 0)
  public static let debug = X64ExceptionVector(rawValue: 1)
  public static let nonMaskableInterrupt = X64ExceptionVector(rawValue: 2)
  public static let breakpoint = X64ExceptionVector(rawValue: 3)
  public static let overflow = X64ExceptionVector(rawValue: 4)
  public static let boundRange = X64ExceptionVector(rawValue: 5)
  public static let invalidOpcode = X64ExceptionVector(rawValue: 6)
  public static let deviceNotAvailable = X64ExceptionVector(rawValue: 7)
  public static let doubleFault = X64ExceptionVector(rawValue: 8)
  public static let invalidTSS = X64ExceptionVector(rawValue: 10)
  public static let segmentNotPresent = X64ExceptionVector(rawValue: 11)
  public static let stackFault = X64ExceptionVector(rawValue: 12)
  public static let generalProtection = X64ExceptionVector(rawValue: 13)
  public static let pageFault = X64ExceptionVector(rawValue: 14)
  public static let floatingPointError = X64ExceptionVector(rawValue: 16)
  public static let alignmentCheck = X64ExceptionVector(rawValue: 17)
  public static let machineCheck = X64ExceptionVector(rawValue: 18)
  public static let simdFloatingPoint = X64ExceptionVector(rawValue: 19)
  public static let virtualization = X64ExceptionVector(rawValue: 20)
  public static let controlProtection = X64ExceptionVector(rawValue: 21)
  public static let hvInjection = X64ExceptionVector(rawValue: 28)
  public static let vmmCommunication = X64ExceptionVector(rawValue: 29)
  public static let security = X64ExceptionVector(rawValue: 30)
}

/// Decode one x64 control-protection (#CP) error code.  The low fifteen bits
/// are the architectural cause class and bit fifteen marks a fault inside an
/// enclave. Unknown classes remain representable for fail-closed dispatch.
public struct X64ControlProtectionError: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  public static let nearReturn = X64ControlProtectionError(rawValue: 1)
  public static let farReturnOrIRET = X64ControlProtectionError(rawValue: 2)
  public static let missingEndbranch = X64ControlProtectionError(rawValue: 3)
  public static let restoreSSP = X64ControlProtectionError(rawValue: 4)
  public static let setSSBSY = X64ControlProtectionError(rawValue: 5)

  @_semantics("tarwin.context.any")
  public var causeClass: UInt64 { rawValue & 0x7fff }
  @_semantics("tarwin.context.any")
  public var inEnclave: Bool { rawValue & (1 << 15) != 0 }
  @_semantics("tarwin.context.any")
  public var isKnownCause: Bool { (1...5).contains(causeClass) }
  @_semantics("tarwin.context.any")
  public var hasReservedOrNewBits: Bool { rawValue & ~UInt64(0xffff) != 0 || !isKnownCause }
  @_semantics("tarwin.context.any")
  public var isBackwardEdgeViolation: Bool { causeClass == 1 || causeClass == 2 || causeClass == 4 }
  @_semantics("tarwin.context.any")
  public var isForwardEdgeViolation: Bool { causeClass == 3 }
}

/// Decode one architected page-fault error code.  Every bit is preserved in
/// `rawValue`; interpreted properties are exact architectural facts, never
/// inferred policy such as process ownership or fault resolution.
public struct X64PageFaultError: RawRepresentable, Equatable, Sendable {
  public let rawValue: UInt64

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }

  /// Bits 0...6 plus SGX bit 15 are the architected page-fault fields in
  /// Tarwin's baseline. Other bits remain visible instead of collapsing the
  /// value into a wrong fault; a dispatcher must reject them as unresolved
  /// architectural evidence.
  @_semantics("tarwin.context.any")
  public var hasReservedOrNewBits: Bool { rawValue & ~UInt64(0x807f) != 0 }

  /// Bit 0 is clear for a non-present translation and set for a protection
  /// violation on a present translation.
  @_semantics("tarwin.context.any")
  public var protectionViolation: Bool { rawValue & 1 != 0 }
  @_semantics("tarwin.context.any")
  public var write: Bool { rawValue & 2 != 0 }
  @_semantics("tarwin.context.any")
  public var userAccess: Bool { rawValue & 4 != 0 }
  @_semantics("tarwin.context.any")
  public var reservedBitViolation: Bool { rawValue & 8 != 0 }
  @_semantics("tarwin.context.any")
  public var instructionFetch: Bool { rawValue & 16 != 0 }
  @_semantics("tarwin.context.any")
  public var protectionKeyViolation: Bool { rawValue & 32 != 0 }
  @_semantics("tarwin.context.any")
  public var shadowStackAccess: Bool { rawValue & 64 != 0 }
  @_semantics("tarwin.context.any")
  public var softwareGuardExtension: Bool { rawValue & (1 << 15) != 0 }

  /// The user-memory fault kinds the dispatcher may resolve through the VM
  /// layer. Reserved-bit, protection-key, shadow-stack and SGX violations are
  /// security/corruption failures, never demand mappings.
  @_semantics("tarwin.context.any")
  public var isOrdinaryTranslationFault: Bool {
    !protectionViolation && !reservedBitViolation && !protectionKeyViolation
      && !shadowStackAccess && !softwareGuardExtension && !hasReservedOrNewBits
  }
}
