import KCore

/// The firmware root the machine's PSCI mechanism was admitted through.
/// The device tree is authoritative when the handoff carries one; the
/// fixed ACPI table is the evidence only when no device-tree root exists.
/// Both paths prove the same interface properties — presence of PSCI and
/// the SMC conduit — so the doorbell transaction itself never branches on
/// which one spoke.
public enum AArch64PSCIDiscoveryPath: Equatable, Sendable {
  case deviceTree
  case acpiFixedTable
}

/// The exact PSCI return codes DEN0022 defines for CPU_ON, plus the
/// unrecognized remainder. A recognized code is exact firmware evidence by
/// name; anything else is terminal evidence carrying the raw value, because
/// a return the specification does not define cannot prove the processor
/// was not started. `alreadyOn` and `onPending` are machine-visible
/// evidence that a start already exists for the target — the one-shot
/// startup controller's failure, never a reason to issue a second doorbell.
public enum AArch64PSCIReturn: Equatable, Sendable {
  case success
  case notSupported
  case invalidParameters
  case denied
  case alreadyOn
  case onPending
  case internalFailure
  case notPresent
  case disabled
  case invalidAddress
  case unrecognized(rawValue: UInt64)

  /// Interpret the SMC64 return word exactly as DEN0022 signed error
  /// space: zero is success, the small negative values are the named
  /// errors and every other bit pattern is unrecognized evidence.
  public init(returnWord: UInt64) {
    switch Int64(bitPattern: returnWord) {
    case 0: self = .success
    case -1: self = .notSupported
    case -2: self = .invalidParameters
    case -3: self = .denied
    case -4: self = .alreadyOn
    case -5: self = .onPending
    case -6: self = .internalFailure
    case -7: self = .notPresent
    case -8: self = .disabled
    case -9: self = .invalidAddress
    default: self = .unrecognized(rawValue: returnWord)
    }
  }
}

/// The exact reason one aarch64 PSCI CPU_ON start cannot be issued or did
/// not start the processor. Validation is total before the one secure
/// monitor call, and a firmware refusal after the call is never retried:
/// the refusal does not prove the doorbell never reached firmware, and a
/// second call could start the same processor twice.
public enum AArch64PSCIStartFailure: Error, Equatable {
  /// The inventory hardware identity cannot be encoded as one MPIDR
  /// affinity value: affinity levels zero through two occupy the low 24
  /// bits, affinity level three bits 32 through 39, and every other bit
  /// must be zero, the same canonical rule the handoff invariant applies.
  case targetHardwareIDNotMPIDR(hardwareID: UInt64)
  /// The secondary kernel entry address is absent or not aligned to one
  /// aarch64 instruction. Firmware cannot validate an address the boot
  /// composition never proved to be an instruction boundary.
  case malformedEntryPoint(address: UInt64)
  /// Firmware refused the issued CPU_ON. The exact return code is the
  /// machine's evidence; the transition is terminal for this processor
  /// rather than a prompt for a speculative second doorbell.
  case firmwareRefusal(AArch64PSCIReturn)
}

/// The exact arguments of one validated CPU_ON secure monitor call. This
/// is evidence construction: boot diagnostics can name what the doorbell
/// carried without re-deriving it from mutable state.
public struct AArch64PSCIStartArguments: Equatable, Sendable {
  /// The SMC64 CPU_ON function identifier, 0xC4000003.
  public let functionID: UInt64
  /// The target processor's MPIDR affinity value.
  public let targetMPIDR: UInt64
  /// The physical address the started processor enters at.
  public let entryPoint: UInt64
  /// The opaque context the started processor's entry reads in x0.
  public let contextID: UInt64

  fileprivate init(functionID: UInt64, targetMPIDR: UInt64, entryPoint: UInt64, contextID: UInt64)
  {
    self.functionID = functionID
    self.targetMPIDR = targetMPIDR
    self.entryPoint = entryPoint
    self.contextID = contextID
  }
}

/// The aarch64 PSCI CPU_ON doorbell transaction. This type owns the exact
/// argument validation and issue shape — one release fence over the
/// already written startup transition fields, then exactly one secure
/// monitor call — while architecture code supplies the SMC instruction
/// primitive. CPU_ON carries no acknowledgment: whether the processor
/// arrived is separate online evidence, and a refusal return is terminal
/// evidence rather than a reason to ring again.
public enum AArch64PSCIStartTransaction {
  /// The SMC64 CPU_ON function identifier of the standardized PSCI 0.2+
  /// interface. The 1.1 version floor and the SMC conduit are admission
  /// evidence; the transaction itself encodes only the doorbell.
  public static let cpuOnSMC64FunctionID: UInt64 = 0xC400_0003

  /// The canonical MPIDR validity rule, identical to the one the §6.6
  /// aarch64 handoff invariant applies: affinity levels zero through two
  /// in the low 24 bits, affinity level three in bits 32 through 39 and
  /// nothing else.
  static func encodableMPIDR(_ hardwareID: UInt64) -> Bool {
    hardwareID & ~UInt64(0xff00_ffffff) == 0
  }

  /// Construct the exact monitor-call arguments for one start without
  /// issuing them. Validation is total: a failure here has changed no
  /// machine state, so a corrected request may be constructed again.
  @_semantics("tarwin.context.any")
  public static func arguments(
    for request: CPUStartupRequest, entryPoint: UInt64, contextID: UInt64
  ) -> Result<AArch64PSCIStartArguments, AArch64PSCIStartFailure> {
    guard encodableMPIDR(request.hardwareID) else {
      return .failure(.targetHardwareIDNotMPIDR(hardwareID: request.hardwareID))
    }
    guard entryPoint != 0, entryPoint & 3 == 0 else {
      return .failure(.malformedEntryPoint(address: entryPoint))
    }
    return .success(AArch64PSCIStartArguments(
      functionID: cpuOnSMC64FunctionID, targetMPIDR: request.hardwareID,
      entryPoint: entryPoint, contextID: contextID))
  }

  /// Issue one complete CPU_ON doorbell. `invoke` is the architecture's
  /// secure monitor call primitive taking x0 through x3 and returning the
  /// x0 result word; it must perform exactly one SMC per invocation. The
  /// release fence publishes the already written transition fields before
  /// the doorbell, and exactly one monitor call is issued per call of this
  /// function: whether the processor arrived is the online evidence the
  /// startup drive waits for, never a guess made by calling again.
  @_semantics("tarwin.context.any")
  public static func start(
    request: CPUStartupRequest,
    entryPoint: UInt64,
    contextID: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<AArch64PSCIStartArguments, AArch64PSCIStartFailure> {
    switch arguments(for: request, entryPoint: entryPoint, contextID: contextID) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let arguments):
      kernelMemoryFenceRelease()
      let result = invoke(
        arguments.functionID, arguments.targetMPIDR, arguments.entryPoint,
        arguments.contextID)
      switch AArch64PSCIReturn(returnWord: result) {
      case .success:
        return .success(arguments)
      case let refusal:
        return .failure(.firmwareRefusal(refusal))
      }
    }
  }
}
