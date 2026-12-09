/// The architected aarch64 PMU cycle counter behind Tarwin's
/// `PerformanceSession` objects (section 28.3).
///
/// PMCCNTR_EL0 is not event counter thirty-one in the indexed PMEVCNTRn
/// namespace. It is a separate architected cycle-count register with its own
/// PMCCFILTR_EL0 privilege filter and with bit thirty-one of the shared
/// counter-enable, interrupt-enable and overflow-status bitmaps. Treating it
/// as a programmable event counter would either write the wrong register or
/// leave bit thirty-one permanently foreign in the shared overflow route.
/// This file owns the exact cycle-counter session: discovery admission,
/// PMCR.LC sixty-four-bit operation, scope filtering, wrapping-aware reads
/// and overflow restart. Per-thread migration, session lifetime, call-chain
/// serialization and the entitlement boundary remain performance-session
/// composition.
///
/// The cycle counter is deliberately independent of the scarce general
/// counter allocator. A CPU has exactly one architected cycle counter, so a
/// CPU-local performance owner either registers that one owner or leaves bit
/// thirty-one unattributed. General counters remain available for events
/// other than processor cycles.

/// PMU machine operations needed by the architected cycle counter. This is
/// an extension of the general performance-monitor machine rather than a
/// replacement because owners still share PMCR, PMCNTEN, PMINTEN and PMOVS.
public protocol ArmPerformanceCycleCounterMachine: ArmPerformanceMonitorMachine {
  /// Read PMCCNTR_EL0, the full architectural cycle counter.
  @_semantics("tarwin.context.any")
  mutating func readCycleCounter() -> UInt64
  /// Write PMCCNTR_EL0 exactly. Writes are privileged ownership operations;
  /// user-mode direct counter access is a separate grant surface.
  @_semantics("tarwin.context.any")
  mutating func writeCycleCounter(_ value: UInt64)
  /// Read PMCCFILTR_EL0, the cycle counter's architectural privilege filter.
  @_semantics("tarwin.context.any")
  mutating func readCycleCounterFilter() -> UInt64
  /// Write PMCCFILTR_EL0 exactly.
  @_semantics("tarwin.context.any")
  mutating func writeCycleCounterFilter(_ value: UInt64)
}

/// One CPU-local architected cycle-counter session. The counter always uses
/// PMCR.LC sixty-four-bit operation while this session is armed. PMCR.LP is
/// deliberately preserved rather than owned because it belongs jointly to
/// the separate indexed event-counter owners. Counting sessions therefore
/// widen only one exact modulo-2^64 counter, while sampling periods use the
/// architectural negated-load contract in the same width and preserve their
/// unexpired remainder across stop/rearm transitions.
public struct ArmPerformanceCycleCounterSession: Equatable, Sendable {
  /// Architectural overflow-bit index used in PMCNTEN, PMINTEN and PMOVS.
  public static let counterIndex: UInt8 = 31
  /// Longest admitted sampling period. The high bit of the negated load is
  /// set for every admitted period, matching the general counters' rule that
  /// a sampling interval overflow exactly once at zero rather than beginning
  /// in an already-wrapped small positive state.
  public static let longestPeriod: UInt64 = 0x7fff_ffff_ffff_ffff

  /// Semantic CPU-cycles event evidence carried in samples. PMCCNTR has no
  /// event-number register; this is the architectural common event whose
  /// meaning the fixed counter implements.
  public let event: ArmPerformanceCounterEvent
  public let mode: ArmPerformanceCounterMode
  public private(set) var lastRaw: UInt64 = 0
  public private(set) var total: UInt64 = 0
  /// Events already consumed in the current sampling period, preserved across
  /// stop/rearm transitions so the next counter load is the exact remainder.
  public private(set) var samplePeriodElapsed: UInt64 = 0
  public private(set) var overflows: UInt64 = 0
  public private(set) var running = false
  private var hasArmed = false

  /// Admit a session only against evidence that the CPU really has an
  /// architected PMU. A machine with zero general event counters can still
  /// have PMCCNTR, so general counter count is deliberately not part of this
  /// admission.
  @_semantics("tarwin.context.any")
  public init?(
    scope: ArmPerformanceCounterScope,
    mode: ArmPerformanceCounterMode,
    evidence: ArmPerformanceCounterMachineEvidence
  ) {
    guard evidence.hasArchitectedPMU,
      let event = ArmPerformanceCounterEvent(
        rawEvent: UInt16(ArmPMU.cpuCyclesEvent), scope: scope)
    else { return nil }
    if case .sampling(let period) = mode {
      guard period > 0, period <= Self.longestPeriod else { return nil }
    }
    self.event = event
    self.mode = mode
  }

  @_semantics("tarwin.context.any")
  public var scope: ArmPerformanceCounterScope { event.scope }

  @_semantics("tarwin.context.any")
  public var counterIndex: UInt8 { Self.counterIndex }

  @_semantics("tarwin.context.any")
  public var counterBit: UInt64 { ArmPMU.cycleCounterBit }

  @_semantics("tarwin.context.any")
  private var loadValue: UInt64 {
    guard let period = mode.samplePeriod else { return 0 }
    let elapsed = samplePeriodElapsed % period
    let remaining = elapsed == 0 ? period : period - elapsed
    return 0 &- remaining
  }

  @_semantics("tarwin.context.any")
  private mutating func accumulate(_ advance: UInt64) {
    total &+= advance
    if let period = mode.samplePeriod {
      let advanceInPeriod = advance % period
      let elapsed = samplePeriodElapsed + advanceInPeriod
      samplePeriodElapsed = elapsed >= period ? elapsed - period : elapsed
    }
  }

  @_semantics("tarwin.context.any")
  private func disable<M: ArmPerformanceCycleCounterMachine>(_ machine: inout M) {
    machine.writeCounterEnableClear(counterBit)
    machine.writeInterruptEnableClear(counterBit)
  }

  /// Program and start the architected cycle counter. Every security-
  /// significant write is read back; failure leaves both counting and its
  /// interrupt disabled. PMCR.LC is part of ownership because a counter
  /// running in thirty-two-bit compatibility overflow mode is a different
  /// measurement contract even when the register read is sixty-four bits
  /// wide. PMCR.LP is preserved rather than owned because that bit belongs
  /// jointly to the separate indexed event-counter composition.
  @_semantics("tarwin.context.any")
  public mutating func arm<M: ArmPerformanceCycleCounterMachine>(_ machine: inout M) -> Bool {
    running = false
    disable(&machine)
    machine.writeOverflowClear(counterBit)
    machine.writeCycleCounterFilter(scope.filterBits)
    guard machine.readCycleCounterFilter() & ArmPMU.counterFilterMask == scope.filterBits
    else { return false }
    machine.writeCycleCounter(loadValue)
    guard machine.readCycleCounter() == loadValue else {
      disable(&machine)
      return false
    }
    if mode.samplePeriod != nil {
      machine.writeInterruptEnableSet(counterBit)
      guard machine.readInterruptEnable() & counterBit != 0 else {
        disable(&machine)
        return false
      }
    } else {
      machine.writeInterruptEnableClear(counterBit)
      guard machine.readInterruptEnable() & counterBit == 0 else {
        disable(&machine)
        return false
      }
    }
    let control = machine.readControl()
    machine.writeControl(control | ArmPMU.controlEnable | ArmPMU.controlLongCycleCounter)
    let programmedControl = machine.readControl()
    guard programmedControl & ArmPMU.controlEnable != 0,
      programmedControl & ArmPMU.controlLongCycleCounter != 0
    else {
      disable(&machine)
      return false
    }
    machine.writeCounterEnableSet(counterBit)
    guard machine.readCounterEnable() & counterBit != 0 else {
      disable(&machine)
      return false
    }
    lastRaw = loadValue
    if !hasArmed {
      total = 0
      samplePeriodElapsed = 0
      overflows = 0
      hasArmed = true
    }
    running = true
    return true
  }

  @_semantics("tarwin.context.any")
  private func ownershipEvidenceHolds<M: ArmPerformanceCycleCounterMachine>(
    _ machine: inout M
  ) -> Bool {
    let control = machine.readControl()
    guard machine.readCycleCounterFilter() & ArmPMU.counterFilterMask == scope.filterBits,
      control & ArmPMU.controlEnable != 0,
      control & ArmPMU.controlLongCycleCounter != 0
    else { return false }
    if mode.samplePeriod == nil {
      return machine.readInterruptEnable() & counterBit == 0
    }
    return machine.readInterruptEnable() & counterBit != 0
  }

  /// Read and widen the sixty-four-bit cycle counter. Nil means ownership
  /// evidence is absent; the accumulated total deliberately does not advance
  /// across unverified state.
  @_semantics("tarwin.context.any")
  public mutating func read<M: ArmPerformanceCycleCounterMachine>(_ machine: inout M) -> UInt64? {
    guard running, machine.readCounterEnable() & counterBit != 0,
      ownershipEvidenceHolds(&machine)
    else { return nil }
    let raw = machine.readCycleCounter()
    accumulate(raw &- lastRaw)
    lastRaw = raw
    return total
  }

  /// Stop counting and return the last verified total plus exact raw machine
  /// state. A failed final read does not rewrite the old total as if the
  /// missing interval had zero cost.
  @_semantics("tarwin.context.any")
  public mutating func stop<M: ArmPerformanceCycleCounterMachine>(
    _ machine: inout M
  ) -> (verifiedTotal: UInt64?, rawCounter: UInt64) {
    let verified = read(&machine)
    let raw = machine.readCycleCounter()
    disable(&machine)
    running = false
    return (verified, raw)
  }

  /// Attribute bit thirty-one outside the one-snapshot shared service. This
  /// form samples PMOVSCLR itself; inside the shared route every owner must
  /// instead consume the single masked bitmap, so the route always uses the
  /// `pendingOverflows` overload.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflow<M: ArmPerformanceCycleCounterMachine>(
    _ machine: inout M
  ) -> ArmPerformanceCounterOverflowClaim {
    serviceOverflow(pendingOverflows: machine.readOverflowStatus(), machine: &machine)
  }

  /// Attribute bit thirty-one in one already-sampled architectural overflow
  /// bitmap. Ownership requires the snapshot bit, interrupt enable, counter
  /// enable, exact PMCCFILTR scope and exact PMCR width/enable state
  /// together. The bitmap is never re-read here: a bit that arrives during
  /// another owner's restart belongs to the next masked generation, not
  /// retrospectively to the interrupt already being serviced. The stopped
  /// counter cannot overflow again during service, so a set bit after the
  /// acknowledge write is not new sample evidence; exact write failure
  /// evidence is carried by the counter-enable readbacks.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflow<M: ArmPerformanceCycleCounterMachine>(
    pendingOverflows: UInt64, machine: inout M
  ) -> ArmPerformanceCounterOverflowClaim {
    guard running, mode.samplePeriod != nil,
      pendingOverflows & counterBit != 0,
      machine.readCounterEnable() & counterBit != 0,
      ownershipEvidenceHolds(&machine)
    else { return .foreign }
    machine.writeCounterEnableClear(counterBit)
    guard machine.readCounterEnable() & counterBit == 0 else {
      running = false
      return .restartFailed
    }
    let raw = machine.readCycleCounter()
    accumulate(raw &- lastRaw)
    machine.writeOverflowClear(counterBit)
    machine.writeCycleCounter(loadValue)
    guard machine.readCycleCounter() == loadValue else {
      running = false
      return .restartFailed
    }
    machine.writeCounterEnableSet(counterBit)
    guard machine.readCounterEnable() & counterBit != 0 else {
      running = false
      return .restartFailed
    }
    overflows &+= 1
    lastRaw = loadValue
    return .restarted
  }

  /// Service an overflow and, only after cycle-counter ownership succeeds,
  /// capture the interrupted frame-pointer chain as the corresponding
  /// sample. A foreign or failed claim never spends interrupt time walking
  /// memory for another owner's event.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSample<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory
  >(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C
  ) -> (claim: ArmPerformanceCounterOverflowClaim, sample: ArmPerformanceSampleEvidence?) {
    serviceOverflowSample(
      pendingOverflows: machine.readOverflowStatus(),
      machine: &machine, frame: frame, walker: walker, memory: &memory)
  }

  /// The one-snapshot form of `serviceOverflowSample`: the ownership claim
  /// attributes the shared masked bitmap rather than re-reading PMOVSCLR.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSample<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C
  ) -> (claim: ArmPerformanceCounterOverflowClaim, sample: ArmPerformanceSampleEvidence?) {
    let claim = serviceOverflow(pendingOverflows: pendingOverflows, machine: &machine)
    guard claim == .restarted,
      let chain = frame.captureFramePointerCallChain(walker: walker, memory: &memory)
    else { return (claim, nil) }
    return (
      claim,
      ArmPerformanceSampleEvidence(
        counterIndex: counterIndex, event: event, sampleOrdinal: overflows, callChain: chain))
  }

  /// The FEAT_GCS sampling form of `serviceOverflowSample`. Both chains are
  /// captured only after the same exact counter ownership claim. The frame
  /// chain remains primary evidence while the guarded-control chain is
  /// independent backward-edge corroboration, and the two memory readers may
  /// be different safe-copy authorities.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSampleWithGuardedControl<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory
  >(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G
  ) -> (claim: ArmPerformanceCounterOverflowClaim, sample: ArmPerformanceSampleEvidence?) {
    serviceOverflowSampleWithGuardedControl(
      pendingOverflows: machine.readOverflowStatus(),
      machine: &machine, frame: frame, walker: walker, memory: &memory,
      guardedWalker: guardedWalker, guardedMemory: &guardedMemory)
  }

  /// The one-snapshot form of `serviceOverflowSampleWithGuardedControl`:
  /// the ownership claim attributes the shared masked bitmap rather than
  /// re-reading PMOVSCLR.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSampleWithGuardedControl<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G
  ) -> (claim: ArmPerformanceCounterOverflowClaim, sample: ArmPerformanceSampleEvidence?) {
    let claim = serviceOverflow(pendingOverflows: pendingOverflows, machine: &machine)
    guard claim == .restarted,
      let chain = frame.captureFramePointerCallChain(walker: walker, memory: &memory)
    else { return (claim, nil) }
    let guarded = frame.captureGuardedControlCallChain(
      walker: guardedWalker, memory: &guardedMemory)
    return (
      claim,
      ArmPerformanceSampleEvidence(
        counterIndex: counterIndex, event: event, sampleOrdinal: overflows,
        callChain: chain, guardedControlCallChain: guarded))
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmccntr") private func readPMCCNTRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmccntr") private func writePMCCNTRAssembly(_ value: UInt64)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_read_pmccfiltr") private func readPMCCFILTRAssembly() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_pmu_write_pmccfiltr") private func writePMCCFILTRAssembly(_ value: UInt64)

  extension ArmLocalPerformanceMonitorMachine: ArmPerformanceCycleCounterMachine {
    public func readCycleCounter() -> UInt64 { readPMCCNTRAssembly() }
    public func writeCycleCounter(_ value: UInt64) { writePMCCNTRAssembly(value) }
    public func readCycleCounterFilter() -> UInt64 { readPMCCFILTRAssembly() }
    public func writeCycleCounterFilter(_ value: UInt64) { writePMCCFILTRAssembly(value) }
  }
#endif
