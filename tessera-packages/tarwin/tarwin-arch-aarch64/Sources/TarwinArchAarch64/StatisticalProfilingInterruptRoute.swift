/// Composition of a statistical-profiling session with its firmware-described
/// private profiling-buffer interrupt (Tarwin sections 18.2 and 28.3).
///
/// The route object deliberately owns neither the profiling session nor the
/// redistributor. The performance-session composition owns session lifetime,
/// buffer memory and sample consumption; the interrupt composition owns CPU
/// interrupt objects and serialization. This value joins those two exact
/// pieces at the architectural boundary so their ordering cannot be reinvented
/// incorrectly: install the line masked, arm profiling, enable delivery, mask
/// delivery before reading a live buffer event, consume the bytes, rearm the
/// buffer and only then complete the line.

/// The result of arming a profiling session and publishing its interrupt.
public enum ArmStatisticalProfilingInterruptArmResult: Equatable, Sendable {
  /// Profiling is running and the PPI is enabled.
  case armed
  /// The profiling session refused its exact register program and remains
  /// disabled. The interrupt line was not enabled.
  case profilingRefused
  /// Profiling armed but the interrupt line could not be proved enabled. The
  /// route stopped profiling again; the carried values are the exact drain
  /// state observed while stopping it. The composition must treat the route
  /// as unavailable rather than assuming whether the controller write took.
  case interruptCompletionFailed(bytesWritten: UInt64?, sampleCount: UInt64, rawStatus: UInt64)
}

/// The first attribution step of one profiling-buffer interrupt.
public enum ArmStatisticalProfilingInterruptServiceStart: Equatable, Sendable {
  /// The delivered INTID is not this route's profiling-buffer PPI. Nothing
  /// was written and the profiling registers were not read as owned evidence.
  case foreignInterrupt
  /// The line belongs to this route but could not be masked. PMBSR was not
  /// consumed because buffer evidence cannot be owned while further delivery
  /// may still be live.
  case maskFailed
  /// The line was masked but PMBSR did not report a service event. This is
  /// spurious or already-consumed evidence; no buffer bytes belong to the
  /// performance session.
  case quiescent
  /// The line was masked and this exact buffer event belongs to the session.
  /// PMBSR remains set until the composition has consumed the bytes and
  /// chooses the rearm or stop outcome.
  case service(ArmStatisticalProfilingService)
}

/// The result of completing an owned profiling-buffer service event.
public enum ArmStatisticalProfilingInterruptServiceCompletion: Equatable, Sendable {
  /// The consumed buffer was rearmed and the PPI was enabled again.
  case completed
  /// The rearm offset or register programming was refused. Profiling remains
  /// stopped and the PPI remains masked; no interrupt completion was claimed.
  case rearmRefused
  /// The buffer was rearmed but the PPI could not be proved enabled again.
  /// Profiling was stopped so it cannot continue writing without a delivery
  /// owner; the carried values are the exact stop drain evidence.
  case completionFailed(bytesWritten: UInt64?, sampleCount: UInt64, rawStatus: UInt64)
}

/// The exact outcome of tearing down the interrupt/session pair.
public struct ArmStatisticalProfilingInterruptStopResult: Equatable, Sendable {
  /// Whether the redistributor half of teardown was proved. Even when this is
  /// false the profiling source is still stopped, because leaving a producer
  /// running behind uncertain controller state would create unowned writes.
  public let lineMasked: Bool
  public let bytesWritten: UInt64?
  public let sampleCount: UInt64
  public let rawStatus: UInt64

  @_semantics("tarwin.context.any")
  public init(
    lineMasked: Bool, bytesWritten: UInt64?, sampleCount: UInt64, rawStatus: UInt64
  ) {
    self.lineMasked = lineMasked
    self.bytesWritten = bytesWritten
    self.sampleCount = sampleCount
    self.rawStatus = rawStatus
  }
}

/// The exact join between one statistical-profiling session and its private
/// buffer interrupt. All methods are constant-cost register operations; none
/// scans sessions, interrupts or buffer bytes.
public struct ArmStatisticalProfilingInterruptRoute: Equatable, Sendable {
  public let binding: ArmPerformanceInterruptBinding

  /// Admit a binding only when it really is the statistical-profiling source.
  /// A PMU overflow binding has different source ownership and priority and
  /// is refused rather than routed to SPE registers.
  @_semantics("tarwin.context.any")
  public init?(binding: ArmPerformanceInterruptBinding) {
    guard binding.kind == .statisticalProfilingBuffer else { return nil }
    self.binding = binding
  }

  /// Admit firmware's profiling PPI, claim its scarce private identifier and
  /// construct the route. The caller retains ownership of `allocation` and of
  /// the claim's lifetime; a duplicate claim leaves the allocation unchanged
  /// and produces no route.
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
        kind: .statisticalProfilingBuffer,
        firmware: interrupt,
        redistributorTyper: redistributorTyper,
        prioritySpace: prioritySpace,
        pseudoNMIPolicy: policy),
      allocation.claim(interrupt.interruptID),
      let route = ArmStatisticalProfilingInterruptRoute(binding: binding)
    else { return nil }
    self = route
  }

  @_semantics("tarwin.context.any")
  public func owns(interruptID: UInt32) -> Bool {
    binding.line.interruptID == interruptID
  }

  /// Cold-install the PPI masked before any profiling session is armed. The
  /// exact controller sequence is owned by `ArmGICPrivateLine.installMasked`.
  @_semantics("tarwin.context.any")
  public func installMasked<G: ArmGICPrivateInterruptMachine>(
    interruptMachine: inout G, registerWritePolls: UInt32
  ) -> Bool {
    binding.line.installMasked(machine: &interruptMachine, registerWritePolls: registerWritePolls)
  }

  /// Arm the session first and publish the PPI second. If publication fails
  /// the source is stopped again: a profiling buffer may never run when its
  /// interrupt delivery is not proved owned. The tiny window before delivery
  /// is enabled cannot lose a full-buffer event because the architectural
  /// source remains pending until PMBSR is serviced.
  @_semantics("tarwin.context.any")
  public func arm<M: ArmStatisticalProfilingMachine, G: ArmGICPrivateInterruptMachine>(
    session: inout ArmStatisticalProfilingSession,
    profilingMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmStatisticalProfilingInterruptArmResult {
    guard session.arm(&profilingMachine) else { return .profilingRefused }
    guard binding.line.complete(machine: &interruptMachine, registerWritePolls: registerWritePolls)
    else {
      let stopped = session.stop(&profilingMachine)
      return .interruptCompletionFailed(
        bytesWritten: stopped.bytesWritten,
        sampleCount: stopped.sampleCount,
        rawStatus: stopped.rawStatus)
    }
    return .armed
  }

  /// Begin service for a delivered interrupt. Masking precedes reading PMBSR
  /// so no further controller delivery can alias the composition's ownership
  /// of the event. PMBSR is deliberately left set; it is the source-side
  /// evidence that the returned bytes have not yet been consumed.
  @_semantics("tarwin.context.any")
  public func beginService<M: ArmStatisticalProfilingMachine, G: ArmGICPrivateInterruptMachine>(
    interruptID: UInt32,
    session: inout ArmStatisticalProfilingSession,
    profilingMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmStatisticalProfilingInterruptServiceStart {
    guard owns(interruptID: interruptID) else { return .foreignInterrupt }
    guard binding.line.mask(machine: &interruptMachine, registerWritePolls: registerWritePolls)
    else { return .maskFailed }
    guard let service = session.service(&profilingMachine) else { return .quiescent }
    return .service(service)
  }

  /// Complete a spurious or already-consumed delivery for which no profiling
  /// bytes were owned. False means the redistributor did not prove the line
  /// enabled again and the route cannot be considered serviceable.
  @_semantics("tarwin.context.any")
  public func finishQuiescentService<G: ArmGICPrivateInterruptMachine>(
    interruptMachine: inout G, registerWritePolls: UInt32
  ) -> Bool {
    binding.line.complete(machine: &interruptMachine, registerWritePolls: registerWritePolls)
  }

  /// Finish an owned buffer event after the composition has consumed or
  /// frozen its bytes. The rearm ordering is architectural: pointer and
  /// limit become sane, PMBSR is cleared and profiling restarts before the
  /// level-sensitive PPI is enabled again. If the line cannot be re-enabled,
  /// profiling is stopped so no producer continues without delivery.
  @_semantics("tarwin.context.any")
  public func finishService<M: ArmStatisticalProfilingMachine, G: ArmGICPrivateInterruptMachine>(
    offset: UInt64,
    session: inout ArmStatisticalProfilingSession,
    profilingMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmStatisticalProfilingInterruptServiceCompletion {
    guard session.rearm(offset: offset, machine: &profilingMachine) else { return .rearmRefused }
    guard binding.line.complete(machine: &interruptMachine, registerWritePolls: registerWritePolls)
    else {
      let stopped = session.stop(&profilingMachine)
      return .completionFailed(
        bytesWritten: stopped.bytesWritten,
        sampleCount: stopped.sampleCount,
        rawStatus: stopped.rawStatus)
    }
    return .completed
  }

  /// Tear down delivery before stopping the profiling source. Both halves
  /// are attempted even when the mask half fails; the exact independent
  /// outcomes remain visible to the composition.
  @_semantics("tarwin.context.any")
  public func stop<M: ArmStatisticalProfilingMachine, G: ArmGICPrivateInterruptMachine>(
    session: inout ArmStatisticalProfilingSession,
    profilingMachine: inout M,
    interruptMachine: inout G,
    registerWritePolls: UInt32
  ) -> ArmStatisticalProfilingInterruptStopResult {
    let masked = binding.line.mask(
      machine: &interruptMachine, registerWritePolls: registerWritePolls)
    let stopped = session.stop(&profilingMachine)
    return ArmStatisticalProfilingInterruptStopResult(
      lineMasked: masked,
      bytesWritten: stopped.bytesWritten,
      sampleCount: stopped.sampleCount,
      rawStatus: stopped.rawStatus)
  }
}
