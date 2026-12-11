import TarwinHVNested

// §23. Policy inputs come from kernel-owned objects and the intersection of host CPU capabilities.
public enum HvError: Error {
  case ok, accessDenied, featureUnavailable, invalid, limit, busy, wrongThread, outOfMemory
}

public enum GuestArchitecture {
  case aarch64, x64, rv64
}

public enum GuestInterruptControllerKind {
  case vGicv3Its, localApic, aiaImsic
}

/// The public shape of §23.3's create configuration. CPU-feature bits remain
/// an architecture-specific host intersection; this type validates only facts
/// that are independent of one CPU model. Admission compares the result with
/// kernel-discovered capabilities, never with a VMM's claim.
/// Whether `bits` is a guest physical address width the hypervisor can
/// implement in every architecture's stage-two format. The lower bound is
/// the smallest architectural input-address regime the run paths and context
/// layouts admit; the upper bound is Tarwin's 52-bit machine-physical and
/// stage-two ceiling. Widths outside this interval are malformed creation
/// input even when a particular host could numerically represent them,
/// because translation-table roots, context migration and confidential
/// geometry all share one width contract.
public func validGuestAddressBits(_ bits: UInt64) -> Bool {
  bits >= 32 && bits <= 52
}

public struct VirtualMachineConfiguration {
  public let architecture: GuestArchitecture
  public let interruptController: GuestInterruptControllerKind
  public let addressBits: UInt64
  public let cpuFeatures: UInt64
  public let nested: Bool
  public let confidential: Bool

  public init?(
    architecture: GuestArchitecture,
    interruptController: GuestInterruptControllerKind,
    addressBits: UInt64,
    cpuFeatures: UInt64,
    nested: Bool,
    confidential: Bool
  ) {
    guard validGuestAddressBits(addressBits) else { return nil }
    switch (architecture, interruptController) {
    case (.aarch64, .vGicv3Its), (.x64, .localApic), (.rv64, .aiaImsic):
      break
    default:
      return nil
    }
    self.architecture = architecture
    self.interruptController = interruptController
    self.addressBits = addressBits
    self.cpuFeatures = cpuFeatures
    self.nested = nested
    self.confidential = confidential
  }
}

public struct GuestCapabilities {
  public let stageTwo: Bool
  public let interruptController: Bool
  public let architecturalTimer: Bool
  public let nested: Bool
  public let confidential: Bool
  public let attestation: Bool
  public let nestedConfidential: Bool
  public let addressBits: UInt64
  public let cpuFeatures: UInt64
  /// rv64 vector-unit machine evidence uniform across every processor, or
  /// nil on other architectures and on absent or heterogeneous evidence. A
  /// machine composition uses this exact value when constructing rv64 vCPUs;
  /// migration may not invent one because register set seven's size and its
  /// validation both depend on it.
  public let rv64VectorUnit: RVVectorUnitConfiguration?
  /// Machine-wide implemented low bits of rv64's architectural ASID field.
  /// Zero means no field. Composition takes the narrowest uniform contract:
  /// unlike vector width, ASID width does not change the meaning of the low
  /// tag bits, so a narrower width is exact on processors implementing more.
  public let rv64ASIDBits: UInt8
  /// Machine-wide exact readback evidence for rv64's optional PMLEN=16
  /// pointer-mask mode. False means the mode is unavailable or unproven on at
  /// least one processor; the mandatory disabled and PMLEN=7 modes remain
  /// part of the admitted rv64 baseline either way.
  public let rv64PointerMask16: Bool
  /// Maximum machine-wide implemented non-streaming aarch64 SVE vector
  /// length in bits, or zero without coherent evidence. SVE2 admission uses
  /// this maximum as the bound of the guest's architectural ZCR length.
  public let arm64SVEVectorLengthBits: UInt16
  /// Maximum machine-wide implemented aarch64 SME streaming vector length in
  /// bits, or zero without coherent evidence. SME2 admission uses it as the
  /// bound of the SMCR length governing streaming z/p, ZA and ZT0 state.
  public let arm64SMEStreamingVectorLengthBits: UInt16
  /// The one nested-virtualization control architecture every processor
  /// implements. It is nil when nesting is absent, unclassified, or not
  /// uniform machine-wide; a machine admitted as nested through the composed
  /// capability set always has one.
  public let nestedArchitecture: NestedArchitecture?

  public init(
    stageTwo: Bool, interruptController: Bool, architecturalTimer: Bool, nested: Bool,
    confidential: Bool, attestation: Bool, nestedConfidential: Bool, addressBits: UInt64,
    cpuFeatures: UInt64, nestedArchitecture: NestedArchitecture? = nil,
    rv64VectorUnit: RVVectorUnitConfiguration? = nil, rv64ASIDBits: UInt8 = 0,
    rv64PointerMask16: Bool = false,
    arm64SVEVectorLengthBits: UInt16 = 0, arm64SMEStreamingVectorLengthBits: UInt16 = 0
  ) {
    self.stageTwo = stageTwo
    self.interruptController = interruptController
    self.architecturalTimer = architecturalTimer
    self.nested = nested
    self.confidential = confidential
    self.attestation = attestation
    self.nestedConfidential = nestedConfidential
    self.addressBits = addressBits
    self.cpuFeatures = cpuFeatures
    self.rv64VectorUnit = rv64VectorUnit
    self.rv64ASIDBits = rv64ASIDBits
    self.rv64PointerMask16 = rv64PointerMask16
    self.arm64SVEVectorLengthBits = arm64SVEVectorLengthBits
    self.arm64SMEStreamingVectorLengthBits = arm64SMEStreamingVectorLengthBits
    self.nestedArchitecture = nestedArchitecture
  }
}

public func admitGuest(
  _ host: GuestCapabilities, _ bits: UInt64, _ features: UInt64, _ nested: Bool,
  _ confidential: Bool, _ hasEntitlement: Bool, _ hasResource: Bool,
  _ liveMachines: UInt64
) -> HvError {
  if !hasEntitlement && !hasResource { return .accessDenied }
  if liveMachines >= 64 { return .limit }
  if !validGuestAddressBits(bits) { return .invalid }
  if !host.stageTwo || !host.interruptController || !host.architecturalTimer
    || bits > host.addressBits || (features & host.cpuFeatures) != features
    || (nested && !host.nested) || (confidential && (!host.confidential || !host.attestation))
    || (nested && confidential && !host.nestedConfidential)
  {
    return .featureUnavailable
  }
  return .ok
}

public func admitGuest(
  _ host: GuestCapabilities, _ configuration: VirtualMachineConfiguration,
  _ hasEntitlement: Bool, _ hasResource: Bool, _ liveMachines: UInt64
) -> HvError {
  // Validate the architecture's feature-group closure before asking whether
  // the host intersection contains it. Unknown or half-formed groups are
  // invalid input; well-formed but unavailable groups are feature evidence.
  guard validGuestCPUFeatureWord(configuration.architecture, word: configuration.cpuFeatures)
  else { return .invalid }
  let admission = admitGuest(
    host, configuration.addressBits, configuration.cpuFeatures, configuration.nested,
    configuration.confidential, hasEntitlement, hasResource, liveMachines)
  guard admission == .ok else { return admission }
  // rv64.base includes RVV and register set seven is sized by machine-fixed
  // vector evidence. Without one uniform decoded configuration no rv64 vCPU
  // can even have a well-defined stopped-state layout.
  if configuration.architecture == .rv64, host.rv64VectorUnit == nil {
    return .featureUnavailable
  }
  // On aarch64 the feature bits are never partial instruction evidence:
  // SVE2 and SME2 include their lazy register state, whose maximum surface
  // size and control bounds are machine vector-length evidence. A surviving
  // feature bit without coherent machine-wide length evidence therefore
  // cannot be admitted.
  if configuration.architecture == .aarch64 {
    let features = ArmGuestFeatures(rawValue: configuration.cpuFeatures)
    if features.contains(.sve2),
      !ArmScalableVectorConfiguration.validVectorLengthBits(host.arm64SVEVectorLengthBits)
    {
      return .featureUnavailable
    }
    if features.contains(.sme2),
      !ArmScalableVectorConfiguration.validVectorLengthBits(
        host.arm64SMEStreamingVectorLengthBits)
    {
      return .featureUnavailable
    }
  }
  guard configuration.nested else { return .ok }
  guard let nestedArchitecture = host.nestedArchitecture else { return .featureUnavailable }
  switch (configuration.architecture, nestedArchitecture) {
  case (.aarch64, .aarch64), (.x64, .x64VMX), (.x64, .x64SVM), (.rv64, .rv64):
    return .ok
  default:
    return .featureUnavailable
  }
}

public func admitAssignment(
  _ hasResource: Bool, _ hasSlotGrant: Bool, _ nestedDma: Bool,
  _ postedInterrupts: Bool, _ isolatedMmio: Bool
) -> HvError {
  if !hasResource && !hasSlotGrant { return .accessDenied }
  if !nestedDma || !postedInterrupts || !isolatedMmio { return .featureUnavailable }
  return .ok
}

// Subtraction-based half-open range checks; no wrapped end address or rounded partial page.
public func validGuestRange(_ base: UInt64, _ length: UInt64, _ limit: UInt64, _ page: UInt64)
  -> Bool
{
  if (page != 4096 && page != 16384) || length == 0 || base > limit { return false }
  return base % page == 0 && length % page == 0 && length <= limit - base
}

public func validMapping(
  _ guest: UInt64, _ offset: UInt64, _ length: UInt64, _ guestLimit: UInt64,
  _ memorySize: UInt64, _ page: UInt64, _ requested: UInt64, _ allowed: UInt64
) -> Bool {
  return requested != 0 && requested <= 7 && (requested & allowed) == requested
    && validGuestRange(guest, length, guestLimit, page)
    && validGuestRange(offset, length, memorySize, page)
}

public func overlapsGuest(_ a: UInt64, _ sizeA: UInt64, _ b: UInt64, _ sizeB: UInt64) -> Bool {
  if sizeA == 0 || sizeB == 0 { return false }
  if a <= b { return b - a < sizeA }
  return a - b < sizeB
}

// Fold a write-trap or hardware dirty interval into one word of the GPA-indexed dirty bitmap.
public func dirtyWord(_ firstPage: UInt64, _ dirtyFirst: UInt64, _ dirtyCount: UInt64) -> UInt64 {
  var result: UInt64 = 0
  var bit: UInt64 = 0
  while bit < 64 && bit <= 0xffff_ffff_ffff_ffff - firstPage {
    let page = firstPage + bit
    if page >= dirtyFirst && page - dirtyFirst < dirtyCount { result = result | (UInt64(1) << bit) }
    bit += 1
  }
  return result
}

public enum GuestExit {
  case mmio, portIo, hypercall, systemRegister, wait, exception, debug, shutdown, reset, canceled
}
public enum RunAction { case enter, cancel, deny, busy }
/// `RunAction` for a vCPU whose in-kernel controller is consulted at entry.
/// `block`: the guest is waiting for an interrupt and none is deliverable;
/// the caller sleeps until `interruptArrived` or `requestExitEffect` says
/// to wake it, then asks again.
public enum IdleRunAction { case enter, cancel, deny, busy, block }
/// What a caller of `requestExit` owes the vCPU's thread.
public enum ExitRequestEffect { case latched, kick, wake }
public struct VirtualCpuState {
  public let creator: UInt64
  public internal(set) var running: Bool = false
  public internal(set) var exitRequested: Bool = false
  /// The last exit was wait-for-interrupt and the guest has not been
  /// entered since.
  public internal(set) var waiting: Bool = false
  /// The creator is asleep inside `run` on a waiting guest.
  public internal(set) var blocked: Bool = false

  public init(creator: UInt64) {
    self.creator = creator
  }

  // The vCPU lock serializes these transitions with kicking the CPU on which it was published.
  public mutating func begin(_ thread: UInt64) -> RunAction {
    if thread != creator { return .deny }
    if running { return .busy }
    if exitRequested {
      exitRequested = false
      return .cancel
    }
    running = true
    return .enter
  }
  public mutating func requestExit() -> Bool {
    exitRequested = true
    return running
  }
  public mutating func finish(_ reason: GuestExit) -> GuestExit {
    running = false
    waiting = reason == .wait
    if exitRequested {
      exitRequested = false
      return .canceled
    }
    return reason
  }

  /// `begin` for a vCPU with an in-kernel interrupt controller.
  /// `interruptPending` is the controller's answer, read under the same
  /// lock, to "is anything deliverable to this vCPU now". A guest that
  /// stopped at wait-for-interrupt is entered only when it is; otherwise
  /// the creator blocks, so a VMM that re-enters an idle guest does not
  /// spin. A cancellation leaves the guest waiting.
  public mutating func begin(_ thread: UInt64, interruptPending: Bool) -> IdleRunAction {
    if thread != creator { return .deny }
    if running { return .busy }
    blocked = false
    if exitRequested {
      exitRequested = false
      return .cancel
    }
    if waiting && !interruptPending {
      blocked = true
      return .block
    }
    waiting = false
    running = true
    return .enter
  }

  /// The controller made an interrupt deliverable to this vCPU. True when
  /// its creator is blocked and must be woken; the caller wakes it after
  /// dropping the lock.
  public mutating func interruptArrived() -> Bool {
    let wake = blocked
    blocked = false
    return wake
  }

  /// `requestExit` for a vCPU that may be blocked rather than in the guest.
  public mutating func requestExitEffect() -> ExitRequestEffect {
    exitRequested = true
    if running { return .kick }
    if blocked {
      blocked = false
      return .wake
    }
    return .latched
  }
}

/// Whether a machine holding `count` virtual CPUs may gain the one at
/// `index`. The bound is section 32's 512 for each machine; the host's
/// processor count is not one (HV-029): virtual CPUs are threads the
/// scheduler shares the processors among.
public func admitVcpu(_ index: UInt64, _ present: Bool, _ count: UInt64) -> HvError {
  if index >= 512 || count >= 512 { return .limit }
  if present { return .busy }
  return .ok
}
