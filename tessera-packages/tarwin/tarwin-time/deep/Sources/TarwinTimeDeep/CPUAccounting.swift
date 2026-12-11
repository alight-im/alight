import TarwinTime

/// The center publication for one ThreadCpu timer queue after a scheduler
/// accounting transition. `queue` must be the queue bound to the measured
/// thread and `consumedCPUTime` that same thread's consumed CPU nanoseconds.
/// An empty queue publishes no wake. A nonempty queue with missing or
/// mismatched accounting evidence publishes `unavailable`: dropping the
/// state would hide a live CPU-timer deadline from tickless and idle policy.
///
/// ThreadCpu has exactly one possible consumer, so no concurrency division
/// is needed beyond the TS-056 rounding performed by the shared conversion.
@_semantics("tarwin.context.any")
public func deepThreadCPUAccountingPublication(
  queue: borrowing OneShotTimers, consumedCPUTime: UInt64?, at now: SystemTime
) -> DeepDeadlinePublication {
  guard queue.count != 0 else { return .none }
  guard let consumedCPUTime else { return .unavailable }
  let sampled = now.withCPUTime(thread: consumedCPUTime)
  guard let checkpoint = queue.nextCPUAccountingCheckpoint(at: sampled) else {
    return .unavailable
  }
  return deepCPUAccountingPublication(
    checkpoint: checkpoint, consumedCPUTime: consumedCPUTime, activeConsumers: 1, at: now)
}

/// The center publication for one ProcessCpu timer queue after a scheduler
/// accounting transition. `sample` must come from `ProcessCPUTime.processAccounting`
/// under the same serialization that made the queue's mutation visible, so
/// the consumed time and active-consumer count cannot describe different
/// instants. The conversion divides by exactly the snapshotted consumer
/// count, rounded up; zero consumers means the process CPU clock is stopped
/// and no architectural wake exists until a scheduling transition republishes.
@_semantics("tarwin.context.any")
public func deepProcessCPUAccountingPublication(
  queue: borrowing OneShotTimers, sample: ProcessCPUAccountingSample?, at now: SystemTime
) -> DeepDeadlinePublication {
  guard queue.count != 0 else { return .none }
  guard let sample else { return .unavailable }
  let sampled = now.withCPUTime(process: sample.nanoseconds)
  guard let checkpoint = queue.nextCPUAccountingCheckpoint(at: sampled) else {
    return .unavailable
  }
  return deepCPUAccountingPublication(
    checkpoint: checkpoint, consumedCPUTime: sample.nanoseconds,
    activeConsumers: sample.activeConsumers, at: now)
}

/// Whether `source` is live Monotonic center registration evidence for
/// exactly `queue`. CPU-time projection is ownership evidence, not merely a
/// same-domain publication: comparing the registration token with the queue's
/// nonzero construction identity prevents another owner's registration from
/// carrying this queue's checkpoint. Tokens 1 and 2 remain the lane's own
/// queues and can never match a valid external queue under this test unless
/// the composition deliberately constructed it with one of those identities.
@_semantics("tarwin.context.any")
func deepCPUAccountingRegistrationMatches(
  lane: borrowing DeepTimerLane, source: DeepDeadlineKey, queue: borrowing OneShotTimers
) -> Bool {
  lane.deadlineSourceDomain(source) == .monotonic
    && lane.deadlineSourceToken(source) == queue.queueIdentity
}

/// Publish a ThreadCpu accounting transition directly into a lane's center.
/// The lane must already have a Monotonic registration whose token is the
/// queue's nonzero construction identity; CPU-time checkpoint conversions
/// produce Monotonic architectural retest instants, never Boot or wake-alarm
/// deadlines.
@_semantics("tarwin.context.any")
@discardableResult
public func deepPublishThreadCPUAccounting(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, consumedCPUTime: UInt64?, at now: SystemTime
) -> Bool {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue)
  else { return false }
  return lane.publishDeadlineSource(
    source,
    publication: deepThreadCPUAccountingPublication(
      queue: queue, consumedCPUTime: consumedCPUTime, at: now))
}

/// Publish a ProcessCpu accounting transition directly into a lane's center.
/// The registration must be Monotonic and carry the queue's nonzero
/// construction identity for the same reason as the ThreadCpu helper: the
/// conversion produces a real-time retest on the clock that advances exactly
/// while the CPU executes, and another owner's same-domain registration must
/// not carry it.
@_semantics("tarwin.context.any")
@discardableResult
public func deepPublishProcessCPUAccounting(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, sample: ProcessCPUAccountingSample?, at now: SystemTime
) -> Bool {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue)
  else { return false }
  return lane.publishDeadlineSource(
    source,
    publication: deepProcessCPUAccountingPublication(
      queue: queue, sample: sample, at: now))
}

/// Publish a ThreadCpu accounting transition and reprogram the owning CPU's
/// comparator in the one serialized operation. `now` and the consumed-CPU
/// measurement must come from the scheduler accounting snapshot whose
/// transition is being published; `clock` is the system clock of that same
/// counter epoch used only for comparator conversion. A wrong, reused or
/// identity-mismatched center key fails closed before either publication or
/// hardware state is touched. Empty and stopped-clock publications are still meaningful
/// mutations: they remove older concrete evidence and can therefore disarm
/// the comparator.
@_semantics("tarwin.context.any")
public func deepPublishThreadCPUAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, consumedCPUTime: UInt64?, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware
) -> DeepTimerReplanResult<Bool> {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  let replanned = lane.publishDeadlineSourceAndReplan(
    source,
    publication: deepThreadCPUAccountingPublication(
      queue: queue, consumedCPUTime: consumedCPUTime, at: now),
    clock: clock, hardware: &hardware)
  return DeepTimerReplanResult(mutation: replanned.mutation, comparator: replanned.comparator)
}

/// Publish a ProcessCpu accounting transition and reprogram the owning CPU's
/// comparator in the one serialized operation. The sample's consumed time
/// and active-consumer count stay together through conversion, exactly as
/// TS-058 requires; zero consumers publishes no architectural wake and the
/// replan removes any compare justified by the earlier running state.
@_semantics("tarwin.context.any")
public func deepPublishProcessCPUAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, sample: ProcessCPUAccountingSample?, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware
) -> DeepTimerReplanResult<Bool> {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepTimerReplanResult(mutation: false, comparator: nil)
  }
  let replanned = lane.publishDeadlineSourceAndReplan(
    source,
    publication: deepProcessCPUAccountingPublication(
      queue: queue, sample: sample, at: now),
    clock: clock, hardware: &hardware)
  return DeepTimerReplanResult(mutation: replanned.mutation, comparator: replanned.comparator)
}

/// Publish a ThreadCpu accounting transition from a CPU other than the lane
/// owner and produce exact owner-kick evidence before the serialized operation
/// ends. The checkpoint conversion is the same one the owner-local replan form
/// uses; only comparator programming is absent, because architectural timer
/// hardware remains exclusive to the owning CPU. Wrong, dead or
/// identity-mismatched center keys fail closed before publication and carry
/// no evidence.
@_semantics("tarwin.context.any")
public func deepPublishThreadCPUAccountingAndRemoteNeed(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, consumedCPUTime: UInt64?, at now: SystemTime,
  clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return lane.publishDeadlineSourceAndRemoteNeed(
    source,
    publication: deepThreadCPUAccountingPublication(
      queue: queue, consumedCPUTime: consumedCPUTime, at: now),
    clock: clock, counter: counter)
}

/// Publish a ProcessCpu accounting transition from a foreign CPU with the
/// consumed-time/active-consumer sample kept together through conversion and
/// serialized owner-kick evidence. Empty, stopped-clock and missing-evidence
/// publications are real mutations: their post-mutation uncertainty or lack of
/// a concrete deadline is exactly what the kick decision must describe.
@_semantics("tarwin.context.any")
public func deepPublishProcessCPUAccountingAndRemoteNeed(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, sample: ProcessCPUAccountingSample?, at now: SystemTime,
  clock: SystemClocks, counter: UInt64
) -> DeepTimerRemoteResult<Bool> {
  guard deepCPUAccountingRegistrationMatches(lane: lane, source: source, queue: queue) else {
    return DeepTimerRemoteResult(mutation: false, need: nil)
  }
  return lane.publishDeadlineSourceAndRemoteNeed(
    source,
    publication: deepProcessCPUAccountingPublication(
      queue: queue, sample: sample, at: now),
    clock: clock, counter: counter)
}

/// Interrupt-safe ThreadCpu accounting publication and comparator repair.
/// The mask begins before the queue checkpoint is read and remains held
/// through publication and the comparator program, so a timer interrupt on
/// the same CPU cannot drain and reprogram the lane underneath the scheduler
/// accounting transition. The exact caller token is restored even when the
/// center key is rejected.
@_semantics("tarwin.context.any")
public func deepPublishThreadCPUAccountingAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, consumedCPUTime: UInt64?, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepTimerReplanResult<Bool> {
  let ticket = mask()
  defer { restore(ticket) }
  return deepPublishThreadCPUAccountingAndReplan(
    lane: &lane, source: source, queue: queue, consumedCPUTime: consumedCPUTime,
    at: now, clock: clock, hardware: &hardware)
}

/// Interrupt-safe ProcessCpu accounting publication and comparator repair,
/// with the same masking contract as the ThreadCpu form. The consumer-count
/// snapshot, center publication and one-shot program are one same-CPU
/// critical section; remote-CPU accounting mutations still use the lane's
/// serialized `AndRemoteNeed` evidence because this mask cannot exclude another CPU.
@_semantics("tarwin.context.any")
public func deepPublishProcessCPUAccountingAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, sample: ProcessCPUAccountingSample?, at now: SystemTime,
  clock: SystemClocks, hardware: inout Hardware,
  mask: () -> UInt64, restore: (UInt64) -> Void
) -> DeepTimerReplanResult<Bool> {
  let ticket = mask()
  defer { restore(ticket) }
  return deepPublishProcessCPUAccountingAndReplan(
    lane: &lane, source: source, queue: queue, sample: sample,
    at: now, clock: clock, hardware: &hardware)
}
