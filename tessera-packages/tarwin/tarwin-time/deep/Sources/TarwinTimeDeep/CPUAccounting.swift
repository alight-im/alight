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

/// Publish a ThreadCpu accounting transition directly into a lane's center.
/// The lane must already have a Monotonic registration owned by the
/// accounting subsystem; CPU-time checkpoint conversions produce Monotonic
/// architectural retest instants, never Boot or wake-alarm deadlines.
@_semantics("tarwin.context.any")
@discardableResult
public func deepPublishThreadCPUAccounting(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, consumedCPUTime: UInt64?, at now: SystemTime
) -> Bool {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return false }
  return lane.publishDeadlineSource(
    source,
    publication: deepThreadCPUAccountingPublication(
      queue: queue, consumedCPUTime: consumedCPUTime, at: now))
}

/// Publish a ProcessCpu accounting transition directly into a lane's center.
/// The registration must be Monotonic for the same reason as the ThreadCpu
/// helper: the conversion produces a real-time retest on the clock that
/// advances exactly while the CPU executes.
@_semantics("tarwin.context.any")
@discardableResult
public func deepPublishProcessCPUAccounting(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  queue: borrowing OneShotTimers, sample: ProcessCPUAccountingSample?, at now: SystemTime
) -> Bool {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return false }
  return lane.publishDeadlineSource(
    source,
    publication: deepProcessCPUAccountingPublication(
      queue: queue, sample: sample, at: now))
}
