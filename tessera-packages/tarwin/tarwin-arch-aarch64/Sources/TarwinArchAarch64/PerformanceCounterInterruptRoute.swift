/// Composition of the shared aarch64 PMU overflow PPI with the CPU-local
/// hard-lockup and sampling-counter owners of that one architectural signal
/// (Tarwin sections 18.2 and 28.3).
///
/// The line cannot name a counter: every owner must attribute the same
/// PMOVSCLR generation by architectural bit. This route therefore owns the
/// ordering boundary rather than session policy. It installs the private
/// line masked, masks delivery before the overflow bitmap is read, supplies
/// that one snapshot to the watchdog and fixed-bitmap counter router, and
/// re-enables delivery only after every owned bit has been serviced. Bits
/// that arrive during service remain later hardware evidence, while bits no
/// admitted owner claims remain explicit foreign evidence.

/// The first stage of one shared PMU overflow interrupt service.
public enum ArmPerformanceCounterInterruptServiceStart: Equatable, Sendable {
  /// The delivered INTID is not this route's PMU overflow PPI. Neither the
  /// redistributor nor the PMU was written and PMOVSCLR was not read as owned
  /// evidence.
  case foreignInterrupt
  /// The line belongs to this route but could not be proved masked. The
  /// overflow bitmap was not consumed because further delivery ownership is
  /// uncertain.
  case maskFailed
  /// Delivery is masked but no implemented general-counter overflow bit is
  /// pending. The caller still completes the line through `finishService`.
  case quiescent
  /// Delivery is masked and this is the one architectural overflow bitmap
  /// every source owner must service. Bits outside the low thirty-one general
  /// counter positions are not PMU event-counter ownership evidence here.
  case pending(UInt64)
}

/// Exact evidence from servicing one shared overflow generation with the
/// hard-lockup owner and registered sampling counters.
public struct ArmPerformanceCounterSharedService: Equatable, Sendable {
  /// The PMOVSCLR generation read once while the line was masked.
  public let pendingBits: UInt64
  /// The watchdog's exact ownership claim, or nil when this CPU has no
  /// hard-lockup owner in the composition.
  public let watchdogClaim: ArmHardLockupClaim?
  /// Every registered sampling counter's attribution and restart evidence.
  public let counterSummary: ArmPerformanceCounterOverflowServiceSummary
  /// Pending bits admitted by neither the watchdog nor the counter router.
  /// They are never cleared here: they belong to foreign or corrupt PMU
  /// ownership and must remain hardware evidence.
  public let foreignOverflowBits: UInt64

  @_semantics("tarwin.context.any")
  public init(
    pendingBits: UInt64,
    watchdogClaim: ArmHardLockupClaim?,
    counterSummary: ArmPerformanceCounterOverflowServiceSummary,
    foreignOverflowBits: UInt64
  ) {
    self.pendingBits = pendingBits
    self.watchdogClaim = watchdogClaim
    self.counterSummary = counterSummary
    self.foreignOverflowBits = foreignOverflowBits
  }
}

/// The outcome of one bounded shared-line service.
public enum ArmPerformanceCounterInterruptServiceResult: Equatable, Sendable {
  /// The INTID is foreign; nothing was read or written.
  case foreignInterrupt
  /// The hard-lockup counter is also registered as a sampling counter. This
  /// contradictory ownership shape was refused before any hardware write.
  case ownershipConflict
  /// The PPI could not be proved masked, so the overflow bitmap was not
  /// consumed.
  case maskFailed
  /// The no-capture service found a pending sampling-mode session. Nothing
  /// was consumed because restarting it without even attempting bounded
  /// call-chain capture would silently destroy the profiling evidence the
  /// overflow exists to produce. Use a sample-capturing service form.
  case sampleCaptureRequired(UInt64)
  /// All admitted owners were serviced from one bitmap and delivery was
  /// proved enabled again.
  case completed(ArmPerformanceCounterSharedService)
  /// At least one pending bit had no admitted owner. Owned bits were still
  /// serviced exactly, but delivery remains masked: re-enabling a level or
  /// edge source whose evidence this composition cannot attribute would only
  /// repeat the same corrupt interrupt. The caller must repair or quiesce the
  /// foreign source before invoking `finishService` or tearing the CPU down.
  case foreignSource(ArmPerformanceCounterSharedService)
  /// The owners were serviced but the line could not be proved enabled
  /// again. The carried evidence is exact; the composition must treat this
  /// CPU's overflow delivery as unavailable rather than assuming whether the
  /// final redistributor write took.
  case completionFailed(ArmPerformanceCounterSharedService)
}

/// The exact join between firmware's PMU overflow PPI and the CPU-local
/// performance owners. All operations are bounded: service iterates at most
/// thirty-one architectural counters and never scans performance-session
/// objects or pending interrupt namespaces.
public struct ArmPerformanceCounterInterruptRoute: Equatable, Sendable {
  public let binding: ArmPerformanceInterruptBinding

  /// Admit a binding only when it really is the PMU overflow source. An SPE
  /// binding has different source ownership, buffer state and priority and
  /// is refused rather than routed to PMU registers.
  @_semantics("tarwin.context.any")
  public init?(binding: ArmPerformanceInterruptBinding) {
    guard binding.kind == .pmuOverflow else { return nil }
    self.binding = binding
  }

  /// Admit firmware's PMU PPI, claim its scarce private identifier and
  /// construct the route. The caller retains ownership of `allocation` and
  /// of the claim's lifetime; a duplicate claim leaves the allocation
  /// unchanged and produces no route.
  @_semantics("tarwin.context.any")
  public init?(
    firmware interrupt: ArmFirmwareInterrupt,
    redistributorTyper: ArmGICRedistributorTyper,
    prioritySpace: ArmGICPrioritySpace,
    pseudoNMIPolicy policy: ArmGICPseudoNMIPolicy,
    allocation: inout ArmGICPrivateInterruptAllocation
  ) {
    guard
      let binding = ArmPerformanceInterruptBinding(
        kind: .pmuOverflow,
        firmware: interrupt,
        redistributorTyper: redistributorTyper,
        prioritySpace: prioritySpace,
        pseudoNMIPolicy: policy),
      allocation.claim(interrupt.interruptID),
      let route = ArmPerformanceCounterInterruptRoute(binding: binding)
    else { return nil }
    self = route
  }

  @_semantics("tarwin.context.any")
  public func owns(interruptID: UInt32) -> Bool {
    binding.line.interruptID == interruptID
  }

  /// Cold-install the PPI masked before any PMU counter is armed. The exact
  /// redistributor sequence is owned by `ArmGICPrivateLine.installMasked`.
  @_semantics("tarwin.context.any")
  public func installMasked<G: ArmGICPrivateInterruptMachine>(
    interruptMachine: inout G, registerWritePolls: UInt32
  ) -> Bool {
    binding.line.installMasked(machine: &interruptMachine, registerWritePolls: registerWritePolls)
  }

  /// Enable overflow delivery before the CPU-local counter owners are armed.
  /// Stale pre-ownership pending latch state is drained first; because no
  /// owned counter is running yet, a still-pending level input is refusal
  /// evidence rather than something the route may silently consume. Arming
  /// after publication leaves no window in which the first overflow can be
  /// raised while the redistributor is still masked.
  @_semantics("tarwin.context.any")
  public func publish<G: ArmGICPrivateInterruptMachine>(
    interruptMachine: inout G, registerWritePolls: UInt32
  ) -> Bool {
    guard binding.line.drainPendingBeforePublication(
      machine: &interruptMachine, registerWritePolls: registerWritePolls)
    else { return false }
    return binding.line.complete(
      machine: &interruptMachine, registerWritePolls: registerWritePolls)
  }

  /// Begin shared service. Masking precedes the one PMOVSCLR read so every
  /// owner and the composition's foreign-bit evidence describe one hardware
  /// generation. This method writes no PMU register; attribution is the
  /// caller's next bounded step using the returned bitmap.
  @_semantics("tarwin.context.any")
  public func beginService<M: ArmPerformanceMonitorMachine, G: ArmGICPrivateInterruptMachine>(
    interruptID: UInt32,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmPerformanceCounterInterruptServiceStart {
    guard owns(interruptID: interruptID) else { return .foreignInterrupt }
    guard binding.line.mask(machine: &interruptMachine, registerWritePolls: registerWritePolls)
    else { return .maskFailed }
    let pending = performanceMachine.readOverflowStatus() & UInt64(0xffff_ffff)
    return pending == 0 ? .quiescent : .pending(pending)
  }

  /// Re-enable the line after every admitted owner has serviced the bitmap
  /// returned by `beginService`. For an edge-triggered binding a newer edge
  /// latched during service is deliberately preserved; for a level-triggered
  /// binding a still-signaled source re-pends correctly. False means delivery
  /// was not proved and the route must not be treated as serviceable.
  @_semantics("tarwin.context.any")
  public func finishService<G: ArmGICPrivateInterruptMachine>(
    interruptMachine: inout G, registerWritePolls: UInt32
  ) -> Bool {
    binding.line.complete(machine: &interruptMachine, registerWritePolls: registerWritePolls)
  }

  /// Construct the exact shared-service evidence and make the route's one
  /// reopen decision. Foreign overflow evidence leaves the PPI masked by
  /// absence of a completion write; a completion-write failure carries the
  /// same exact owner evidence rather than hiding it.
  @_semantics("tarwin.context.any")
  private func completeSharedService<G: ArmGICPrivateInterruptMachine>(
    pendingBits: UInt64,
    watchdogClaim: ArmHardLockupClaim?,
    counterSummary: ArmPerformanceCounterOverflowServiceSummary,
    foreignOverflowBits: UInt64,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let service = ArmPerformanceCounterSharedService(
      pendingBits: pendingBits,
      watchdogClaim: watchdogClaim,
      counterSummary: counterSummary,
      foreignOverflowBits: foreignOverflowBits)
    guard service.foreignOverflowBits == 0 else { return .foreignSource(service) }
    guard finishService(
      interruptMachine: &interruptMachine, registerWritePolls: registerWritePolls)
    else { return .completionFailed(service) }
    return .completed(service)
  }

  /// Service one shared generation with the two architectural owner classes
  /// this package implements. The watchdog bit and sampling registrations
  /// must be disjoint; overlap is contradictory composition ownership and is
  /// refused before hardware is touched. Foreign pending bits are reported
  /// but never acknowledged, because clearing them would destroy evidence of
  /// an owner this route does not know. A pending sampling-mode counter is
  /// refused before service: use one of the sample-capturing forms so chain
  /// capture is at least attempted.
  @_semantics("tarwin.context.any")
  public func serviceShared<M: ArmPerformanceMonitorMachine, G: ArmGICPrivateInterruptMachine>(
    interruptID: UInt32,
    hardLockup: ArmHardLockupSource?,
    router: inout ArmPerformanceCounterOverflowRouter,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let watchdogBit = hardLockup?.counter.bit ?? 0
    guard watchdogBit & router.registeredCounters == 0 else { return .ownershipConflict }
    let started = beginService(
      interruptID: interruptID,
      performanceMachine: &performanceMachine,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .maskFailed: return .maskFailed
    case .quiescent: pending = 0
    case .pending(let bits): pending = bits
    }

    let sampleRequired = router.samplingServiceRequiredBits(pendingOverflows: pending)
    guard sampleRequired == 0 else { return .sampleCaptureRequired(sampleRequired) }
    let watchdogClaim = hardLockup?.claim(
      pendingOverflows: pending, machine: &performanceMachine)
    let summary = router.serviceOverflows(
      pendingOverflows: pending, machine: &performanceMachine)
    let watchdogEvidenceBit: UInt64
    switch watchdogClaim {
    case .heartbeat, .heartbeatWithoutRestart: watchdogEvidenceBit = watchdogBit
    case .anotherOverflow, nil: watchdogEvidenceBit = 0
    }
    return completeSharedService(
      pendingBits: pending,
      watchdogClaim: watchdogClaim,
      counterSummary: summary,
      foreignOverflowBits: (summary.unownedOverflowBits | (pending & (UInt64(1) << 31)))
        & ~watchdogEvidenceBit,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
  }

  /// Service one shared generation when the composition also owns PMCCNTR.
  /// This form uses the router's complete architectural bitmap path, so bit
  /// thirty-one is attributed to the registered architected cycle-counter
  /// session rather than left permanently foreign. All other ownership and
  /// completion rules are identical to `serviceShared`: the one masked
  /// PMOVSCLR snapshot is shared by every owner, foreign bits are never
  /// acknowledged and contradictory watchdog/sampling ownership is refused
  /// before hardware is touched.
  @_semantics("tarwin.context.any")
  public func serviceSharedWithCycleCounter<
    M: ArmPerformanceCycleCounterMachine,
    G: ArmGICPrivateInterruptMachine
  >(
    interruptID: UInt32,
    hardLockup: ArmHardLockupSource?,
    router: inout ArmPerformanceCounterOverflowRouter,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let watchdogBit = hardLockup?.counter.bit ?? 0
    guard watchdogBit & router.registeredCounters == 0 else { return .ownershipConflict }
    let started = beginService(
      interruptID: interruptID,
      performanceMachine: &performanceMachine,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .maskFailed: return .maskFailed
    case .quiescent: pending = 0
    case .pending(let bits): pending = bits
    }

    let sampleRequired = router.samplingServiceRequiredBits(pendingOverflows: pending)
    guard sampleRequired == 0 else { return .sampleCaptureRequired(sampleRequired) }
    let watchdogClaim = hardLockup?.claim(
      pendingOverflows: pending, machine: &performanceMachine)
    let summary = router.serviceOverflowsWithCycleCounter(
      pendingOverflows: pending, machine: &performanceMachine)
    let watchdogEvidenceBit: UInt64
    switch watchdogClaim {
    case .heartbeat, .heartbeatWithoutRestart: watchdogEvidenceBit = watchdogBit
    case .anotherOverflow, nil: watchdogEvidenceBit = 0
    }
    return completeSharedService(
      pendingBits: pending,
      watchdogClaim: watchdogClaim,
      counterSummary: summary,
      foreignOverflowBits: summary.unownedOverflowBits & ~watchdogEvidenceBit,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
  }

  /// Service one shared general-counter generation and capture bounded
  /// frame-pointer evidence for sampling counters. The ordering is the same
  /// as the no-capture form: the PPI is masked before PMOVSCLR is sampled,
  /// watchdog evidence is claimed while delivery remains masked, exactly the
  /// original bitmap is serviced, foreign evidence is never acknowledged and
  /// the line is reopened only when every bit was attributable. A sample whose
  /// chain cannot be captured or whose sink has no room is exact loss evidence
  /// in the counter summary; the counter is still restarted because the
  /// measurement boundary itself was owned.
  @_semantics("tarwin.context.any")
  public func serviceSharedSamples<
    M: ArmPerformanceMonitorMachine,
    G: ArmGICPrivateInterruptMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    interruptID: UInt32,
    hardLockup: ArmHardLockupSource?,
    router: inout ArmPerformanceCounterOverflowRouter,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let watchdogBit = hardLockup?.counter.bit ?? 0
    guard watchdogBit & router.registeredCounters == 0 else { return .ownershipConflict }
    let started = beginService(
      interruptID: interruptID,
      performanceMachine: &performanceMachine,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .maskFailed: return .maskFailed
    case .quiescent: pending = 0
    case .pending(let bits): pending = bits
    }

    let watchdogClaim = hardLockup?.claim(
      pendingOverflows: pending, machine: &performanceMachine)
    let summary = router.serviceOverflowSamples(
      pendingOverflows: pending,
      machine: &performanceMachine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    let watchdogEvidenceBit: UInt64
    switch watchdogClaim {
    case .heartbeat, .heartbeatWithoutRestart: watchdogEvidenceBit = watchdogBit
    case .anotherOverflow, nil: watchdogEvidenceBit = 0
    }
    return completeSharedService(
      pendingBits: pending,
      watchdogClaim: watchdogClaim,
      counterSummary: summary,
      foreignOverflowBits: (summary.unownedOverflowBits | (pending & (UInt64(1) << 31)))
        & ~watchdogEvidenceBit,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
  }

  /// Service one complete architectural overflow bitmap, including PMCCNTR,
  /// with bounded frame-pointer capture. Bit thirty-one is owned by the
  /// registered cycle-counter session rather than permanently foreign, while
  /// the one masked snapshot remains the exact generation shared by watchdog,
  /// indexed-counter and cycle-counter evidence.
  @_semantics("tarwin.context.any")
  public func serviceSharedSamplesWithCycleCounter<
    M: ArmPerformanceCycleCounterMachine,
    G: ArmGICPrivateInterruptMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    interruptID: UInt32,
    hardLockup: ArmHardLockupSource?,
    router: inout ArmPerformanceCounterOverflowRouter,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let watchdogBit = hardLockup?.counter.bit ?? 0
    guard watchdogBit & router.registeredCounters == 0 else { return .ownershipConflict }
    let started = beginService(
      interruptID: interruptID,
      performanceMachine: &performanceMachine,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .maskFailed: return .maskFailed
    case .quiescent: pending = 0
    case .pending(let bits): pending = bits
    }

    let watchdogClaim = hardLockup?.claim(
      pendingOverflows: pending, machine: &performanceMachine)
    let summary = router.serviceOverflowSamplesWithCycleCounter(
      pendingOverflows: pending,
      machine: &performanceMachine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
    let watchdogEvidenceBit: UInt64
    switch watchdogClaim {
    case .heartbeat, .heartbeatWithoutRestart: watchdogEvidenceBit = watchdogBit
    case .anotherOverflow, nil: watchdogEvidenceBit = 0
    }
    return completeSharedService(
      pendingBits: pending,
      watchdogClaim: watchdogClaim,
      counterSummary: summary,
      foreignOverflowBits: summary.unownedOverflowBits & ~watchdogEvidenceBit,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
  }

  /// Service one shared general-counter generation with ordinary frame and
  /// FEAT_GCS corroboration. Ownership is proved before either memory
  /// authority is touched. The guarded-control window is separate authority
  /// because its copy-fault behavior can differ from the interrupted thread's
  /// ordinary stack even when both describe the same sample.
  @_semantics("tarwin.context.any")
  public func serviceSharedSamplesWithGuardedControl<
    M: ArmPerformanceMonitorMachine,
    G: ArmGICPrivateInterruptMachine,
    C: ArmCallChainMemory,
    GC: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    interruptID: UInt32,
    hardLockup: ArmHardLockupSource?,
    router: inout ArmPerformanceCounterOverflowRouter,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout GC,
    sink: inout S
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let watchdogBit = hardLockup?.counter.bit ?? 0
    guard watchdogBit & router.registeredCounters == 0 else { return .ownershipConflict }
    let started = beginService(
      interruptID: interruptID,
      performanceMachine: &performanceMachine,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .maskFailed: return .maskFailed
    case .quiescent: pending = 0
    case .pending(let bits): pending = bits
    }

    let watchdogClaim = hardLockup?.claim(
      pendingOverflows: pending, machine: &performanceMachine)
    let summary = router.serviceOverflowSamplesWithGuardedControl(
      pendingOverflows: pending,
      machine: &performanceMachine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink)
    let watchdogEvidenceBit: UInt64
    switch watchdogClaim {
    case .heartbeat, .heartbeatWithoutRestart: watchdogEvidenceBit = watchdogBit
    case .anotherOverflow, nil: watchdogEvidenceBit = 0
    }
    return completeSharedService(
      pendingBits: pending,
      watchdogClaim: watchdogClaim,
      counterSummary: summary,
      foreignOverflowBits: (summary.unownedOverflowBits | (pending & (UInt64(1) << 31)))
        & ~watchdogEvidenceBit,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
  }

  /// Service the complete architectural bitmap with ordinary frame and
  /// FEAT_GCS corroboration, including PMCCNTR. Snapshot sharing keeps
  /// watchdog, indexed-counter and cycle-counter ownership in one hardware
  /// generation while preserving ownership-before-memory ordering for both
  /// chain authorities.
  @_semantics("tarwin.context.any")
  public func serviceSharedSamplesWithCycleCounterAndGuardedControl<
    M: ArmPerformanceCycleCounterMachine,
    G: ArmGICPrivateInterruptMachine,
    C: ArmCallChainMemory,
    GC: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    interruptID: UInt32,
    hardLockup: ArmHardLockupSource?,
    router: inout ArmPerformanceCounterOverflowRouter,
    performanceMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout GC,
    sink: inout S
  ) -> ArmPerformanceCounterInterruptServiceResult {
    let watchdogBit = hardLockup?.counter.bit ?? 0
    guard watchdogBit & router.registeredCounters == 0 else { return .ownershipConflict }
    let started = beginService(
      interruptID: interruptID,
      performanceMachine: &performanceMachine,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
    let pending: UInt64
    switch started {
    case .foreignInterrupt: return .foreignInterrupt
    case .maskFailed: return .maskFailed
    case .quiescent: pending = 0
    case .pending(let bits): pending = bits
    }

    let watchdogClaim = hardLockup?.claim(
      pendingOverflows: pending, machine: &performanceMachine)
    let summary = router.serviceOverflowSamplesWithCycleCounterAndGuardedControl(
      pendingOverflows: pending,
      machine: &performanceMachine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink)
    let watchdogEvidenceBit: UInt64
    switch watchdogClaim {
    case .heartbeat, .heartbeatWithoutRestart: watchdogEvidenceBit = watchdogBit
    case .anotherOverflow, nil: watchdogEvidenceBit = 0
    }
    return completeSharedService(
      pendingBits: pending,
      watchdogClaim: watchdogClaim,
      counterSummary: summary,
      foreignOverflowBits: summary.unownedOverflowBits & ~watchdogEvidenceBit,
      interruptMachine: &interruptMachine,
      registerWritePolls: registerWritePolls)
  }

  /// Stop controller delivery. Counter and watchdog teardown remain separate
  /// source-owner operations because stopping a PMU counter changes measurement
  /// evidence and must be accounted by its owner rather than hidden in an
  /// interrupt-object operation.
  @_semantics("tarwin.context.any")
  public func stopDelivery<G: ArmGICPrivateInterruptMachine>(
    interruptMachine: inout G, registerWritePolls: UInt32
  ) -> Bool {
    binding.line.mask(machine: &interruptMachine, registerWritePolls: registerWritePolls)
  }
}
