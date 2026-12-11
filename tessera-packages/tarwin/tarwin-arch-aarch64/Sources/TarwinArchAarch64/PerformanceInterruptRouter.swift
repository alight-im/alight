/// CPU-local routing of the shared aarch64 PMU overflow interrupt into the
/// sampling counters registered on that CPU (Tarwin sections 18.2 and 28.3).
///
/// AArch64 has one architectural performance-overflow signal per CPU while
/// PMOVSCLR has one ownership bit per counter. The GIC INTID therefore cannot
/// attribute an event to a performance session. This router keeps the fixed
/// CPU-local general-counter registrations plus the one architected
/// cycle-counter registration, examines the architectural overflow bitmap
/// once and services exactly the registered counters whose bits are pending.
/// It does not own the performance-session object, migration policy or sample
/// serialization; those remain composition responsibilities above the exact
/// architectural evidence produced here. Bit thirty-one is PMCCNTR ownership
/// and is never confused with an indexed general counter.

/// Exact accounting of one shared PMU overflow service. Bits are architectural
/// counter bits, not compacted ordinals. `unownedOverflowBits` were pending
/// without a registered sampling session; `foreignSessionBits` had a
/// registration but failed that session's exact overflow/interrupt/counter/
/// event ownership proof. Both are foreign evidence for this router, but the
/// distinction matters because the latter is corruption or teardown evidence.
public struct ArmPerformanceCounterOverflowServiceSummary: Equatable, Sendable {
  public private(set) var pendingBits: UInt64 = 0
  public private(set) var unownedOverflowBits: UInt64 = 0
  public private(set) var foreignSessionBits: UInt64 = 0
  public private(set) var restartedBits: UInt64 = 0
  public private(set) var restartFailedBits: UInt64 = 0
  /// Samples for which frame-chain evidence was produced and accepted by the
  /// composition's sink.
  public private(set) var acceptedSampleBits: UInt64 = 0
  /// Samples whose counter ownership was proved but whose bounded evidence
  /// could not be captured or whose sink had no room. The counter was still
  /// restarted; this bit is loss evidence rather than a silent drop.
  public private(set) var lostSampleBits: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  mutating func begin(pending: UInt64, unowned: UInt64) {
    pendingBits = pending
    unownedOverflowBits = unowned
  }

  @_semantics("tarwin.context.any")
  mutating func markUnowned(_ bit: UInt64) { unownedOverflowBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markRestarted(_ bit: UInt64) { restartedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markRestartFailed(_ bit: UInt64) { restartFailedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markForeign(_ bit: UInt64) { foreignSessionBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markAcceptedSample(_ bit: UInt64) { acceptedSampleBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markLostSample(_ bit: UInt64) { lostSampleBits |= bit }

  /// Whether the whole pending bitmap was attributed to registered sessions.
  /// This does not mean every attribution restarted successfully.
  @_semantics("tarwin.context.any")
  public var noUnownedOverflow: Bool { unownedOverflowBits == 0 }
}

/// Removal evidence for one registered general counter. A running session
/// cannot be removed without first stopping its counter because dropping the
/// value would leave hardware counting under no owner.
public enum ArmPerformanceCounterRouterRemoval: Equatable, Sendable {
  case removed(ArmPerformanceCounterSession)
  case absent
  case running
}

/// Removal evidence for the architected cycle-counter registration.
public enum ArmPerformanceCycleCounterRouterRemoval: Equatable, Sendable {
  case removed(ArmPerformanceCycleCounterSession)
  case absent
  case running
}

/// A bounded consumer of sample evidence produced in interrupt context. The
/// implementation normally writes into the performance session's fixed ring
/// or frozen interrupt-time slot. Returning false is explicit loss evidence;
/// it must never block, allocate or fault.
public protocol ArmPerformanceCounterOverflowSampleSink {
  @_semantics("tarwin.context.any")
  mutating func consumeOverflowSample(_ sample: ArmPerformanceSampleEvidence) -> Bool
}

/// Fixed-capacity overflow router for one CPU. The architectural maximum is
/// thirty-one event counters, so every operation has a small fixed upper
/// bound independent of the number of performance-session objects in the
/// system. Sparse architectural counter indices are preserved; compaction
/// would make overflow bits refer to different counters.
public struct ArmPerformanceCounterOverflowRouter: Sendable {
  /// Number of indexed general event counters architecturally possible.
  public static let maximumCounters: UInt8 = 31
  /// PMCCNTR's bitmap index. It is outside the indexed event-counter array.
  public static let cycleCounterIndex = ArmPerformanceCycleCounterSession.counterIndex
  /// Bits zero through thirty are indexed event counters.
  public static let eventCounterMask = UInt64(0x7fff_ffff)
  /// Bits zero through thirty-one are the architectural PMU bitmap. Bit
  /// thirty-one is the separate architected cycle counter.
  public static let architecturalCounterMask = UInt64(0xffff_ffff)

  private var sessions = InlineArray<31, ArmPerformanceCounterSession?>(
    repeating: ArmPerformanceCounterSession?.none)
  private var cycleCounterSession: ArmPerformanceCycleCounterSession?
  /// Architectural registration bits. Bit thirty-one is set only by
  /// `installCycleCounter`; bits zero through thirty are indexed sessions.
  public private(set) var registeredCounters: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private func eventBit(for counterIndex: UInt8) -> UInt64? {
    guard counterIndex < Self.maximumCounters else { return nil }
    return UInt64(1) << counterIndex
  }

  @_semantics("tarwin.context.any")
  private func architecturalBit(for counterIndex: UInt8) -> UInt64? {
    guard counterIndex < 32 else { return nil }
    return UInt64(1) << counterIndex
  }

  /// Whether a counter currently has a CPU-local sampling registration.
  @_semantics("tarwin.context.any")
  public func contains(counterIndex: UInt8) -> Bool {
    guard let bit = architecturalBit(for: counterIndex) else { return false }
    return registeredCounters & bit != 0
  }

  /// A copy of one registered session for read-only composition decisions.
  /// Mutating the copy cannot program hardware; teardown and migration use
  /// `removeStopped` and a fresh install after the composition's CPU-local
  /// operation.
  @_semantics("tarwin.context.any")
  public func session(counterIndex: UInt8) -> ArmPerformanceCounterSession? {
    guard counterIndex < Self.maximumCounters, contains(counterIndex: counterIndex)
    else { return nil }
    return sessions[Int(counterIndex)]
  }

  /// A copy of the registered cycle-counter session for read-only composition
  /// decisions. Mutating the copy cannot program hardware; use the router's
  /// CPU-local methods for arm, read, stop and teardown.
  @_semantics("tarwin.context.any")
  public func cycleSession() -> ArmPerformanceCycleCounterSession? {
    cycleCounterSession
  }

  /// Register one not-yet-armed session whose counter produces owned overflow
  /// evidence. Sampling sessions always qualify; a narrow free-running
  /// counting session also qualifies because its half-modulus overflows fold
  /// the exact total. A sixty-four-bit counting session has no overflow owner
  /// and is refused. Installing transfers CPU-local mutation authority to the
  /// router: arming, reading and stopping go through the methods below so the
  /// stored ownership evidence cannot diverge from the hardware transition.
  /// Duplicate, running or out-of-range registration is false and leaves every
  /// existing registration intact.
  @_semantics("tarwin.context.any")
  public mutating func install(_ session: ArmPerformanceCounterSession) -> Bool {
    guard session.usesOverflowService,
      !session.running,
      let bit = eventBit(for: session.counterIndex),
      registeredCounters & bit == 0
    else { return false }
    sessions[Int(session.counterIndex)] = session
    registeredCounters |= bit
    return true
  }

  /// Register the CPU's one architected cycle-counter sampling session. This
  /// is separate from the general-counter allocator: there is exactly one
  /// PMCCNTR, so duplicate registration is contradictory ownership rather
  /// than scarce-resource exhaustion. Counting sessions have no overflow
  /// owner and are refused here just as they are for indexed counters.
  @_semantics("tarwin.context.any")
  public mutating func installCycleCounter(_ session: ArmPerformanceCycleCounterSession) -> Bool {
    guard session.mode.samplePeriod != nil,
      !session.running,
      cycleCounterSession == nil,
      registeredCounters & ArmPMU.cycleCounterBit == 0
    else { return false }
    cycleCounterSession = session
    registeredCounters |= ArmPMU.cycleCounterBit
    return true
  }

  /// Arm the registered architected cycle counter on this CPU.
  @_semantics("tarwin.context.any")
  public mutating func armCycleCounter<M: ArmPerformanceCycleCounterMachine>(
    machine: inout M
  ) -> Bool {
    guard var session = cycleCounterSession else { return false }
    let armed = session.arm(&machine)
    cycleCounterSession = session
    return armed
  }

  /// Read and widen the registered architected cycle counter through its
  /// owning session.
  @_semantics("tarwin.context.any")
  public mutating func readCycleCounter<M: ArmPerformanceCycleCounterMachine>(
    machine: inout M
  ) -> UInt64? {
    guard var session = cycleCounterSession else { return nil }
    let value = session.read(&machine)
    cycleCounterSession = session
    return value
  }

  /// Stop the registered architected cycle counter without discarding its
  /// registration.
  @_semantics("tarwin.context.any")
  public mutating func stopCycleCounter<M: ArmPerformanceCycleCounterMachine>(
    machine: inout M
  ) -> (verifiedTotal: UInt64?, rawCounter: UInt64)? {
    guard var session = cycleCounterSession else { return nil }
    let stopped = session.stop(&machine)
    cycleCounterSession = session
    return stopped
  }

  /// Remove the cycle-counter registration only after it has stopped. A
  /// running session is refusal evidence because removal would leave PMCCNTR
  /// and its overflow interrupt enabled without an owner.
  @_semantics("tarwin.context.any")
  public mutating func removeStoppedCycleCounter() -> ArmPerformanceCycleCounterRouterRemoval {
    guard let session = cycleCounterSession,
      registeredCounters & ArmPMU.cycleCounterBit != 0
    else { return .absent }
    guard !session.running else { return .running }
    cycleCounterSession = nil
    registeredCounters &= ~ArmPMU.cycleCounterBit
    return .removed(session)
  }

  /// Arm one registered counter on this CPU. The session copy is mutated only
  /// inside the router, including the cleanup state produced by a failed arm.
  @_semantics("tarwin.context.any")
  public mutating func arm<M: ArmPerformanceMonitorMachine>(
    counterIndex: UInt8,
    machine: inout M
  ) -> Bool {
    guard counterIndex < Self.maximumCounters,
      contains(counterIndex: counterIndex),
      var session = sessions[Int(counterIndex)]
    else { return false }
    let armed = session.arm(&machine)
    sessions[Int(counterIndex)] = session
    return armed
  }

  /// Read and widen one registered counter through its owning session.
  @_semantics("tarwin.context.any")
  public mutating func read<M: ArmPerformanceMonitorMachine>(
    counterIndex: UInt8,
    machine: inout M
  ) -> UInt64? {
    guard counterIndex < Self.maximumCounters,
      contains(counterIndex: counterIndex),
      var session = sessions[Int(counterIndex)]
    else { return nil }
    let value = session.read(&machine)
    sessions[Int(counterIndex)] = session
    return value
  }

  /// Stop one registered counter without discarding its registration. The
  /// exact stop evidence is retained by the composition that initiated the
  /// operation, while the router retains the now-stopped ownership value.
  @_semantics("tarwin.context.any")
  public mutating func stop<M: ArmPerformanceMonitorMachine>(
    counterIndex: UInt8,
    machine: inout M
  ) -> (verifiedTotal: UInt64?, rawCounter: UInt64)? {
    guard counterIndex < Self.maximumCounters,
      contains(counterIndex: counterIndex),
      var session = sessions[Int(counterIndex)]
    else { return nil }
    let stopped = session.stop(&machine)
    sessions[Int(counterIndex)] = session
    return stopped
  }

  /// Remove one stopped registration. A running session is exact refusal
  /// evidence because removing it would leave its counter and interrupt
  /// enabled without an owner.
  @_semantics("tarwin.context.any")
  public mutating func removeStopped(counterIndex: UInt8) -> ArmPerformanceCounterRouterRemoval {
    guard let bit = eventBit(for: counterIndex), registeredCounters & bit != 0,
      let session = sessions[Int(counterIndex)]
    else { return .absent }
    guard !session.running else { return .running }
    sessions[Int(counterIndex)] = nil
    registeredCounters &= ~bit
    return .removed(session)
  }

  /// Bits in `pendingOverflows` whose registered sessions produce sampling
  /// boundaries. A composition that cannot capture chain evidence must not
  /// use a counting-only service when this is nonzero: restarting such a
  /// counter without even attempting bounded chain capture would silently
  /// destroy the profiling evidence the overflow exists to produce. Counting
  /// sessions do not appear here because folding their exact total is complete
  /// overflow service. Bit thirty-one examines the architected cycle-counter
  /// registration rather than indexing the general-counter table.
  @_semantics("tarwin.context.any")
  public func samplingServiceRequiredBits(pendingOverflows: UInt64) -> UInt64 {
    var required: UInt64 = 0
    var scan = pendingOverflows & registeredCounters & Self.architecturalCounterMask
    while scan != 0 {
      let index = UInt8(scan.trailingZeroBitCount)
      let bit = UInt64(1) << index
      scan &= scan - 1
      if index == Self.cycleCounterIndex {
        if cycleCounterSession?.mode.samplePeriod != nil { required |= bit }
      } else if index < Self.maximumCounters,
        sessions[Int(index)]?.mode.samplePeriod != nil
      {
        required |= bit
      }
    }
    return required
  }

  /// Service the indexed general-counter half of the shared overflow
  /// interrupt without capturing call chains. The pending bitmap is sampled
  /// once so bits that arrive during service remain later hardware evidence
  /// rather than being consumed retrospectively by a counter whose first
  /// overflow is already being handled. Bit thirty-one is deliberately outside
  /// this form: use the cycle-counter form when PMCCNTR has an owner.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflows<M: ArmPerformanceMonitorMachine>(
    _ machine: inout M
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    let pending = machine.readOverflowStatus() & Self.eventCounterMask
    return serviceOverflows(pendingOverflows: pending, machine: &machine)
  }

  /// Service exactly one already-sampled general-counter overflow bitmap.
  /// The shared interrupt route uses this form after masking its PPI and
  /// reading PMOVSCLR once when the composition has no cycle-counter owner.
  /// Bits outside the indexed event-counter half are not consumed here.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflows<M: ArmPerformanceMonitorMachine>(
    pendingOverflows: UInt64,
    machine: inout M
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    var summary = ArmPerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Self.eventCounterMask
    summary.begin(
      pending: pending,
      unowned: pending & ~(registeredCounters & Self.eventCounterMask))
    serviceGeneralOverflows(
      pendingOverflows: pending, machine: &machine, summary: &summary)
    return summary
  }

  /// Service the complete architectural overflow bitmap, including PMCCNTR's
  /// bit thirty-one, without capturing call chains. This is the correct form
  /// whenever the CPU has a registered architected cycle-counter owner. The
  /// pending bitmap is sampled once and every owner attributes that same
  /// generation.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowsWithCycleCounter<
    M: ArmPerformanceCycleCounterMachine
  >(
    _ machine: inout M
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    let pending = machine.readOverflowStatus() & Self.architecturalCounterMask
    return serviceOverflowsWithCycleCounter(pendingOverflows: pending, machine: &machine)
  }

  /// Service one already-sampled complete architectural overflow bitmap,
  /// including PMCCNTR. Bits that arrive after the snapshot remain later
  /// hardware evidence rather than being folded into this generation.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowsWithCycleCounter<
    M: ArmPerformanceCycleCounterMachine
  >(
    pendingOverflows: UInt64,
    machine: inout M
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    var summary = ArmPerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Self.architecturalCounterMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    serviceCycleOverflow(
      pendingOverflows: pending, machine: &machine, summary: &summary)
    serviceGeneralOverflows(
      pendingOverflows: pending, machine: &machine, summary: &summary)
    return summary
  }

  @_semantics("tarwin.context.any")
  private mutating func serviceCycleOverflow<M: ArmPerformanceCycleCounterMachine>(
    pendingOverflows: UInt64,
    machine: inout M,
    summary: inout ArmPerformanceCounterOverflowServiceSummary
  ) {
    let bit = ArmPMU.cycleCounterBit
    guard pendingOverflows & bit != 0 else { return }
    guard var session = cycleCounterSession else {
      summary.markUnowned(bit)
      return
    }
    switch session.serviceOverflow(pendingOverflows: pendingOverflows, machine: &machine) {
    case .restarted:
      summary.markRestarted(bit)
    case .restartFailed:
      summary.markRestartFailed(bit)
    case .foreign:
      summary.markForeign(bit)
    }
    cycleCounterSession = session
  }

  @_semantics("tarwin.context.any")
  private mutating func serviceGeneralOverflows<M: ArmPerformanceMonitorMachine>(
    pendingOverflows: UInt64,
    machine: inout M,
    summary: inout ArmPerformanceCounterOverflowServiceSummary
  ) {
    var owned = pendingOverflows & registeredCounters & Self.eventCounterMask
    while owned != 0 {
      let index = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << index
      owned &= owned - 1
      guard var session = sessions[Int(index)] else {
        summary.markUnowned(bit)
        continue
      }
      switch session.serviceOverflow(pendingOverflows: pendingOverflows, machine: &machine) {
      case .restarted:
        summary.markRestarted(bit)
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(index)] = session
    }
  }

  /// Service the indexed general-counter half of the shared overflow
  /// interrupt and capture bounded frame-pointer chains for every counter
  /// whose ownership claim succeeds. Sink refusal is carried as loss evidence
  /// in the summary; the router does not allocate a variable-size batch on
  /// the interrupt stack.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamples<
    M: ArmPerformanceMonitorMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    let pending = machine.readOverflowStatus() & Self.eventCounterMask
    return serviceOverflowSamples(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
  }

  /// Capture general-counter samples for exactly one already-sampled overflow
  /// bitmap. Ownership is proved per counter before memory is touched and
  /// bits arriving later are not folded into this generation. Bit thirty-one
  /// requires the cycle-counter form below.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamples<
    M: ArmPerformanceMonitorMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    var summary = ArmPerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Self.eventCounterMask
    summary.begin(
      pending: pending,
      unowned: pending & ~(registeredCounters & Self.eventCounterMask))
    serviceGeneralOverflowSamples(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink,
      summary: &summary)
    return summary
  }

  /// Service the complete architectural overflow bitmap with frame-chain
  /// capture, including the architected cycle counter. PMCCNTR ownership is
  /// proved before its memory walk exactly as indexed-counter ownership is.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithCycleCounter<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    let pending = machine.readOverflowStatus() & Self.architecturalCounterMask
    return serviceOverflowSamplesWithCycleCounter(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink)
  }

  /// Capture samples for one already-sampled complete architectural bitmap,
  /// including bit thirty-one when PMCCNTR is registered.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithCycleCounter<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    var summary = ArmPerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Self.architecturalCounterMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    serviceCycleOverflowSample(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink,
      summary: &summary)
    serviceGeneralOverflowSamples(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      sink: &sink,
      summary: &summary)
    return summary
  }

  @_semantics("tarwin.context.any")
  private mutating func serviceCycleOverflowSample<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S,
    summary: inout ArmPerformanceCounterOverflowServiceSummary
  ) {
    let bit = ArmPMU.cycleCounterBit
    guard pendingOverflows & bit != 0 else { return }
    guard var session = cycleCounterSession else {
      summary.markUnowned(bit)
      return
    }
    let serviced = session.serviceOverflowSample(
      pendingOverflows: pendingOverflows,
      machine: &machine, frame: frame, walker: walker, memory: &memory)
    switch serviced.claim {
    case .restarted:
      summary.markRestarted(bit)
      if let sample = serviced.sample, sink.consumeOverflowSample(sample) {
        summary.markAcceptedSample(bit)
      } else {
        summary.markLostSample(bit)
      }
    case .restartFailed:
      summary.markRestartFailed(bit)
    case .foreign:
      summary.markForeign(bit)
    }
    cycleCounterSession = session
  }

  @_semantics("tarwin.context.any")
  private mutating func serviceGeneralOverflowSamples<
    M: ArmPerformanceMonitorMachine,
    C: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    sink: inout S,
    summary: inout ArmPerformanceCounterOverflowServiceSummary
  ) {
    var owned = pendingOverflows & registeredCounters & Self.eventCounterMask
    while owned != 0 {
      let index = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << index
      owned &= owned - 1
      guard var session = sessions[Int(index)] else {
        summary.markUnowned(bit)
        continue
      }
      let serviced = session.serviceOverflowSample(
        pendingOverflows: pendingOverflows,
        machine: &machine, frame: frame, walker: walker, memory: &memory)
      switch serviced.claim {
      case .restarted:
        summary.markRestarted(bit)
        if session.mode.samplePeriod == nil {
          // A narrow counting overflow folds the total; it is not sample loss.
        } else if let sample = serviced.sample, sink.consumeOverflowSample(sample) {
          summary.markAcceptedSample(bit)
        } else {
          summary.markLostSample(bit)
        }
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(index)] = session
    }
  }

  /// Service the indexed general-counter half of the shared overflow
  /// interrupt with guarded-control corroboration. Ownership is proved before
  /// either memory authority is touched; sink refusal is explicit loss.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithGuardedControl<
    M: ArmPerformanceMonitorMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    let pending = machine.readOverflowStatus() & Self.eventCounterMask
    return serviceOverflowSamplesWithGuardedControl(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink)
  }

  /// Capture ordinary and guarded-control evidence for one already-sampled
  /// general-counter bitmap. Bit thirty-one requires the complete
  /// cycle-counter form below.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithGuardedControl<
    M: ArmPerformanceMonitorMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    var summary = ArmPerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Self.eventCounterMask
    summary.begin(
      pending: pending,
      unowned: pending & ~(registeredCounters & Self.eventCounterMask))
    serviceGeneralOverflowSamplesWithGuardedControl(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink,
      summary: &summary)
    return summary
  }

  /// Service the complete architectural overflow bitmap with ordinary and
  /// guarded-control capture, including PMCCNTR. Snapshot sharing keeps
  /// watchdog, cycle-counter and indexed-counter ownership in one hardware
  /// generation while preserving ownership-before-memory ordering.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithCycleCounterAndGuardedControl<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    _ machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    let pending = machine.readOverflowStatus() & Self.architecturalCounterMask
    return serviceOverflowSamplesWithCycleCounterAndGuardedControl(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink)
  }

  /// Capture ordinary and guarded-control evidence for one already-sampled
  /// complete architectural bitmap, including bit thirty-one when PMCCNTR is
  /// registered.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithCycleCounterAndGuardedControl<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G,
    sink: inout S
  ) -> ArmPerformanceCounterOverflowServiceSummary {
    var summary = ArmPerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Self.architecturalCounterMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    serviceCycleOverflowSampleWithGuardedControl(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink,
      summary: &summary)
    serviceGeneralOverflowSamplesWithGuardedControl(
      pendingOverflows: pending,
      machine: &machine,
      frame: frame,
      walker: walker,
      memory: &memory,
      guardedWalker: guardedWalker,
      guardedMemory: &guardedMemory,
      sink: &sink,
      summary: &summary)
    return summary
  }

  @_semantics("tarwin.context.any")
  private mutating func serviceCycleOverflowSampleWithGuardedControl<
    M: ArmPerformanceCycleCounterMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G,
    sink: inout S,
    summary: inout ArmPerformanceCounterOverflowServiceSummary
  ) {
    let bit = ArmPMU.cycleCounterBit
    guard pendingOverflows & bit != 0 else { return }
    guard var session = cycleCounterSession else {
      summary.markUnowned(bit)
      return
    }
    let serviced = session.serviceOverflowSampleWithGuardedControl(
      pendingOverflows: pendingOverflows,
      machine: &machine, frame: frame, walker: walker, memory: &memory,
      guardedWalker: guardedWalker, guardedMemory: &guardedMemory)
    switch serviced.claim {
    case .restarted:
      summary.markRestarted(bit)
      if let sample = serviced.sample, sink.consumeOverflowSample(sample) {
        summary.markAcceptedSample(bit)
      } else {
        summary.markLostSample(bit)
      }
    case .restartFailed:
      summary.markRestartFailed(bit)
    case .foreign:
      summary.markForeign(bit)
    }
    cycleCounterSession = session
  }

  @_semantics("tarwin.context.any")
  private mutating func serviceGeneralOverflowSamplesWithGuardedControl<
    M: ArmPerformanceMonitorMachine,
    C: ArmCallChainMemory,
    G: ArmCallChainMemory,
    S: ArmPerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt64,
    machine: inout M,
    frame: borrowing ArmTrapFrame,
    walker: ArmFramePointerCallChainWalker,
    memory: inout C,
    guardedWalker: ArmGuardedControlCallChainWalker,
    guardedMemory: inout G,
    sink: inout S,
    summary: inout ArmPerformanceCounterOverflowServiceSummary
  ) {
    var owned = pendingOverflows & registeredCounters & Self.eventCounterMask
    while owned != 0 {
      let index = UInt8(owned.trailingZeroBitCount)
      let bit = UInt64(1) << index
      owned &= owned - 1
      guard var session = sessions[Int(index)] else {
        summary.markUnowned(bit)
        continue
      }
      let serviced = session.serviceOverflowSampleWithGuardedControl(
        pendingOverflows: pendingOverflows,
        machine: &machine, frame: frame, walker: walker, memory: &memory,
        guardedWalker: guardedWalker, guardedMemory: &guardedMemory)
      switch serviced.claim {
      case .restarted:
        summary.markRestarted(bit)
        if session.mode.samplePeriod == nil {
          // A narrow counting overflow folds the total; it is not sample loss.
        } else if let sample = serviced.sample, sink.consumeOverflowSample(sample) {
          summary.markAcceptedSample(bit)
        } else {
          summary.markLostSample(bit)
        }
      case .restartFailed:
        summary.markRestartFailed(bit)
      case .foreign:
        summary.markForeign(bit)
      }
      sessions[Int(index)] = session
    }
  }
}
