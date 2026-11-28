import TarwinSched
import TarwinTime
import TarwinTimeDeep

/// The scheduler-owned wake as a deep deadline-center publication. The
/// scheduler's slice end, cluster-pass deadline and thread-sleep queue are
/// already coalesced into one Monotonic window before this conversion; they
/// are one center source, never one registration per thread.
@_semantics("tarwin.context.any")
public func kernelSchedulerDeepDeadlinePublication(
  _ wake: SchedulerWakeProgramming
) -> DeepDeadlinePublication {
  switch wake {
  case .none: return .none
  case .atMonotonic(let deadline): return .windowEnd(deadline)
  case .unavailable: return .unavailable
  }
}

// Invariant: `clock` is the composition's clock and `counter` a counter in
// its epoch, sampled after the lane mutation under the same serialization.
@_semantics("tarwin.context.any")
private func monotonicDeadline(
  in lane: borrowing DeepTimerLane, clock: SystemClocks, counter: UInt64
) -> UInt64?? {
  guard let now = clock.read(counter: counter) else { return nil }
  if lane.hasUnavailableDeadlineEvidence { return .some(now.monotonic) }
  guard let next = lane.nextDeadline(at: now) else { return .some(nil) }
  if next.boot <= now.boot { return .some(now.monotonic) }
  let delta = next.boot - now.boot
  guard delta <= UInt64.max - now.monotonic else { return nil }
  return .some(now.monotonic + delta)
}

/// Publish the scheduler's coalesced wake source into one deep per-CPU lane
/// and replan that lane's architectural comparator in the same serialized
/// operation. This is the `KernelSchedulerPlatform.programWake`
/// implementation for a kernel whose timer objects and CPU-accounting queues
/// are independent center sources: it deliberately publishes only the
/// scheduler source, then programs from the center root that includes those
/// other owners. A registration in any domain other than Monotonic is a
/// composition error because the scheduler's deadlines are Monotonic.
///
/// The returned deadline is idle evidence, not necessarily the scheduler's
/// own window: it is the center's earliest concrete wake carried to
/// Monotonic time. Unproven deadline evidence is returned as the present,
/// so the idle governor cannot enter a deep state while a timer owner cannot
/// prove when it must be retested.
@_semantics("tarwin.context.any")
public func programKernelSchedulerWake<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks,
  hardware: inout Hardware
) -> KernelSchedulerWakeResult {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return .refused }
  let result = lane.publishDeadlineSourceAndReplan(
    source,
    publication: kernelSchedulerDeepDeadlinePublication(schedulerWake),
    clock: clock, hardware: &hardware)
  guard result.mutation, let update = result.comparator else { return .refused }
  switch update {
  case .idle:
    let counter = hardware.readCounter()
    guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
    else { return .unavailable }
    return .programmed(deadline)
  case .fireNow:
    let counter = hardware.readCounter()
    guard let now = clock.read(counter: counter) else { return .unavailable }
    return .programmed(now.monotonic)
  case .armed:
    let counter = hardware.readCounter()
    guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
    else { return .unavailable }
    return .programmed(deadline)
  case .unavailable, .clockUnreadable:
    return .unavailable
  case .programmingRefused:
    return .refused
  }
}
