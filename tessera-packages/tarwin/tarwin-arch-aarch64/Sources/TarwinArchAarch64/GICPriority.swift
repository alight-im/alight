/// GIC priority-space facts and Tarwin's pseudo-NMI priority plan.
///
/// AArch64 GIC priority values are eight-bit bytes whose implemented bits are
/// the most significant ones: numerically lower values are higher priority.
/// The priority mask register has the same canonical form. Following the
/// architectural rule, an interrupt whose priority is numerically greater than
/// ICC_PMR is masked; one equal to or lower than the mask may be signaled.
public struct ArmGICPrioritySpace: Equatable, Sendable {
  public let implementedBits: UInt8
  public let canonicalMask: UInt8
  public let step: UInt8
  public let maximumCanonicalValue: UInt8

  /// ICC_CTLR_EL1 encodes the implemented priority count minus one in bits
  /// [10:8], with the architecturally valid encodings 3...7 representing
  /// four through eight bits. Lower encodings are reserved and must not be
  /// silently interpreted as a priority width.
  @_semantics("tarwin.context.any")
  public init?(controlRegister: UInt64) {
    let encoding = (controlRegister >> 8) & 0x7
    guard encoding >= 3 else { return nil }
    self.init(implementedBits: UInt8(encoding + 1))
  }

  /// GICv3 implementations implement four through eight priority bits. The
  /// count is CPU-interface evidence read by the composition; accepting a
  /// reserved width here would silently change every priority's meaning.
  @_semantics("tarwin.context.any")
  public init?(implementedBits: UInt8) {
    guard (4...8).contains(implementedBits) else { return nil }
    self.implementedBits = implementedBits
    let lowBitCount = 8 - implementedBits
    canonicalMask = UInt8((UInt16(1) << implementedBits) - 1) << lowBitCount
    step = UInt8(1) << lowBitCount
    maximumCanonicalValue = canonicalMask
  }

  /// A byte whose unimplemented low bits are zero. Rejecting noncanonical
  /// input prevents a value from being silently rounded to another priority.
  @_semantics("tarwin.context.any")
  public func canonicalPriority(_ value: UInt8) -> UInt8? {
    value & ~canonicalMask == 0 ? value : nil
  }

  /// Whether `priority` is masked when ICC_PMR holds `priorityMask`.
  /// Both values must already be canonical for this priority space.
  @_semantics("tarwin.context.any")
  public func masks(priority: UInt8, priorityMask: UInt8) -> Bool {
    priority > priorityMask
  }
}

/// Number of ICC_AP1Rn_EL1 registers architecturally meaningful for an
/// implemented Group-1 priority width. Four or five priority bits use only
/// AP1R0, six add AP1R1, and seven or eight use all four registers. CPU
/// initialization must not access wider registers on narrower implementations:
/// they are not part of that implementation's architected CPU-interface state.
@_semantics("tarwin.context.any")
public func armGICGroup1ActivePriorityRegisterCount(implementedBits: UInt8) -> Int? {
  switch implementedBits {
  case 4, 5: return 1
  case 6: return 2
  case 7, 8: return 4
  default: return nil
  }
}

/// The watchdog/profiling pseudo-NMI band and ordinary-interrupt mask.
/// Pseudo-NMI priorities are numerically lower (higher priority) than the
/// ordinary band and remain signalable while ordinary interrupts are masked
/// through ICC_PMR. This is priority masking, not a claim that the architected
/// interrupt becomes a true unmaskable NMI.
public struct ArmGICPseudoNMIPolicy: Equatable, Sendable {
  public let watchdogPriority: UInt8
  public let profilingPriority: UInt8
  public let ordinaryPriority: UInt8
  public let maskOrdinaryInterruptsPMR: UInt8
  public let interruptsOnPMR: UInt8

  @_semantics("tarwin.context.any")
  public init?(
    space: ArmGICPrioritySpace,
    watchdogPriority: UInt8,
    profilingPriority: UInt8,
    ordinaryPriority: UInt8,
    maskOrdinaryInterruptsPMR: UInt8,
    interruptsOnPMR: UInt8
  ) {
    guard space.canonicalPriority(watchdogPriority) != nil,
      space.canonicalPriority(profilingPriority) != nil,
      space.canonicalPriority(ordinaryPriority) != nil,
      space.canonicalPriority(maskOrdinaryInterruptsPMR) != nil,
      space.canonicalPriority(interruptsOnPMR) != nil,
      watchdogPriority != profilingPriority,
      watchdogPriority < ordinaryPriority,
      profilingPriority < ordinaryPriority,
      max(watchdogPriority, profilingPriority) <= maskOrdinaryInterruptsPMR,
      ordinaryPriority > maskOrdinaryInterruptsPMR,
      ordinaryPriority <= interruptsOnPMR
    else { return nil }
    self.watchdogPriority = watchdogPriority
    self.profilingPriority = profilingPriority
    self.ordinaryPriority = ordinaryPriority
    self.maskOrdinaryInterruptsPMR = maskOrdinaryInterruptsPMR
    self.interruptsOnPMR = interruptsOnPMR
  }

  @_semantics("tarwin.context.any")
  public func watchdogSurvivesOrdinaryMask(in space: ArmGICPrioritySpace) -> Bool {
    !space.masks(priority: watchdogPriority, priorityMask: maskOrdinaryInterruptsPMR)
  }

  @_semantics("tarwin.context.any")
  public func profilingSurvivesOrdinaryMask(in space: ArmGICPrioritySpace) -> Bool {
    !space.masks(priority: profilingPriority, priorityMask: maskOrdinaryInterruptsPMR)
  }

  @_semantics("tarwin.context.any")
  public func ordinaryIsMasked(in space: ArmGICPrioritySpace) -> Bool {
    space.masks(priority: ordinaryPriority, priorityMask: maskOrdinaryInterruptsPMR)
  }

  @_semantics("tarwin.context.any")
  public func ordinaryIsEnabled(in space: ArmGICPrioritySpace) -> Bool {
    !space.masks(priority: ordinaryPriority, priorityMask: interruptsOnPMR)
  }

  /// The PMR value an interrupt-masking critical section publishes. Lower
  /// priority-mask values are more restrictive, so an already stronger mask is
  /// never weakened by a nested ordinary-interrupt lock. The returned value is
  /// the value to write; the original PMR remains the restore token.
  @_semantics("tarwin.context.any")
  public func priorityMaskMaskingOrdinaryInterrupts(currentPMR: UInt8) -> UInt8 {
    min(currentPMR, maskOrdinaryInterruptsPMR)
  }
}

/// Tarwin's fixed priority assignment. The values use the implemented high
/// bits even in the minimum four-bit priority space, so one assignment has the
/// same meaning on every conforming GICv3 implementation. Watchdog evidence
/// outranks profiling because losing it can reset the machine; both outrank
/// ordinary driver and kernel interrupts.
@_semantics("tarwin.context.any")
public func armGICTarwinPseudoNMIPolicy(
  space: ArmGICPrioritySpace
) -> ArmGICPseudoNMIPolicy? {
  ArmGICPseudoNMIPolicy(
    space: space,
    watchdogPriority: 0x10,
    profilingPriority: 0x20,
    ordinaryPriority: 0xa0,
    maskOrdinaryInterruptsPMR: 0x30,
    interruptsOnPMR: space.maximumCanonicalValue)
}
