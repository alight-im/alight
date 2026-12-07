import TarwinArchHostedMachine
import TarwinSecurity

// Tarwin.md sections 25.1, 25.2 and 25.8 at the hosted machine boundary.
// The machine is deliberately architecture-neutral: a test or hosted kernel
// supplies the architecture feature and CPU-model inventory it is standing
// for, while this port derives the active hardening and speculation
// mitigation evidence from the hosted CPU's observable controls. Evidence
// the machine cannot observe is explicit composition evidence in the CPU
// profile; bits the machine does observe cannot be asserted through that
// profile.

/// The architecture inventory and out-of-model enforcement evidence of one
/// hosted virtual CPU.
///
/// `features` and `speculationIdentifier` state which architecture CPU the
/// hosted CPU represents. `platformHardening` and `platformMitigations` are
/// evidence produced by the kernel composition outside the hosted machine's
/// hardware model — for example heap type isolation, stack protectors,
/// user-index masking, return-stack filling and the scheduler's core-
/// placement discipline. They are not a shortcut around machine evidence:
/// `securityEvidence` removes every machine-proven bit from them before
/// adding what the CPU itself proves. Composition outcomes the machine cannot
/// prove, such as heap tagging or permission-overlay use, still lose their
/// evidence when the CPU or machine lacks the hardware prerequisite.
public struct HostedSecurityCPUProfile: Equatable, Sendable {
  public let features: CpuFeatures
  public let speculationIdentifier: CpuModelIdentifier
  public let platformHardening: KernelHardening
  public let platformMitigations: SpeculativeMitigations

  public init(
    features: CpuFeatures,
    speculationIdentifier: CpuModelIdentifier,
    platformHardening: KernelHardening,
    platformMitigations: SpeculativeMitigations
  ) {
    self.features = features
    self.speculationIdentifier = speculationIdentifier
    self.platformHardening = platformHardening
    self.platformMitigations = platformMitigations
  }
}

/// The two per-CPU evidence records tarwin-security's boot admission
/// consumes, derived together from one hosted CPU. Keeping them as one value
/// prevents a composition from pairing hardening evidence gathered on one
/// CPU with speculation evidence gathered on another.
public struct HostedSecurityCPUEvidence: Equatable {
  public let hardening: CpuHardeningState
  public let speculation: CpuSpeculationState

  public init(hardening: CpuHardeningState, speculation: CpuSpeculationState) {
    self.hardening = hardening
    self.speculation = speculation
  }
}

private let hostedMachineObservedHardening: KernelHardening = [
  .userExecutionPrevention,
  .userAccessPrevention,
  .forwardEdgeIntegrity,
  .backwardEdgeIntegrity,
  .codePointerAuthentication,
  .faultingPointerAuthentication,
  .hardwareShadowStack,
]

private let hostedMachineObservedMitigations: SpeculativeMitigations = [
  .branchHistoryClearOnEntry,
  .enhancedBranchIsolation,
  .processPredictorBarrier,
  .guestEntryFlush,
  .guestExitFlush,
]

private func hostedIdentityMatches(
  _ architecture: CpuArchitecture, _ identifier: CpuModelIdentifier
) -> Bool {
  switch (architecture, identifier) {
  case (.aarch64, .aarch64), (.x64, .x64), (.rv64, .rv64): return true
  default: return false
  }
}

extension HostedMachine {
  /// Derives tarwin-security's per-CPU admission evidence on the calling
  /// hosted CPU.
  ///
  /// Nil means the caller executes for no CPU, the architecture identity in
  /// `profile` belongs to another architecture, or speculation admission has
  /// not installed this CPU's entry and guest boundary controls. A CPU whose
  /// model `admitSpeculation` rejected therefore has no evidence rather than
  /// weaker evidence.
  ///
  /// The machine-backed mapping is exact:
  ///
  /// - `.neverExecuteUser` and `.neverAccessUser` are the baseline user
  ///   execution and access prevention outcomes.
  /// - `.branchTargets` is forward-edge integrity.
  /// - a selected kernel shadow stack is backward-edge integrity; on aarch64
  ///   `.pointerSigning` is return-pointer authentication and therefore also
  ///   backward-edge integrity, while a selected shadow stack is the optional
  ///   hardware-shadow-stack outcome.
  /// - aarch64 `.pointerSigning` is address-diverse kernel-code pointer
  ///   authentication only after the CPU's keys were installed; its
  ///   substitution fault is the faulting form when the represented CPU
  ///   offers FPAC.
  ///
  /// Heap tagging and permission-overlay use are composition outcomes rather
  /// than CPU state alone: enabling tag checking does not prove the heap
  /// tags its allocations, and installing protection keys does not prove the
  /// gated writer uses them. The profile must supply those outcomes, but the
  /// machine audits their hardware prerequisites. Tag evidence is removed
  /// when the represented CPU lacks MTE or kernel checking is off; overlay
  /// evidence is removed when the represented CPU lacks the overlay feature
  /// or the machine has no protection keys; enhanced access separation is
  /// removed when the represented CPU lacks the enhanced feature or the
  /// baseline access-prevention control itself is off.
  ///
  /// Every admitted hosted speculation control is evidence for its boundary
  /// either because the CPU performs a dynamic operation or because the
  /// model makes that operation unnecessary. For example privilege-isolated
  /// branch history is the exact equivalent of clearing user history at
  /// kernel entry, and guest/host predictor isolation is the exact
  /// equivalent of a flush at a guest edge. Return-stack filling,
  /// user-index masking and core scheduling are not represented by the
  /// hosted speculation model and remain explicit platform evidence.
  public func securityEvidence(
    architecture: CpuArchitecture,
    profile: HostedSecurityCPUProfile
  ) -> HostedSecurityCPUEvidence? {
    guard hostedIdentityMatches(architecture, profile.speculationIdentifier),
      let model = processorModel,
      entrySpeculationControl != nil,
      guestSpeculationControl != nil
    else { return nil }

    var hardening = profile.platformHardening
    hardening.subtract(hostedMachineObservedHardening)
    let controls = executionControls
    if controls.contains(.neverExecuteUser) { hardening.insert(.userExecutionPrevention) }
    if controls.contains(.neverAccessUser) { hardening.insert(.userAccessPrevention) }
    if controls.contains(.branchTargets) { hardening.insert(.forwardEdgeIntegrity) }

    switch architecture {
    case .aarch64:
      if controls.contains(.pointerSigning), pointerKeysInstalled {
        hardening.insert(.backwardEdgeIntegrity)
        hardening.insert(.codePointerAuthentication)
        if profile.features.contains(.fpac) {
          hardening.insert(.faultingPointerAuthentication)
        }
      }
      if profile.features.contains(.gcs), activeShadowStack != nil {
        // A guarded-control-stack kernel needs no return-pointer signing for
        // the backward-edge outcome; on hardware with both, signing remains
        // the code-pointer and faulting-pointer evidence above.
        hardening.insert(.backwardEdgeIntegrity)
        hardening.insert(.hardwareShadowStack)
      }
    case .x64, .rv64:
      if activeShadowStack != nil { hardening.insert(.backwardEdgeIntegrity) }
    }
    // Heap tagging and permission-overlay use are composition outcomes, so
    // the profile must supply them. The machine still audits their hardware
    // prerequisites: tag evidence cannot survive on a CPU whose kernel tag
    // checking is off, and overlay evidence cannot survive on a machine with
    // no protection keys through which the hosted gated writer could execute.
    if !profile.features.contains(.mte) || !kernelTagChecking {
      hardening.remove(.memoryTagging)
    }
    let overlayFeature: Bool
    switch architecture {
    case .aarch64:
      overlayFeature = profile.features.contains(.s1poe)
    case .x64:
      overlayFeature = profile.features.contains(.pks)
    case .rv64:
      overlayFeature = false
    }
    if !overlayFeature || protectionKeyCount < 2 {
      hardening.remove(.protectedDataPermissionOverlay)
    }
    let enhancedAccessFeature: Bool
    switch architecture {
    case .aarch64:
      enhancedAccessFeature = profile.features.contains(.aarch64EPAN)
    case .x64:
      enhancedAccessFeature = profile.features.contains(.lass)
    case .rv64:
      enhancedAccessFeature = false
    }
    if !enhancedAccessFeature || !controls.contains(.neverAccessUser) {
      hardening.remove(.enhancedUserAccessSeparation)
    }

    var mitigations = profile.platformMitigations
    mitigations.subtract(hostedMachineObservedMitigations)
    // Admission itself proves the user-entry branch-history boundary: either
    // the installed control clears or overwrites the history, or the model
    // is known not to expose user training to the kernel.
    mitigations.insert(.branchHistoryClearOnEntry)
    if model.isolatesPrivilege { mitigations.insert(.enhancedBranchIsolation) }
    if model.hasPredictionBarrier { mitigations.insert(.processPredictorBarrier) }
    // An admitted guest control means each edge either performs the required
    // flush or needs none because the model isolates the two sides and its
    // buffers keep no stale data.
    mitigations.insert(.guestEntryFlush)
    mitigations.insert(.guestExitFlush)

    return HostedSecurityCPUEvidence(
      hardening: CpuHardeningState(features: profile.features, active: hardening),
      speculation: CpuSpeculationState(
        identifier: profile.speculationIdentifier, active: mitigations))
  }
}

/// Runs tarwin-security's production all-or-nothing boot admission over
/// hosted per-CPU evidence.
///
/// This helper deliberately does not gather evidence itself. A real boot
/// produces each CPU's evidence while executing on that CPU; gathering it
/// from one thread would either race owner-only CPU state or hide the CPU
/// identity the evidence is supposed to carry. The caller passes the fixed
/// population it gathered, and this function only splits the paired records
/// and invokes `KernelSecurityBoot` once. The split is one pass over the
/// population; boot admission itself must inspect every CPU once. On refusal
/// the production composition's write-nothing keyring behavior is unchanged.
public func hostedKernelSecurityBoot(
  securityByte: UInt8,
  architecture: CpuArchitecture,
  randomization: KernelRandomizationSurfaces,
  evidence: UnsafeBufferPointer<HostedSecurityCPUEvidence>,
  table: borrowing CpuMitigationTable,
  runningTrain: UInt32,
  keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>
) -> KernelSecurityBoot? {
  // `KernelSecurityBoot` predates noncopyable buffer results. Allocate the
  // two split arrays directly rather than copying `table` into nested
  // array-buffer closures only to satisfy their capture rules; the production
  // constructor reads both buffers synchronously and does not retain them.
  let count = evidence.count
  let hardeningStorage = UnsafeMutableBufferPointer<CpuHardeningState>.allocate(
    capacity: count)
  let speculationStorage = UnsafeMutableBufferPointer<CpuSpeculationState>.allocate(
    capacity: count)
  for index in 0..<count {
    hardeningStorage.baseAddress!.advanced(by: index).initialize(to: evidence[index].hardening)
    speculationStorage.baseAddress!.advanced(by: index).initialize(to: evidence[index].speculation)
  }
  defer {
    hardeningStorage.baseAddress?.deinitialize(count: count)
    speculationStorage.baseAddress?.deinitialize(count: count)
    hardeningStorage.deallocate()
    speculationStorage.deallocate()
  }
  return KernelSecurityBoot(
    securityByte: securityByte,
    architecture: architecture,
    randomization: randomization,
    hardeningCpus: UnsafeBufferPointer(start: hardeningStorage.baseAddress, count: count),
    speculationCpus: UnsafeBufferPointer(start: speculationStorage.baseAddress, count: count),
    table: table,
    runningTrain: runningTrain,
    keyringStorage: keyringStorage)
}
