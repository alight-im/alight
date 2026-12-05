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

/// Register the scheduler's one coalesced wake source of a deep per-CPU
/// lane. Scheduler deadlines are Monotonic by construction; registering them
/// anywhere else would reinterpret the same instant on another clock. The
/// token is the composition's stable diagnostic identity of this source.
@_semantics("tarwin.context.any")
public func registerKernelSchedulerDeadlineSource(
  lane: inout DeepTimerLane, token: UInt64
) -> DeepDeadlineKey? {
  lane.registerDeadlineSource(token: token, domain: .monotonic)
}

/// Publish the scheduler's already coalesced wake without touching the
/// architectural comparator. Normal scheduler mutations use
/// `programKernelSchedulerWake`, whose publication and comparator replanning
/// are one serialized operation. This publication-only form is for the middle
/// of a split comparator interrupt: the owner drains and republishes its
/// queues there, and `finishKernelSchedulerComparatorInterrupt` makes the
/// single comparator program from the final center state.
@_semantics("tarwin.context.any")
@discardableResult
public func publishKernelSchedulerWake(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming
) -> Bool {
  guard lane.deadlineSourceDomain(source) == .monotonic else { return false }
  return lane.publishDeadlineSource(
    source, publication: kernelSchedulerDeepDeadlinePublication(schedulerWake))
}

/// Publish the scheduler source inside a split comparator interrupt and
/// return the same idle wake evidence a normal program would have produced,
/// without writing the architectural comparator. The comparator is written
/// once by `finishKernelSchedulerComparatorInterrupt` after every implicated
/// owner has drained. `counter` is the lane hardware's counter sampled in the
/// same serialized interrupt pass; re-reading a clock is not part of the
/// publication.
// Invariant: as `publishKernelSchedulerWake`; `counter` belongs to the
// clock's epoch and is sampled under the same lane serialization.
@_semantics("tarwin.context.any")
public func publishKernelSchedulerWakeResult(
  lane: inout DeepTimerLane, source: DeepDeadlineKey,
  schedulerWake: SchedulerWakeProgramming, clock: SystemClocks, counter: UInt64
) -> KernelSchedulerWakeResult? {
  guard publishKernelSchedulerWake(
    lane: &lane, source: source, schedulerWake: schedulerWake)
  else { return nil }
  guard let deadline = monotonicDeadline(in: lane, clock: clock, counter: counter)
  else { return .unavailable }
  return .programmed(deadline)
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

// Invariant: `hardware` is the lane's comparator, already updated by the
// tickless operation whose update this interprets; reading its counter does
// not mutate that program.
@_semantics("tarwin.context.any")
private func wakeResult<Hardware: DeepDeadlineTimerHardware>(
  update: DeepTicklessUpdate, lane: borrowing DeepTimerLane,
  clock: SystemClocks, hardware: inout Hardware
) -> KernelSchedulerWakeResult {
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

/// The routing evidence of one consumed deep comparator interrupt.
/// `schedulerWorkDue` is true only when the center root sampled before any
/// drain is both the scheduler source and already due. The scheduler may be
/// due behind another source's root; it is deliberately not routed then. Its
/// owner is reached by the next bounded pass after the earlier owner drains,
/// which keeps one interrupt window independent of the number of subsystems
/// with work due.
public struct KernelSchedulerComparatorInterruptBegin: Equatable, Sendable {
  public let batch: DeepTimerInterruptBatch
  public let schedulerWorkDue: Bool

  @_semantics("tarwin.context.any")
  public init(batch: DeepTimerInterruptBatch, schedulerWorkDue: Bool) {
    self.batch = batch
    self.schedulerWorkDue = schedulerWorkDue
  }
}

/// The end of one split deep comparator interrupt. `update` is the exact
/// comparator state after every implicated owner has drained; when it is
/// `.fireNow` the owner owes another bounded pass rather than idle entry.
/// `wake` is the same Monotonic idle evidence `programKernelSchedulerWake`
/// returns, computed from the final center state.
public struct KernelSchedulerComparatorInterruptEnd: Equatable, Sendable {
  public let update: DeepTicklessUpdate
  public let wake: KernelSchedulerWakeResult

  @_semantics("tarwin.context.any")
  public init(update: DeepTicklessUpdate, wake: KernelSchedulerWakeResult) {
    self.update = update
    self.wake = wake
  }
}

/// Consume a deep comparator interrupt, drain the lane-owned bounded batch
/// and identify whether the scheduler source formed the due pre-drain center
/// root. When `schedulerWorkDue` is true the composition runs
/// `KernelScheduler.interruptThreadWork` before finishing the interrupt;
/// while doing so, scheduler wake publications use `publishKernelSchedulerWake`
/// rather than programming the comparator a second time. When it is false the
/// root belongs to the lane or another external owner, and the scheduler
/// waits for the bounded pass that reaches its own source.
///
/// Nil means the supplied registration is not the scheduler's live Monotonic
/// source. That is a composition error: the interrupt is deliberately not
/// consumed behind a key that cannot route scheduler work.
// Invariant: writes only below `output.count`, through the lane's bounded
// batch operation. The caller of this `@unsafe` function vouches that the
// output storage is writable and that the lane is serialized with every
// owner publication and with the scheduler work invoked before finishing.
@_semantics("tarwin.context.any")
@unsafe public func beginKernelSchedulerComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, schedulerSource: DeepDeadlineKey,
  clock: SystemClocks, hardware: inout Hardware,
  into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
) -> KernelSchedulerComparatorInterruptBegin? {
  guard lane.deadlineSourceDomain(schedulerSource) == .monotonic else { return nil }
  let batch = unsafe lane.beginComparatorInterrupt(clock: clock, hardware: &hardware, into: output)
  var schedulerWorkDue = false
  if let deadline = batch.deadline {
    schedulerWorkDue = deadline.source == schedulerSource && deadline.due
  }
  return KernelSchedulerComparatorInterruptBegin(
    batch: batch, schedulerWorkDue: schedulerWorkDue)
}

/// Finish a split deep comparator interrupt after the owner named by the
/// pre-drain root has drained and republished. The final replan is the only
/// comparator write needed for the whole pass when the scheduler used the
/// publication-only helper in the middle.
// Invariant: `lane`, `clock` and `hardware` are the same serialized objects
// passed to the matching begin operation.
@_semantics("tarwin.context.any")
@discardableResult
public func finishKernelSchedulerComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
  lane: inout DeepTimerLane, clock: SystemClocks, hardware: inout Hardware
) -> KernelSchedulerComparatorInterruptEnd {
  let update = lane.finishComparatorInterrupt(clock: clock, hardware: &hardware)
  return KernelSchedulerComparatorInterruptEnd(
    update: update, wake: wakeResult(update: update, lane: lane, clock: clock, hardware: &hardware))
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
  return wakeResult(update: update, lane: lane, clock: clock, hardware: &hardware)
}
