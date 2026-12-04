import TarwinTime

/// The per-CPU architectural deadline comparator of section 17.2 rule 3.
/// Implementations program the generic timer, TSC-deadline or Sstc
/// `stimecmp` of the CPU the call runs on. All operations are one-shot:
/// a comparator that fired is no longer armed. `cancelDeadline` is
/// idempotent because interrupt entry and idle entry can race in a port.
public protocol DeepDeadlineTimerHardware {
  /// The architectural counter in the same epoch and frequency as
  /// `SystemClocks`, read on this CPU.
  @_semantics("tarwin.context.any")
  mutating func readCounter() -> UInt64
  /// Program the absolute counter value of the next deadline interrupt.
  /// False means the hardware did not take it; the caller must not treat
  /// the timer as armed.
  @_semantics("tarwin.context.any")
  mutating func programDeadline(_ counter: UInt64) -> Bool
  /// Stop the comparator if it is still armed.
  @_semantics("tarwin.context.any")
  mutating func cancelDeadline()
}

/// What one tickless replanning pass did.
public enum DeepTicklessUpdate: Equatable, Sendable {
  /// No concrete source needs the comparator. `cancelled` says hardware was
  /// disarmed. `uncertain` means a registered source could not prove its
  /// next instant: there is nothing concrete to program, but idle entry must
  /// not use the absence of a deadline as a long idle prediction.
  case idle(cancelled: Bool, uncertain: Bool)
  /// The earliest window has already closed. Drain now; the comparator is
  /// left disarmed so it cannot interrupt continuously around the batch.
  case fireNow
  /// The comparator is armed for this absolute counter value. `changed` is
  /// false when the existing program already was exactly that value.
  /// `uncertain` is the center's independent unproven-deadline state; the
  /// concrete deadline is still programmed exactly, while idle policy must
  /// treat the uncertain source as an immediate-prediction constraint.
  case armed(counter: UInt64, changed: Bool, uncertain: Bool)
  /// The next instant exists but cannot be represented in this counter
  /// epoch. This is a kernel-clock failure, never a reason to drop a timer.
  case unavailable(boot: UInt64)
  /// The clock rejected the counter sample (ordinarily because suspend
  /// publication is in progress).
  case clockUnreadable
  /// The comparator refused the required program. The previously armed
  /// value, if any, is still the state this CPU believes hardware has.
  case programmingRefused(counter: UInt64)
}

/// Tickless comparator state of one CPU. There is deliberately no periodic
/// tick state: when no deadline source is published the comparator is off,
/// whether the CPU is idle or running one thread.
public struct DeepTicklessCPU: Equatable, Sendable {
  private var programmedCounter: UInt64?

  @_semantics("tarwin.context.any")
  public init() {}

  /// The absolute comparator value this CPU believes is programmed.
  @_semantics("tarwin.context.any")
  public var programmed: UInt64? { programmedCounter }

  /// Comparator interrupt entry consumed the one-shot program. Call this
  /// before draining and before the next replanning pass; it does not touch
  /// hardware because the architecture's one-shot timer is already off.
  @_semantics("tarwin.context.any")
  public mutating func noteComparatorFired() {
    programmedCounter = nil
  }

  /// Suspend, CPU offline or another hardware-reset transition destroyed
  /// the comparator program without changing the deadlines themselves.
  /// The next replanning pass programs from the center's current windows.
  @_semantics("tarwin.context.any")
  public mutating func noteHardwareLost() {
    programmedCounter = nil
  }

  /// Disarm before a transition in which the comparator would be lost or
  /// its interrupt masked for an unbounded time. Returns whether hardware
  /// had a program to cancel.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func disarm<Hardware: DeepDeadlineTimerHardware>(
    hardware: inout Hardware
  ) -> Bool {
    let had = programmedCounter != nil
    if had { hardware.cancelDeadline() }
    programmedCounter = nil
    return had
  }

  /// Replan this CPU from the center's earliest closing windows.
  ///
  /// The sample order is counter, clock, center. The caller holds the
  /// per-CPU serialization that also governs publication, timer draining,
  /// interrupt entry and idle entry, so the plan cannot miss a publication
  /// that happens before the comparator is programmed. A remote publisher
  /// must interrupt or otherwise kick this CPU after changing its center.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func replan<Hardware: DeepDeadlineTimerHardware>(
    clock: SystemClocks, center: borrowing DeepDeadlineCenter,
    hardware: inout Hardware
  ) -> DeepTicklessUpdate {
    let counter = hardware.readCounter()
    guard let now = clock.read(counter: counter) else { return .clockUnreadable }
    let uncertain = center.hasUnavailable
    guard let next = center.next(at: now) else {
      let had = programmedCounter != nil
      if had { hardware.cancelDeadline() }
      programmedCounter = nil
      return .idle(cancelled: had, uncertain: uncertain)
    }

    if next.due {
      let had = programmedCounter != nil
      if had { hardware.cancelDeadline() }
      programmedCounter = nil
      return .fireNow
    }
    guard let compare = clock.compareValue(forBoot: next.boot, counter: counter) else {
      return .unavailable(boot: next.boot)
    }
    if compare <= counter {
      let had = programmedCounter != nil
      if had { hardware.cancelDeadline() }
      programmedCounter = nil
      return .fireNow
    }
    if programmedCounter == compare {
      return .armed(counter: compare, changed: false, uncertain: uncertain)
    }
    guard hardware.programDeadline(compare) else {
      return .programmingRefused(counter: compare)
    }
    programmedCounter = compare
    return .armed(counter: compare, changed: true, uncertain: uncertain)
  }
}

/// What a CPU-accounting checkpoint can prove about its next real-time
/// retest. `stopped` is the stopped-clock state of TS-058: no consumer is
/// executing, so the clock cannot advance and there must be no architectural
/// wake until a scheduling transition recomputes. `unavailable` is overflow
/// or missing/inconsistent evidence and must stay visible to the deadline
/// center rather than being dropped.
public enum DeepCPUAccountingCheckpointPlan: Equatable, Sendable {
  case atMonotonic(UInt64)
  case stopped
  case unavailable
}

/// Convert a ThreadCpu/ProcessCpu accounting checkpoint to the earliest
/// Monotonic instant at which the measured CPU clock could reach it.
/// ThreadCpu owners pass one consumer. ProcessCpu owners pass the number of
/// threads of the process currently executing, snapshotted in the same
/// serialized accounting scan as `consumedCPUTime`; the division rounds up
/// to the first representable instant as TS-056 requires. Preemption and
/// migration can only make the real crossing later because delivery retests
/// consumed CPU time, never this conservative real-time conversion.
@_semantics("tarwin.context.any")
public func deepCPUAccountingCheckpointPlan(
  checkpoint: UInt64, consumedCPUTime: UInt64, activeConsumers: UInt64, at now: SystemTime
) -> DeepCPUAccountingCheckpointPlan {
  if checkpoint <= consumedCPUTime { return .atMonotonic(now.monotonic) }
  guard activeConsumers != 0 else { return .stopped }
  let remaining = checkpoint - consumedCPUTime
  let quotient = remaining / activeConsumers
  let delta = quotient + (remaining % activeConsumers == 0 ? 0 : 1)
  guard delta <= .max - now.monotonic else { return .unavailable }
  return .atMonotonic(now.monotonic + delta)
}

/// The center publication a CPU-accounting owner makes from one checkpoint
/// conversion. This keeps the stopped-clock and unavailable-evidence cases
/// distinct all the way into tickless/idle composition.
@_semantics("tarwin.context.any")
public func deepCPUAccountingPublication(
  checkpoint: UInt64, consumedCPUTime: UInt64, activeConsumers: UInt64, at now: SystemTime
) -> DeepDeadlinePublication {
  switch deepCPUAccountingCheckpointPlan(
    checkpoint: checkpoint, consumedCPUTime: consumedCPUTime,
    activeConsumers: activeConsumers, at: now)
  {
  case .atMonotonic(let instant): return .windowEnd(instant)
  case .stopped: return .none
  case .unavailable: return .unavailable
  }
}
