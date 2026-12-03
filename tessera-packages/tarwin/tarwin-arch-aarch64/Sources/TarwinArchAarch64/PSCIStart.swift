/// PSCI CPU_ON/CPU_OFF use the MPIDR affinity fields, not the raw register.
/// AArch64 MPIDR_EL1 also carries control bits (notably bit 31), so accepting
/// a raw value here would reject every CPU read directly from hardware.
@_semantics("tarwin.context.any")
public func armPSCIAffinityID(rawMPIDR: UInt64) -> UInt64 {
  rawMPIDR & 0x0000_00ff_00ff_ffff
}

/// True when a value contains only the four PSCI affinity fields.
@_semantics("tarwin.context.any")
public func armPSCIAffinityIDIsValid(_ affinity: UInt64) -> Bool {
  affinity & ~UInt64(0x0000_00ff_00ff_ffff) == 0
}

/// PSCI function identifiers used by Tarwin's CPU-power and reset control.
/// The values are architectural wire constants; `is64Bit` describes the
/// SMC/HVC calling-convention bit, not the width of every argument.
public enum ArmPSCIFunctionID: UInt32, Sendable {
  /// SMCCC calling-convention bit 30: zero is SMC32 and one is SMC64.
  @_semantics("tarwin.context.any")
  public var is64Bit: Bool { rawValue & 0x4000_0000 != 0 }

  case version = 0x8400_0000
  case cpuSuspend32 = 0x8400_0001
  case cpuSuspend64 = 0xc400_0001
  case cpuOff = 0x8400_0002
  case cpuOn32 = 0x8400_0003
  case cpuOn64 = 0xc400_0003
  case affinityInfo32 = 0x8400_0004
  case affinityInfo64 = 0xc400_0004
  case migrate32 = 0x8400_0005
  case migrate64 = 0xc400_0005
  case migrateInfoType = 0x8400_0006
  case migrateInfoUpCPU32 = 0x8400_0007
  case migrateInfoUpCPU64 = 0xc400_0007
  case systemOff = 0x8400_0008
  case systemReset = 0x8400_0009
  case features = 0x8400_000a
  case systemSuspend32 = 0x8400_000e
  case systemSuspend64 = 0xc400_000e
  case setSuspendMode = 0x8400_000f
  case systemReset2_32 = 0x8400_0012
  case systemReset2_64 = 0xc400_0012
}

/// Version value returned by PSCI_VERSION. Bits [31:16] are the major version
/// and [15:0] the minor version. On AArch64 the architectural return is in w0,
/// so nonzero upper x0 bits are firmware corruption rather than version data.
public struct ArmPSCIVersion: Equatable, Sendable {
  public let rawValue: UInt32

  @_semantics("tarwin.context.any")
  public init?(returnWord: UInt64) {
    guard returnWord <= UInt64(UInt32.max) else { return nil }
    let raw = UInt32(returnWord)
    // Negative PSCI error returns have bit 31 set and cannot be versions.
    guard raw & 0x8000_0000 == 0 else { return nil }
    rawValue = raw
  }

  @_semantics("tarwin.context.any")
  public init?(major: UInt16, minor: UInt16) {
    // Version major 0x8000 or above would alias a negative error in the w0
    // encoding and is therefore not a valid architectural version value.
    guard major & 0x8000 == 0 else { return nil }
    rawValue = UInt32(major) << 16 | UInt32(minor)
  }

  @_semantics("tarwin.context.any")
  public var major: UInt16 { UInt16(rawValue >> 16) }
  @_semantics("tarwin.context.any")
  public var minor: UInt16 { UInt16(rawValue & 0xffff) }

  /// Tarwin §5.1 makes PSCI 1.1 mandatory. Later major versions are accepted
  /// only because the PSCI contract is backward compatible; a pre-1.1
  /// interface is unsupported hardware evidence.
  @_semantics("tarwin.context.any")
  public var supportsTarwin: Bool {
    major > 1 || (major == 1 && minor >= 1)
  }
}

/// Negative PSCI completion values. Unknown negative values are retained
/// exactly for diagnosis but remain failures; positive values are not valid
/// completions for the status-returning operations decoded by
/// `armPSCIDecodeStatusReturn`. Errors are signed 32-bit values for SMC32
/// functions and signed 64-bit values for SMC64 functions (PSCI §5.2.2), so
/// the preserved unknown payload is 64-bit even when an SMC32 caller only
/// exercises its low range.
public enum ArmPSCIError: Equatable, Sendable {
  case notSupported
  case invalidParameters
  case denied
  case alreadyOn
  case onPending
  case internalFailure
  case notPresent
  case disabled
  case invalidAddress
  case unknown(Int64)

  @_semantics("tarwin.context.any")
  public init(rawValue: Int64) {
    switch rawValue {
    case -1: self = .notSupported
    case -2: self = .invalidParameters
    case -3: self = .denied
    case -4: self = .alreadyOn
    case -5: self = .onPending
    case -6: self = .internalFailure
    case -7: self = .notPresent
    case -8: self = .disabled
    case -9: self = .invalidAddress
    default: self = .unknown(rawValue)
    }
  }
}

public enum ArmPSCIStatus: Equatable, Sendable {
  case success
  case failure(ArmPSCIError)
}

@_semantics("tarwin.context.any")
private func armPSCISignedReturn(_ word: UInt64, is64Bit: Bool) -> Int64? {
  if is64Bit { return Int64(bitPattern: word) }
  // A 32-bit architectural result is returned in W0. Nonzero upper X0 bits
  // are not sign extension and cannot be part of that result.
  guard word <= UInt64(UInt32.max) else { return nil }
  return Int64(Int32(bitPattern: UInt32(word)))
}

/// Decode an operation whose architectural result is zero on success or a
/// negative PSCI error. `is64Bit` is the called function's SMCCC convention,
/// not a caller preference: negative errors are 64-bit signed for SMC64 and
/// 32-bit signed in W0 for SMC32. Positive values are invalid for these
/// operations and fail closed as malformed firmware responses.
@_semantics("tarwin.context.any")
public func armPSCIDecodeStatusReturn(_ word: UInt64, is64Bit: Bool) -> ArmPSCIStatus? {
  guard let signed = armPSCISignedReturn(word, is64Bit: is64Bit) else { return nil }
  if signed == 0 { return .success }
  guard signed < 0 else { return nil }
  return .failure(ArmPSCIError(rawValue: signed))
}

public enum ArmPSCIAffinityState: UInt8, Equatable, Sendable {
  case on = 0
  case off = 1
  case onPending = 2
}

public enum ArmPSCIAffinityInfoResult: Equatable, Sendable {
  case state(ArmPSCIAffinityState)
  case failure(ArmPSCIError)
}

/// Decode AFFINITY_INFO exactly. Values above ON_PENDING are reserved, not a
/// fourth state, and must not be interpreted by power or hotplug composition.
@_semantics("tarwin.context.any")
public func armPSCIDecodeAffinityInfoReturn(_ word: UInt64, is64Bit: Bool) -> ArmPSCIAffinityInfoResult? {
  guard let signed = armPSCISignedReturn(word, is64Bit: is64Bit) else { return nil }
  if signed < 0 { return .failure(ArmPSCIError(rawValue: signed)) }
  guard let raw = UInt8(exactly: signed), let state = ArmPSCIAffinityState(rawValue: raw)
  else { return nil }
  return .state(state)
}

public enum ArmPSCIFeatureAvailability: Equatable, Sendable {
  /// Zero means supported with no additional feature bits. Nonzero positive
  /// words are implementation/architecture feature bits preserved exactly.
  case available(bits: UInt32)
  case notSupported
  case failure(ArmPSCIError)
}

/// Decode PSCI_FEATURES. NOT_SUPPORTED is a defined negative answer rather
/// than a transport failure; every other negative value is an error and every
/// nonnegative word is supported-function evidence with its exact bits.
@_semantics("tarwin.context.any")
public func armPSCIDecodeFeaturesReturn(_ word: UInt64) -> ArmPSCIFeatureAvailability? {
  guard let signed = armPSCISignedReturn(word, is64Bit: false) else { return nil }
  if signed == -1 { return .notSupported }
  if signed < 0 { return .failure(ArmPSCIError(rawValue: signed)) }
  return .available(bits: UInt32(signed))
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_psci_smc")
  @_semantics("tarwin.context.any")
  private func smc(_ fid: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64

  @_extern(c, "tarwin_aarch64_wfi")
  @_semantics("tarwin.context.any")
  private func psciWaitForInterrupt()

  /// Versioned PSCI 1.1-or-later client for Tarwin's EL2 host. Tarwin runs
  /// on the hypervisor side of the architectural HVC boundary, so its firmware
  /// power interface is the secure-monitor SMC conduit; the device-tree HVC
  /// conduit names a guest/EL1 interface and is not valid evidence for this
  /// host. Composition supplies firmware/device-tree proof before constructing
  /// the client and owns serialization policy for concurrent power operations.
  public struct ArmPSCIClient: Sendable {
    public let version: ArmPSCIVersion

    /// Read and admit the firmware version. Construction performs no probing
    /// beyond PSCI_VERSION and does not mutate firmware or CPU power state.
    @_semantics("tarwin.context.any")
    public init?() {
      guard let version = ArmPSCIVersion(
        returnWord: smc(UInt64(ArmPSCIFunctionID.version.rawValue), 0, 0, 0)),
        version.supportsTarwin
      else { return nil }
      self.version = version
    }

    /// Query exact support for one standard function. The result is only
    /// firmware evidence; power policy still decides whether an optional
    /// operation is appropriate for this machine.
    @_semantics("tarwin.context.any")
    public func featureAvailability(
      _ function: ArmPSCIFunctionID
    ) -> ArmPSCIFeatureAvailability? {
      armPSCIDecodeFeaturesReturn(
        smc(UInt64(ArmPSCIFunctionID.features.rawValue), UInt64(function.rawValue), 0, 0))
    }

    /// Query an individual CPU at lowest affinity level zero. The affinity
    /// operand contains Aff0...Aff3 only; raw MPIDR control bits are rejected
    /// before the firmware call rather than interpreted as a different CPU.
    @_semantics("tarwin.context.any")
    public func affinityState(affinity: UInt64) -> ArmPSCIAffinityInfoResult? {
      guard armPSCIAffinityIDIsValid(affinity) else { return nil }
      return armPSCIDecodeAffinityInfoReturn(
        smc(UInt64(ArmPSCIFunctionID.affinityInfo64.rawValue), affinity, 0, 0),
        is64Bit: ArmPSCIFunctionID.affinityInfo64.is64Bit)
    }

    /// Start one CPU that firmware currently proves OFF. The caller reserves
    /// the entry point, stack and boot data until the enumerated secondary has
    /// reported its state. Accepted is not online: CPU_ON success means only
    /// that firmware accepted the transition.
    @_semantics("tarwin.context.any")
    public func startCPU(
      affinity: UInt64, bootAffinity: UInt64, physicalEntry: UInt64, context: UInt64
    ) -> Bool {
      guard armPSCIAffinityIDIsValid(bootAffinity), affinity != bootAffinity,
        physicalEntry != 0, physicalEntry & 3 == 0,
        affinityState(affinity: affinity) == .state(.off)
      else { return false }
      return armPSCIDecodeStatusReturn(
        smc(UInt64(ArmPSCIFunctionID.cpuOn64.rawValue), affinity, physicalEntry, context),
        is64Bit: ArmPSCIFunctionID.cpuOn64.is64Bit
      ) == .success
    }

    /// Turn the current CPU off. CPU_OFF does not return when it succeeds;
    /// this function returns only the exact rejection error. If broken
    /// firmware returns success or a malformed positive response, the CPU
    /// parks in WFI rather than resuming through a missing power transition.
    @_semantics("tarwin.context.any")
    @unsafe public func stopCurrentCPU() -> ArmPSCIError {
      let result = smc(UInt64(ArmPSCIFunctionID.cpuOff.rawValue), 0, 0, 0)
      if case .failure(let error) = armPSCIDecodeStatusReturn(
        result, is64Bit: ArmPSCIFunctionID.cpuOff.is64Bit
      ) {
        return error
      }
      while true { psciWaitForInterrupt() }
    }
  }

  /// For the platform's firmware-verified SMC conduit only, with exclusive
  /// control of online/offline transitions. `affinity` is the value returned
  /// by `armPSCIAffinityID(rawMPIDR:)`. An OFF result is local to this query;
  /// CPU_ON also checks PSCI's return code.
  @_semantics("tarwin.context.any")
  public func armSMCCPUIsOff(affinity: UInt64) -> Bool {
    guard armPSCIAffinityIDIsValid(affinity), let client = ArmPSCIClient()
    else { return false }
    return client.affinityState(affinity: affinity) == .state(.off)
  }

  /// The boot owner reserves the entry point, stack and boot data until
  /// the enumerated secondary has reported its state. Both CPU arguments are
  /// PSCI affinity IDs, not raw MPIDR values. Accepted != online.
  @_semantics("tarwin.context.any")
  public func startOffArmSMCCPU(
    affinity: UInt64, bootAffinity: UInt64, physicalEntry: UInt64, context: UInt64
  ) -> Bool {
    guard let client = ArmPSCIClient() else { return false }
    return client.startCPU(
      affinity: affinity, bootAffinity: bootAffinity,
      physicalEntry: physicalEntry, context: context)
  }
#endif
