/// CPU-local demultiplexing and service of rv64 profiling-counter overflows.
///
/// Sscofpmf gives every hpmcounter a sticky bit in `scountovf` but gives the
/// hart only one local-counter-overflow interrupt. This router binds the two
/// shapes together for profiling counters registered on one hart. Service is
/// deliberately split at the architectural acknowledgement boundary: first
/// every owned counter in the one overflow snapshot is stopped, then the
/// interrupted context's bounded chains can be captured, then `sip.LCOFIP` is
/// cleared once, and only then are the stopped counters re-armed. That order
/// is the Sscofpmf ownership rule documented by `CounterOverflowRouting.swift`;
/// clearing the shared bit before every simultaneous counter has stopped can
/// erase evidence, while restarting before the acknowledge cannot reopen the
/// counter's overflow bit.
///
/// The router owns no session objects, target attribution, timestamps or
/// sample-ring transport. It produces fixed architectural evidence and exact
/// loss bits; the counter composition owns the performance session that
/// consumes them.

/// Exact accounting of profiling-counter overflow service on one hart. Bits
/// are architectural hpmcounter bits, not compacted ordinals.
public struct Rv64PerformanceCounterOverflowServiceSummary: Equatable, Sendable {
  /// Valid hpmcounter bits in the one input snapshot.
  public private(set) var pendingBits: UInt32 = 0
  /// Input bits with no registered profiling counter on this hart.
  public private(set) var unownedOverflowBits: UInt32 = 0
  /// Registered counters whose runtime state contradicted the overflow
  /// snapshot: not running, already awaiting restart, or not overflowed in
  /// the supplied bitmap. This is ownership corruption or teardown evidence.
  public private(set) var foreignCounterBits: UInt32 = 0
  /// Counters successfully stopped for this generation.
  public private(set) var stoppedBits: UInt32 = 0
  /// Counters whose SBI stop or subsequent architectural counter read failed.
  public private(set) var stopFailedBits: UInt32 = 0
  /// Counters restarted after the single shared acknowledge.
  public private(set) var restartedBits: UInt32 = 0
  /// Counters that could not be restarted after a successful stop.
  public private(set) var restartFailedBits: UInt32 = 0
  /// Stopped counters whose modular evidence was inconsistent with the
  /// overflow period. Their measurements are not exact sample evidence.
  public private(set) var inconsistentOverflowBits: UInt32 = 0
  /// Samples produced and accepted by the composition sink.
  public private(set) var acceptedSampleBits: UInt32 = 0
  /// Samples whose counter ownership was proved but whose bounded chain
  /// evidence was absent or whose sink had no room.
  public private(set) var lostSampleBits: UInt32 = 0
  /// Sampling counters present in a bitmap handed to a counting-only service.
  /// They are left untouched because restarting them without even attempting
  /// chain capture would silently destroy profiling evidence.
  public private(set) var sampleCaptureRequiredBits: UInt32 = 0
  /// Whether this service cleared the shared `sip.LCOFIP` bit. It is true
  /// only after at least one registered counter was stopped in this
  /// generation; foreign evidence alone never receives an acknowledge.
  public private(set) var acknowledgedSharedInterrupt = false

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  mutating func begin(pending: UInt32, unowned: UInt32) {
    pendingBits = pending
    unownedOverflowBits = unowned
  }

  @_semantics("tarwin.context.any")
  mutating func markUnowned(_ bit: UInt32) { unownedOverflowBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markForeign(_ bit: UInt32) { foreignCounterBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markStopped(_ bit: UInt32) { stoppedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markStopFailed(_ bit: UInt32) { stopFailedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markRestarted(_ bit: UInt32) { restartedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markRestartFailed(_ bit: UInt32) { restartFailedBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markInconsistent(_ bit: UInt32) { inconsistentOverflowBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markAcceptedSample(_ bit: UInt32) { acceptedSampleBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markLostSample(_ bit: UInt32) { lostSampleBits |= bit }

  @_semantics("tarwin.context.any")
  mutating func markSampleCaptureRequired(_ bits: UInt32) {
    sampleCaptureRequiredBits |= bits
  }

  @_semantics("tarwin.context.any")
  mutating func markAcknowledged() { acknowledgedSharedInterrupt = true }
}

/// Token joining the stop and acknowledge/restart halves of one overflow
/// generation. It carries no counter values and cannot restart anything by
/// itself; the router's registered counter state is the ownership evidence.
/// Composition obtains the token from `stopOverflows`, captures the
/// interrupted context's chains while every implicated counter is stopped,
/// and passes the same token to one finish operation.
public struct Rv64PerformanceCounterOverflowStopBatch: Equatable, Sendable {
  public internal(set) var summary: Rv64PerformanceCounterOverflowServiceSummary
  var acknowledged = false
  var finished = false

  @_semantics("tarwin.context.any")
  init(summary: Rv64PerformanceCounterOverflowServiceSummary) {
    self.summary = summary
  }
}

/// Removal evidence for one registered profiling counter. A running counter
/// cannot be removed because its hardware would continue under no owner.
public enum Rv64PerformanceCounterRouterRemoval: Equatable, Sendable {
  case removed(Rv64ProfiledCounter)
  case absent
  case running
}

/// A bounded consumer of rv64 sample evidence produced in interrupt context.
/// Implementations normally write into the performance session's fixed ring
/// or frozen interrupt-time slot. Returning false is explicit loss evidence;
/// the implementation must never allocate, block or fault.
public protocol Rv64PerformanceCounterOverflowSampleSink {
  @_semantics("tarwin.context.any")
  mutating func consumeOverflowSample(_ sample: RvPerformanceSampleEvidence) -> Bool
}

/// Fixed-capacity overflow router for one rv64 hart. The architectural
/// namespace is hpmcounter3...31, so the table is fixed size independent of
/// the number of performance sessions in the system. Sparse hpmcounter
/// numbers are preserved; compaction would make overflow bits refer to
/// different counters.
@safe public struct Rv64PerformanceCounterOverflowRouter: Sendable {
  /// Slots zero...31 are kept so the scountovf bit number is the table index.
  /// Slots zero...2 can never be installed because they are not overflow-
  /// capable programmable hpmcounters.
  private var counters = InlineArray<32, Rv64ProfiledCounter?>(
    repeating: Rv64ProfiledCounter?.none)
  /// Architectural registration bits in the scountovf namespace.
  public private(set) var registeredCounters: UInt32 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  private func bit(for hpmIndex: UInt8) -> UInt32? {
    Rv64CounterOverflowBits.bit(ofHpm: hpmIndex)
  }

  /// Whether an hpmcounter currently has a CPU-local overflow registration.
  @_semantics("tarwin.context.any")
  public func contains(hpmIndex: UInt8) -> Bool {
    guard let bit = bit(for: hpmIndex) else { return false }
    return registeredCounters & bit != 0
  }

  /// A copy of one registered counter for read-only composition decisions.
  /// Mutating the copy cannot program hardware; use the router's CPU-local
  /// methods for start, accounting, pause, release and overflow service.
  @_semantics("tarwin.context.any")
  public func counter(hpmIndex: UInt8) -> Rv64ProfiledCounter? {
    guard hpmIndex < 32, contains(hpmIndex: hpmIndex) else { return nil }
    return counters[Int(hpmIndex)]
  }

  /// Register one not-yet-started profiled counter whose overflow this hart
  /// can service. Sampling counters always qualify. A counting-only counter
  /// qualifies when it is narrower than sixty-four bits because its overflow
  /// checkpoints are required to fold the exact total; a sixty-four-bit
  /// counting-only counter has no overflow owner and is refused. Duplicate,
  /// running, overflow-stopped or architecturally invalid registration is
  /// false and leaves every existing registration intact.
  @_semantics("tarwin.context.any")
  public mutating func install(_ counter: Rv64ProfiledCounter) -> Bool {
    let hpm = counter.program.counter.hpmIndex
    guard counter.program.samplesOverflow || counter.program.counter.width < 64,
      !counter.running, !counter.awaitingOverflowRestart,
      let bit = bit(for: hpm), registeredCounters & bit == 0
    else { return false }
    counters[Int(hpm)] = counter
    registeredCounters |= bit
    return true
  }

  /// Start one registered counter on this hart.
  @_semantics("tarwin.context.any")
  public mutating func start<M: Rv64PerformanceCounterMachine>(
    hpmIndex: UInt8, machine: inout M
  ) -> Bool {
    guard hpmIndex < 32, contains(hpmIndex: hpmIndex),
      var counter = counters[Int(hpmIndex)]
    else { return false }
    let started = counter.start(&machine)
    counters[Int(hpmIndex)] = counter
    return started
  }

  /// Read and widen one registered counter through its owning state.
  @_semantics("tarwin.context.any")
  public mutating func read<M: Rv64PerformanceCounterMachine>(
    hpmIndex: UInt8, machine: inout M
  ) -> UInt64? {
    guard hpmIndex < 32, contains(hpmIndex: hpmIndex),
      var counter = counters[Int(hpmIndex)]
    else { return nil }
    let value = counter.read(&machine)
    counters[Int(hpmIndex)] = counter
    return value
  }

  /// Pause one registered counter for a context switch without discarding
  /// its registration.
  @_semantics("tarwin.context.any")
  public mutating func pause<M: Rv64PerformanceCounterMachine>(
    hpmIndex: UInt8, machine: inout M
  ) -> UInt64? {
    guard hpmIndex < 32, contains(hpmIndex: hpmIndex),
      var counter = counters[Int(hpmIndex)]
    else { return nil }
    let value = counter.pause(&machine)
    counters[Int(hpmIndex)] = counter
    return value
  }

  /// Resume one paused registered counter.
  @_semantics("tarwin.context.any")
  public mutating func resume<M: Rv64PerformanceCounterMachine>(
    hpmIndex: UInt8, machine: inout M
  ) -> Bool {
    guard hpmIndex < 32, contains(hpmIndex: hpmIndex),
      var counter = counters[Int(hpmIndex)]
    else { return false }
    let resumed = counter.resume(&machine)
    counters[Int(hpmIndex)] = counter
    return resumed
  }

  /// Release one registration's counter and profiling ownership. On success
  /// the registration is removed atomically with the ownership release. On
  /// failure the registration remains installed so the hardware cannot be
  /// dropped while it may still be counting.
  @_semantics("tarwin.context.any")
  public mutating func release<M: Rv64PerformanceCounterMachine>(
    hpmIndex: UInt8,
    machine: inout M,
    ownership: inout Rv64CounterOverflowOwnership
  ) -> Bool {
    guard hpmIndex < 32, contains(hpmIndex: hpmIndex),
      var counter = counters[Int(hpmIndex)]
    else { return false }
    guard counter.release(&machine, ownership: &ownership) else {
      counters[Int(hpmIndex)] = counter
      return false
    }
    counters[Int(hpmIndex)] = nil
    if let bit = bit(for: hpmIndex) { registeredCounters &= ~bit }
    return true
  }

  /// Remove one stopped registration without releasing ownership. This is
  /// teardown evidence for compositions that returned the ownership token
  /// separately. A running counter is exact refusal evidence.
  @_semantics("tarwin.context.any")
  public mutating func removeStopped(
    hpmIndex: UInt8
  ) -> Rv64PerformanceCounterRouterRemoval {
    guard hpmIndex < 32, let bit = bit(for: hpmIndex),
      registeredCounters & bit != 0, let counter = counters[Int(hpmIndex)]
    else { return .absent }
    guard !counter.running else { return .running }
    counters[Int(hpmIndex)] = nil
    registeredCounters &= ~bit
    return .removed(counter)
  }

  /// Bits in `pendingOverflows` whose registered counters produce sampling
  /// boundaries. A composition that cannot capture chain evidence must not
  /// use a counting-only service when this is nonzero.
  @_semantics("tarwin.context.any")
  public func samplingServiceRequiredBits(pendingOverflows: UInt32) -> UInt32 {
    var required: UInt32 = 0
    var scan = pendingOverflows & registeredCounters
      & Rv64CounterOverflowBits.validHpmMask
    while scan != 0 {
      let hpm = UInt8(scan.trailingZeroBitCount)
      let bit = UInt32(1) << hpm
      scan &= scan - 1
      if counters[Int(hpm)]?.program.samplesOverflow == true { required |= bit }
    }
    return required
  }

  /// Stop every registered counter in one validated overflow snapshot. This
  /// is phase one of the architectural service. It performs no shared
  /// acknowledge and starts nothing. The returned batch is the only way to
  /// finish the generation, so composition can capture interrupted-context
  /// chains while the counters are stopped and still perform the required
  /// single acknowledge before re-arming them.
  @_semantics("tarwin.context.any")
  public mutating func stopOverflows<M: Rv64PerformanceCounterMachine>(
    pendingOverflows: UInt32,
    machine: inout M
  ) -> Rv64PerformanceCounterOverflowStopBatch {
    var summary = Rv64PerformanceCounterOverflowServiceSummary()
    let pending = pendingOverflows & Rv64CounterOverflowBits.validHpmMask
    summary.begin(pending: pending, unowned: pending & ~registeredCounters)
    var owned = pending & registeredCounters
    while owned != 0 {
      let hpm = UInt8(owned.trailingZeroBitCount)
      let bit = UInt32(1) << hpm
      owned &= owned - 1
      guard var counter = counters[Int(hpm)] else {
        summary.markUnowned(bit)
        continue
      }
      switch counter.stopForOverflow(pendingOverflows: pending, &machine) {
      case .stopped(let account):
        summary.markStopped(bit)
        if account.inconsistent { summary.markInconsistent(bit) }
      case .notRunning, .notOverflowing:
        summary.markForeign(bit)
      case .stopFailed(_), .counterUnreadable:
        summary.markStopFailed(bit)
      }
      counters[Int(hpm)] = counter
    }
    return Rv64PerformanceCounterOverflowStopBatch(summary: summary)
  }

  /// Finish one stopped overflow generation. When at least one registered
  /// counter stopped, this clears the shared pending bit exactly once before
  /// restarting any counter. Sample evidence is consumed after that
  /// acknowledge and before the re-arm pass; the chain values must have been
  /// captured from the interrupted trap frame while the counters were
  /// stopped. Nil frame evidence is explicit loss for every stopped sampling
  /// counter, never a fabricated partial chain.
  @_semantics("tarwin.context.any")
  public mutating func finishOverflowSamples<
    M: Rv64PerformanceCounterMachine,
    S: Rv64PerformanceCounterOverflowSampleSink
  >(
    batch: inout Rv64PerformanceCounterOverflowStopBatch,
    machine: inout M,
    frameCallChain: RvFramePointerCallChain?,
    shadowCallChain: RvShadowCallChain?,
    sink: inout S
  ) -> Rv64PerformanceCounterOverflowServiceSummary {
    if batch.finished { return batch.summary }
    batch.finished = true

    let stopped = batch.summary.stoppedBits
    if stopped != 0, !batch.acknowledged {
      machine.clearCounterOverflowPending()
      batch.acknowledged = true
      batch.summary.markAcknowledged()
    }

    var sampleScan = stopped
    while sampleScan != 0 {
      let hpm = UInt8(sampleScan.trailingZeroBitCount)
      let bit = UInt32(1) << hpm
      sampleScan &= sampleScan - 1
      guard let counter = counters[Int(hpm)], counter.program.samplesOverflow
      else { continue }
      guard !counter.stoppedOverflowInconsistent,
        counter.stoppedOverflowPeriods != 0,
        let frameCallChain
      else {
        batch.summary.markLostSample(bit)
        continue
      }
      let sample = RvPerformanceSampleEvidence(
        hpmIndex: hpm,
        event: counter.program.event,
        privilege: counter.program.privilege,
        sampleOrdinal: counter.completedSamples,
        frameCallChain: frameCallChain,
        shadowCallChain: shadowCallChain)
      if sink.consumeOverflowSample(sample) {
        batch.summary.markAcceptedSample(bit)
      } else {
        batch.summary.markLostSample(bit)
      }
    }

    var restartScan = stopped
    while restartScan != 0 {
      let hpm = UInt8(restartScan.trailingZeroBitCount)
      let bit = UInt32(1) << hpm
      restartScan &= restartScan - 1
      guard var counter = counters[Int(hpm)] else {
        batch.summary.markRestartFailed(bit)
        continue
      }
      if counter.restartAfterOverflow(&machine) {
        batch.summary.markRestarted(bit)
      } else {
        batch.summary.markRestartFailed(bit)
      }
      counters[Int(hpm)] = counter
    }
    return batch.summary
  }

  /// Stop, acknowledge and restart counting-only counters in one snapshot.
  /// If any pending registered counter is a sampling counter this method
  /// consumes nothing and reports `sampleCaptureRequiredBits`; use the sample
  /// service forms so interrupt-context chain capture is at least attempted.
  @_semantics("tarwin.context.any")
  public mutating func serviceCountingOverflows<M: Rv64PerformanceCounterMachine>(
    pendingOverflows: UInt32,
    machine: inout M
  ) -> Rv64PerformanceCounterOverflowServiceSummary {
    let sampling = samplingServiceRequiredBits(pendingOverflows: pendingOverflows)
    guard sampling == 0 else {
      var summary = Rv64PerformanceCounterOverflowServiceSummary()
      let pending = pendingOverflows & Rv64CounterOverflowBits.validHpmMask
      summary.begin(pending: pending, unowned: pending & ~registeredCounters)
      summary.markSampleCaptureRequired(sampling)
      return summary
    }
    var batch = stopOverflows(pendingOverflows: pendingOverflows, machine: &machine)
    var sink = Rv64DiscardingOverflowSampleSink()
    return finishOverflowSamples(
      batch: &batch,
      machine: &machine,
      frameCallChain: nil,
      shadowCallChain: nil,
      sink: &sink)
  }

  /// Service one snapshot with frame-pointer capture. The counter stop phase
  /// runs before the chain is captured, so counting a kernel-mode sampler
  /// does not charge the capture itself to the period being stopped. The
  /// shared acknowledge still happens before any counter is re-armed.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamples<
    M: Rv64PerformanceCounterMachine,
    C: RvCallChainMemory,
    S: Rv64PerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt32,
    machine: inout M,
    frame: borrowing Rv64TrapFrame,
    frameWalker: RvFramePointerCallChainWalker,
    frameMemory: inout C,
    sink: inout S
  ) -> Rv64PerformanceCounterOverflowServiceSummary {
    var batch = stopOverflows(pendingOverflows: pendingOverflows, machine: &machine)
    let chain = frame.captureFramePointerCallChain(walker: frameWalker, memory: &frameMemory)
    return finishOverflowSamples(
      batch: &batch,
      machine: &machine,
      frameCallChain: chain,
      shadowCallChain: nil,
      sink: &sink)
  }

  /// Service one snapshot with frame-pointer and shadow-stack capture. Both
  /// chains are captured after the same stopped-counter phase. A nil shadow
  /// chain means absent frame SSP authority or walker mismatch; it does not
  /// invalidate the frame chain.
  @_semantics("tarwin.context.any")
  public mutating func serviceOverflowSamplesWithShadow<
    M: Rv64PerformanceCounterMachine,
    C: RvCallChainMemory,
    H: RvCallChainMemory,
    S: Rv64PerformanceCounterOverflowSampleSink
  >(
    pendingOverflows: UInt32,
    machine: inout M,
    frame: borrowing Rv64TrapFrame,
    frameWalker: RvFramePointerCallChainWalker,
    frameMemory: inout C,
    shadowWalker: RvShadowCallChainWalker,
    shadowMemory: inout H,
    sink: inout S
  ) -> Rv64PerformanceCounterOverflowServiceSummary {
    var batch = stopOverflows(pendingOverflows: pendingOverflows, machine: &machine)
    let chain = frame.captureFramePointerCallChain(walker: frameWalker, memory: &frameMemory)
    let shadow = frame.captureShadowCallChain(walker: shadowWalker, memory: &shadowMemory)
    return finishOverflowSamples(
      batch: &batch,
      machine: &machine,
      frameCallChain: chain,
      shadowCallChain: shadow,
      sink: &sink)
  }
}

/// Sink used when a service generation contains only counting checkpoints.
/// It is never invoked for those counters; the type exists so the counting
/// path can use the same acknowledge/restart finish operation without a
/// parallel implementation.
private struct Rv64DiscardingOverflowSampleSink: Rv64PerformanceCounterOverflowSampleSink {
  @_semantics("tarwin.context.any")
  mutating func consumeOverflowSample(_ sample: RvPerformanceSampleEvidence) -> Bool {
    false
  }
}

// MARK: - Shared local-counter-overflow interrupt service

/// Exact outcome data for one routed rv64 local-counter-overflow interrupt.
/// The attribution is always the one `sip`/`scountovf` snapshot read before
/// any owner acknowledged or restarted its counter.
public struct Rv64CounterOverflowInterruptSummary: Equatable, Sendable {
  public let attribution: Rv64CounterOverflowAttribution
  /// Nil when the snapshot had no watchdog bit. Otherwise it is the exact
  /// claim result; `.anotherOverflow` here is contradictory ownership
  /// evidence because attribution already proved the bit pending.
  public let hardLockupClaim: Rv64HardLockupClaim?
  /// Whether attribution named a watchdog counter but no watchdog object was
  /// supplied to claim it.
  public let missingHardLockupOwner: Bool
  public let counterSummary: Rv64PerformanceCounterOverflowServiceSummary
  /// Instruction-meter and unowned implemented-counter bits in the original
  /// snapshot. They are never consumed as profiling evidence.
  public let machineEvidenceBits: UInt32

  @_semantics("tarwin.context.any")
  public init(
    attribution: Rv64CounterOverflowAttribution,
    hardLockupClaim: Rv64HardLockupClaim?,
    missingHardLockupOwner: Bool,
    counterSummary: Rv64PerformanceCounterOverflowServiceSummary,
    machineEvidenceBits: UInt32
  ) {
    self.attribution = attribution
    self.hardLockupClaim = hardLockupClaim
    self.missingHardLockupOwner = missingHardLockupOwner
    self.counterSummary = counterSummary
    self.machineEvidenceBits = machineEvidenceBits
  }

  /// Whether valid evidence remains that the routed owners could not consume
  /// exactly. Composition uses this for machine diagnosis; unlike the x64
  /// local APIC there is no per-source performance mask to close here.
  @_semantics("tarwin.context.any")
  public var hasForeignOrFailedEvidence: Bool {
    machineEvidenceBits != 0
      || missingHardLockupOwner
      || hardLockupClaim == .anotherOverflow
      || hardLockupClaim == .heartbeatWithoutRestart
      || counterSummary.unownedOverflowBits != 0
      || counterSummary.foreignCounterBits != 0
      || counterSummary.stopFailedBits != 0
      || counterSummary.restartFailedBits != 0
      || counterSummary.inconsistentOverflowBits != 0
  }
}

/// Result of one fully classified and serviced rv64 counter-overflow trap.
public enum Rv64CounterOverflowInterruptResult: Equatable, Sendable {
  /// `scountovf` carried bits outside hpmcounter3...31. Nothing was consumed.
  case malformedOverflowWord(UInt64)
  /// The shared interrupt bit was not pending. Sticky counter bits remain in
  /// the associated attribution but are not a new interrupt generation.
  case quiescent(Rv64CounterOverflowAttribution)
  /// The interrupt was pending without well-formed counter evidence.
  case spurious
  /// Pending evidence exists only in instruction-meter or foreign bits. No
  /// profiling or watchdog owner was invoked.
  case machineFault(Rv64CounterOverflowAttribution)
  /// Every consumable owned bit was serviced and no foreign or failed
  /// evidence remains.
  case completed(Rv64CounterOverflowInterruptSummary)
  /// Owned service ran as far as exact ownership allowed, but foreign,
  /// contradictory, inconsistent or failed evidence remains for diagnosis.
  case foreignSource(Rv64CounterOverflowInterruptSummary)
}

extension Rv64PerformanceCounterOverflowRouter {
  /// Fully route one local-counter-overflow interrupt with frame-pointer
  /// sampling evidence. `machine` is read once for `sip` and once for
  /// `scountovf` before either the watchdog or profiling owner is invoked.
  /// Watchdog evidence is claimed first with that snapshot retained, exactly
  /// as `rv64CounterOverflowRoute` requires; profiling counters in the same
  /// snapshot are then stopped, the interrupted frame chain is captured, the
  /// shared pending bit is acknowledged once and the counters are re-armed.
  @_semantics("tarwin.context.any")
  public mutating func serviceInterruptSamples<
    M: Rv64PerformanceCounterMachine,
    C: RvCallChainMemory,
    S: Rv64PerformanceCounterOverflowSampleSink
  >(
    ownership: Rv64CounterOverflowOwnership,
    hardLockup: Rv64HardLockupSource?,
    machine: inout M,
    frame: borrowing Rv64TrapFrame,
    frameWalker: RvFramePointerCallChainWalker,
    frameMemory: inout C,
    sink: inout S
  ) -> Rv64CounterOverflowInterruptResult {
    let pendingWord = machine.readInterruptPending()
    let overflowWord = machine.readSCounterOverflow()
    switch rv64CounterOverflowRoute(
      interruptPendingWord: pendingWord,
      counterOverflowWord: overflowWord,
      ownership: ownership)
    {
    case .malformedOverflowWord(let raw):
      return .malformedOverflowWord(raw)
    case .quiescent(let attribution):
      return .quiescent(attribution)
    case .spurious:
      return .spurious
    case .machineFault(let attribution):
      return .machineFault(attribution)
    case .profiling(let attribution):
      var batch = stopOverflows(
        pendingOverflows: attribution.profilingMask, machine: &machine)
      let chain = frame.captureFramePointerCallChain(
        walker: frameWalker, memory: &frameMemory)
      let counterSummary = finishOverflowSamples(
        batch: &batch,
        machine: &machine,
        frameCallChain: chain,
        shadowCallChain: nil,
        sink: &sink)
      let summary = Rv64CounterOverflowInterruptSummary(
        attribution: attribution,
        hardLockupClaim: nil,
        missingHardLockupOwner: false,
        counterSummary: counterSummary,
        machineEvidenceBits: attribution.instructionMeterMask | attribution.foreignMask)
      return summary.hasForeignOrFailedEvidence ? .foreignSource(summary) : .completed(summary)
    case .hardLockupFirst(let attribution):
      var claim: Rv64HardLockupClaim? = nil
      var missingOwner = false
      if let hardLockup {
        claim = hardLockup.claim(&machine)
      } else {
        missingOwner = true
      }
      var batch = stopOverflows(
        pendingOverflows: attribution.profilingMask, machine: &machine)
      let chain = frame.captureFramePointerCallChain(
        walker: frameWalker, memory: &frameMemory)
      let counterSummary = finishOverflowSamples(
        batch: &batch,
        machine: &machine,
        frameCallChain: chain,
        shadowCallChain: nil,
        sink: &sink)
      let summary = Rv64CounterOverflowInterruptSummary(
        attribution: attribution,
        hardLockupClaim: claim,
        missingHardLockupOwner: missingOwner,
        counterSummary: counterSummary,
        machineEvidenceBits: attribution.instructionMeterMask | attribution.foreignMask)
      return summary.hasForeignOrFailedEvidence ? .foreignSource(summary) : .completed(summary)
    }
  }

  /// Fully route one local-counter-overflow interrupt with frame-pointer and
  /// shadow-stack corroboration. Both chains are captured after every
  /// profiling counter in the one snapshot has stopped and before the single
  /// shared acknowledge or any re-arm.
  @_semantics("tarwin.context.any")
  public mutating func serviceInterruptSamplesWithShadow<
    M: Rv64PerformanceCounterMachine,
    C: RvCallChainMemory,
    H: RvCallChainMemory,
    S: Rv64PerformanceCounterOverflowSampleSink
  >(
    ownership: Rv64CounterOverflowOwnership,
    hardLockup: Rv64HardLockupSource?,
    machine: inout M,
    frame: borrowing Rv64TrapFrame,
    frameWalker: RvFramePointerCallChainWalker,
    frameMemory: inout C,
    shadowWalker: RvShadowCallChainWalker,
    shadowMemory: inout H,
    sink: inout S
  ) -> Rv64CounterOverflowInterruptResult {
    let pendingWord = machine.readInterruptPending()
    let overflowWord = machine.readSCounterOverflow()
    switch rv64CounterOverflowRoute(
      interruptPendingWord: pendingWord,
      counterOverflowWord: overflowWord,
      ownership: ownership)
    {
    case .malformedOverflowWord(let raw):
      return .malformedOverflowWord(raw)
    case .quiescent(let attribution):
      return .quiescent(attribution)
    case .spurious:
      return .spurious
    case .machineFault(let attribution):
      return .machineFault(attribution)
    case .profiling(let attribution):
      var batch = stopOverflows(
        pendingOverflows: attribution.profilingMask, machine: &machine)
      let chain = frame.captureFramePointerCallChain(
        walker: frameWalker, memory: &frameMemory)
      let shadow = frame.captureShadowCallChain(
        walker: shadowWalker, memory: &shadowMemory)
      let counterSummary = finishOverflowSamples(
        batch: &batch,
        machine: &machine,
        frameCallChain: chain,
        shadowCallChain: shadow,
        sink: &sink)
      let summary = Rv64CounterOverflowInterruptSummary(
        attribution: attribution,
        hardLockupClaim: nil,
        missingHardLockupOwner: false,
        counterSummary: counterSummary,
        machineEvidenceBits: attribution.instructionMeterMask | attribution.foreignMask)
      return summary.hasForeignOrFailedEvidence ? .foreignSource(summary) : .completed(summary)
    case .hardLockupFirst(let attribution):
      var claim: Rv64HardLockupClaim? = nil
      var missingOwner = false
      if let hardLockup {
        claim = hardLockup.claim(&machine)
      } else {
        missingOwner = true
      }
      var batch = stopOverflows(
        pendingOverflows: attribution.profilingMask, machine: &machine)
      let chain = frame.captureFramePointerCallChain(
        walker: frameWalker, memory: &frameMemory)
      let shadow = frame.captureShadowCallChain(
        walker: shadowWalker, memory: &shadowMemory)
      let counterSummary = finishOverflowSamples(
        batch: &batch,
        machine: &machine,
        frameCallChain: chain,
        shadowCallChain: shadow,
        sink: &sink)
      let summary = Rv64CounterOverflowInterruptSummary(
        attribution: attribution,
        hardLockupClaim: claim,
        missingHardLockupOwner: missingOwner,
        counterSummary: counterSummary,
        machineEvidenceBits: attribution.instructionMeterMask | attribution.foreignMask)
      return summary.hasForeignOrFailedEvidence ? .foreignSource(summary) : .completed(summary)
    }
  }
}
