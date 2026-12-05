import KCore

/// The exact SBI 2.0 error space the hart-start error word is interpreted
/// through, plus the unrecognized remainder. A recognized error is firmware
/// evidence by name; any other bit pattern carries its raw value because it
/// cannot prove the hart was not started. `alreadyAvailable` is the
/// hart-start interface's own evidence that the target is not stopped for
/// this start — the one-shot startup controller's failure, never a reason
/// to issue a second doorbell.
public enum RV64SBIReturn: Equatable, Sendable {
  case success
  case failed
  case notSupported
  case invalidParameters
  case denied
  case invalidAddress
  case alreadyAvailable
  case alreadyStarted
  case alreadyStopped
  case noSharedMemory
  case unrecognized(rawValue: UInt64)

  /// Interpret the SBI 2.0 error word as the interface's signed error
  /// space: zero is success, the small negative values are the named errors
  /// and every other bit pattern is unrecognized evidence.
  public init(errorWord: UInt64) {
    switch Int64(bitPattern: errorWord) {
    case 0: self = .success
    case -1: self = .failed
    case -2: self = .notSupported
    case -3: self = .invalidParameters
    case -4: self = .denied
    case -5: self = .invalidAddress
    case -6: self = .alreadyAvailable
    case -7: self = .alreadyStarted
    case -8: self = .alreadyStopped
    case -9: self = .noSharedMemory
    default: self = .unrecognized(rawValue: errorWord)
    }
  }
}

/// The exact reason one rv64 SBI HSM hart start cannot be issued or did
/// not start the hart. Validation is total before the one ECALL, and a
/// firmware refusal after the call is never retried: the refusal does not
/// prove the doorbell never reached firmware, and a second call could start
/// the same hart twice.
public enum RV64SBIHartStartFailure: Error, Equatable {
  /// The inventory hardware identity is not one encodable hart identifier.
  /// Tarwin's rv64 inventory uses all-ones as its invalid-identity sentinel,
  /// the same rule the startup controller's admission applies.
  case targetHardwareIDNotHartID(hardwareID: UInt64)
  /// The secondary kernel entry address is absent, not aligned to the
  /// architectural four-byte entry boundary, or outside the architectural
  /// 56-bit physical-address space.
  case malformedEntryPoint(address: UInt64)
  /// Firmware refused the issued hart start. The exact SBI error is the
  /// machine's evidence; the transition is terminal for this hart rather
  /// than a prompt for a speculative second doorbell.
  case firmwareRefusal(RV64SBIReturn)
}

/// The exact arguments of one validated SBI HSM `hart_start` ECALL. This
/// is evidence construction: boot diagnostics can name what the doorbell
/// carried without re-deriving it from mutable state.
public struct RV64SBIHartStartArguments: Equatable, Sendable {
  /// The HSM extension identifier, ASCII `HSM` (0x48534D), carried in a7.
  public let extensionID: UInt64
  /// The HSM `hart_start` function identifier, zero, carried in a6.
  public let functionID: UInt64
  /// The target hart identifier, carried in a0.
  public let targetHartID: UInt64
  /// The physical address the started hart enters at, carried in a1.
  public let entryPoint: UInt64
  /// The opaque context the started hart's entry reads in a1, carried in a2.
  public let contextID: UInt64

  fileprivate init(
    extensionID: UInt64, functionID: UInt64, targetHartID: UInt64,
    entryPoint: UInt64, contextID: UInt64
  ) {
    self.extensionID = extensionID
    self.functionID = functionID
    self.targetHartID = targetHartID
    self.entryPoint = entryPoint
    self.contextID = contextID
  }
}

/// The rv64 SBI HSM `hart_start` doorbell transaction. This type owns the
/// exact argument validation and issue shape — one release fence over the
/// already written startup transition fields, then exactly one ECALL —
/// while architecture code supplies the ECALL primitive. A successful start
/// carries no acknowledgment of kernel entry: whether the hart arrived is
/// separate online evidence, and a refusal return is terminal evidence
/// rather than a reason to ring again.
public enum RV64SBIHartStartTransaction {
  /// The SBI Hart State Management extension identifier carried in a7.
  public static let hsmExtensionID: UInt64 = 0x48_534d
  /// The HSM `hart_start` function identifier carried in a6.
  public static let hartStartFunctionID: UInt64 = 0

  /// The target validity rule, identical to the one rv64 startup inventory
  /// admission applies: every XLEN value except the all-ones sentinel can
  /// be one hart identifier.
  static func encodableHartID(_ hardwareID: UInt64) -> Bool {
    hardwareID != .max
  }

  /// The physical entry validity rule Tarwin's rv64 secondary startup
  /// applies: nonzero, four-byte aligned and inside the architectural
  /// 56-bit physical-address space.
  static func encodableEntryPoint(_ address: UInt64) -> Bool {
    address != 0 && address & 3 == 0 && address < UInt64(1) << 56
  }

  /// Construct the exact ECALL arguments for one start without issuing
  /// them. Validation is total: a failure here has changed no machine
  /// state, so a corrected request may be constructed again.
  @_semantics("tarwin.context.any")
  public static func arguments(
    for request: CPUStartupRequest, entryPoint: UInt64, contextID: UInt64
  ) -> Result<RV64SBIHartStartArguments, RV64SBIHartStartFailure> {
    guard encodableHartID(request.hardwareID) else {
      return .failure(.targetHardwareIDNotHartID(hardwareID: request.hardwareID))
    }
    guard encodableEntryPoint(entryPoint) else {
      return .failure(.malformedEntryPoint(address: entryPoint))
    }
    return .success(RV64SBIHartStartArguments(
      extensionID: hsmExtensionID, functionID: hartStartFunctionID,
      targetHartID: request.hardwareID, entryPoint: entryPoint,
      contextID: contextID))
  }

  /// Issue one complete HSM `hart_start` doorbell. `invoke` is the
  /// architecture's ECALL primitive taking a0, a1, a2, a6 and a7 in that
  /// order and returning the a0 error word; it must perform exactly one
  /// ECALL per invocation. The release fence publishes the already written
  /// transition fields before the doorbell, and exactly one ECALL is issued
  /// per call of this function: whether the hart arrived is the online
  /// evidence the startup drive waits for, never a guess made by calling
  /// again.
  @_semantics("tarwin.context.any")
  public static func start(
    request: CPUStartupRequest,
    entryPoint: UInt64,
    contextID: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64
  ) -> Result<RV64SBIHartStartArguments, RV64SBIHartStartFailure> {
    switch arguments(for: request, entryPoint: entryPoint, contextID: contextID) {
    case .failure(let failure):
      return .failure(failure)
    case .success(let arguments):
      kernelMemoryFenceRelease()
      let result = invoke(
        arguments.targetHartID, arguments.entryPoint, arguments.contextID,
        arguments.functionID, arguments.extensionID)
      switch RV64SBIReturn(errorWord: result) {
      case .success:
        return .success(arguments)
      case let refusal:
        return .failure(.firmwareRefusal(refusal))
      }
    }
  }
}
